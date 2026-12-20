# Reddit — ДЗ №2: C4 Container и трассировка сценариев

## 1. C4, уровень 2 (Container)

**Преемственность с ДЗ1 и ДЗ3.** Роли, пять базовых User Story, NFR, целевые p99 и workload перенесены из `1-requirements.md` без изменения чисел. ДЗ2 описывает логическую архитектуру одного региона; региональные копии показаны отдельно. Решения по развёртыванию и ресурсам соответствуют платформенному продолжению проекта из ДЗ3: Go-сервисы, Envoy/Istio, Redis, PostgreSQL, три региона и Prometheus. Значения workload, размеров сообщений и cache hit ratio являются проектными оценками, а не production-замерами.

Схема показывает один регион. В остальных двух регионах развернуты такие же сервисы; данные реплицируются между регионами (связи 17–19). Сплошные стрелки — синхронные вызовы; пунктирные — фоновые операции или репликация. Номер каждой стрелки используется в трассировке ниже.

```mermaid
flowchart TB
  users["Пользователи<br/>Web / Mobile"]
  gw["API Gateway<br/>Envoy<br/>TLS, JWT, маршрутизация<br/>M1"]
  idp["Identity Provider<br/>Внешняя система, OIDC"]
  feed["feed-service<br/>Go<br/>Формирование ленты<br/>M2"]
  post["post-service<br/>Go<br/>Посты, комментарии, голоса<br/>M3"]
  community["community-service<br/>Go<br/>Сабреддиты, подписки, модераторы<br/>M4"]
  ad["ad-service<br/>Go<br/>Рекламные кампании и выдача рекламы<br/>M5"]
  redis[("Redis Cluster<br/>Кэш ленты, постов и рекламы<br/>M6")]
  postdb[("post-db<br/>PostgreSQL<br/>Посты, комментарии, голоса<br/>M7")]
  communitydb[("community-db<br/>PostgreSQL<br/>Сабреддиты, подписки, модераторы<br/>M8")]
  addb[("ad-db<br/>PostgreSQL<br/>Рекламные кампании<br/>M9")]
  replicas[("Реплики в регионах B и C<br/>PostgreSQL<br/>M10")]
  prom[("Prometheus + Prometheus Operator<br/>сбор и хранение метрик<br/>M11")]

  users -->|"1a–1k"| gw
  gw -->|2| feed
  gw -->|"3a–3e"| post
  gw -->|"4a–4c"| community
  gw -->|"5a, 5b"| ad
  gw -.->|6| idp
  feed -->|7a| redis
  feed -.->|7b| redis
  feed -->|8| community
  feed -->|9a| post
  feed -->|10| ad
  post -->|"11a, 11b, 11d"| redis
  post -.->|11c| redis
  post -->|12a SelectPost| postdb
  post -->|12b SelectComments| postdb
  post -->|12c CreateComment| postdb
  post -->|12d UpsertVote| postdb
  post -->|12e SoftDeletePost| postdb
  post -->|12f SelectFeedPosts| postdb
  post -->|12g CheckIdempotency| postdb
  post -->|12h SoftDeleteComment| postdb
  post -->|12i SelectModerationContext| postdb
  post -->|13| community
  community -->|14a ListSubscriptions| communitydb
  community -->|14b CreateCommunity| communitydb
  community -->|14c UpdateCommunity| communitydb
  community -->|14d AddModerator| communitydb
  community -->|14e CheckModerator| communitydb
  community -->|14f CheckOwner| communitydb
  ad -->|15a| redis
  ad -.->|15b| redis
  ad -->|"16a, 16b, 16c"| addb
  postdb -.->|17| replicas
  communitydb -.->|18| replicas
  addb -.->|19| replicas
  prom -.->|20 GET /metrics| gw
  prom -.->|21 GET /metrics| feed
  prom -.->|22 GET /metrics| post
  prom -.->|23 GET /metrics| community
  prom -.->|24 GET /metrics| ad
```

### Контейнеры и ответственность

Метки `M1`–`M11` на схеме — точки измерения из таблицы METRICS. Связи 20–24 — периодический pull Prometheus по HTTP `/metrics` с Envoy и четырьмя приложениями. Метрики управляемых Redis/RDS и региональных реплик поступают из AWS CloudWatch/RDS API и не являются пользовательскими вызовами.

| Контейнер | Ответственность | Технология |
|---|---|---|
| API Gateway | Входная точка, TLS, проверка JWT, маршрутизация | Envoy |
| feed-service | Сборка пользовательской ленты | Go |
| post-service | Посты, комментарии, голоса, удаление контента | Go |
| community-service | Сабреддиты, подписки, модераторы | Go |
| ad-service | Создание кампаний и выдача рекламы | Go |
| Redis Cluster | Кэш ленты, постов и рекламы | Redis |
| post-db | Хранение постов, комментариев и голосов | PostgreSQL |
| community-db | Хранение сообществ, подписок и модераторов | PostgreSQL |
| ad-db | Хранение рекламных кампаний | PostgreSQL |
| Identity Provider | Аутентификация и выдача ключей OIDC/JWKS | Внешняя система |
| Реплики регионов B и C | Копии данных для геораспределённости; приём WAL из primary | PostgreSQL managed replicas |
| Prometheus + Prometheus Operator | Сбор, хранение и выдача метрик; контроль scrape targets | Prometheus, Prometheus Operator, ServiceMonitor |

## 2. Примечания

- Связь 6 используется для обновления ключей JWKS от Identity Provider; проверка JWT на обычном запросе выполняется шлюзом по локально закэшированным ключам.
- Связи 17–19 — репликация данных в другие регионы.
- Redis используется как кэш; основное постоянное хранение выполняется в PostgreSQL. Голос, комментарий и модерация синхронно удаляют post summary и связанные feed-page keys через индекс `post-feeds:{postId}`; инвалидация выполняется до ответа пользователю. Ad cache обновляется по TTL 60 секунд, поэтому новая/продвинутая кампания может появиться в выдаче с задержкой до TTL.
- В текущей архитектуре нет Kafka, очередей или доменных событий: все межсервисные операции синхронные HTTP/gRPC, кроме фонового обновления JWKS, заполнения кэша и WAL-репликации. Поэтому AsyncAPI/Avro/JSON Schema для событий не требуются; добавлять пустые event-файлы не нужно.
- Метрики управляемых Redis/RDS собираются через AWS CloudWatch/RDS API; прикладные сервисы и Envoy отдают `/metrics`. Для облачных метрик в рабочей платформе требуется настроить интеграцию Prometheus с CloudWatch; в текущей конфигурации ДЗ3 она ещё не включена.


---

# Дополнение ДЗ №2: контракты, нагрузка, задержки и SLO

## 3. Исходный workload и допущения

Количественный workload задан в ДЗ №1: 10 млн DAU, 184 045 000 операций/сутки, 2 130,15 среднего RPS и 6 390,45 пикового RPS. Это расчётная модель, а не измеренная production-статистика. В ДЗ №2 используются те же исходные значения без повторного расчёта сценариев.

| Сценарий/операция | Операций/сутки | Средний RPS | Пиковый RPS | Запрос + ответ |
|---|---:|---:|---:|---:|
| US-01a getFeed | 100 000 000 | 1 157.41 | 3 472.22 | 1 + 40 КБ |
| US-01b getPost | 50 000 000 | 578.70 | 1 736.11 | 1 + 13 КБ |
| US-01c castVote | 30 000 000 | 347.22 | 1 041.67 | 0.5 + 0.3 КБ |
| US-02 createComment | 3 000 000 | 34.72 | 104.17 | 1.5 + 1 КБ |
| US-03a createCommunity | 5 000 | 0.058 | 0.174 | 2 + 1 КБ |
| US-03b updateCommunity / appointModerator | 20 000 | 0.231 | 0.694 | 2 + 1 / 0.5 + 0.5 КБ |
| US-04 removePost / removeComment | 1 000 000 | 11.57 | 34.72 | 0.3 + 0.3 КБ |
| US-05 createCampaign | 20 000 | 0.231 | 0.694 | 2 + 2 КБ |

Коэффициент пика 3 и cache hit ratio (feed 80%, getPost 95%, post summary in feed 99%, ads 95%) — проектные допущения для расчёта, подлежащие проверке нагрузочным тестом; TTL 60 секунд. Страница ленты содержит 25 постов. Контрольная сумма из ДЗ1: 184 045 000 операций/сутки = 2 130,15 RPS в среднем и 6 390,45 RPS в пик. В модели предполагается один входной запрос на одну операцию workload; fan-out внутренних вызовов рассчитывается отдельно и не прибавляется к входному RPS. В этой модели нет отдельного пользовательского RPS для создания поста, подписки/отписки и поиска: если эти операции входят в обязательный scope ДЗ1, их нужно добавить в workload и пересчитать связи/хранилища до сдачи. Новые данные: посты 3 ГБ/сутки, комментарии 1.5 ГБ/сутки, голоса 1.2 ГБ/сутки; всего 5.7 ГБ/сутки, около 2.1 ТБ/год без учёта индексов и репликации.

## 4. TRACE — трассировка сценариев

Номера связей соответствуют C4 Container. Отдельные связи в одном шаге означают параллельные вызовы; последовательные вызовы записываются отдельными шагами. Спецификации: [feed-service.openapi.yaml](../api/feed-service.openapi.yaml), [post-service.openapi.yaml](../api/post-service.openapi.yaml), [post-service.proto](../api/post-service.proto), [community-service.openapi.yaml](../api/community-service.openapi.yaml), [ad-service.openapi.yaml](../api/ad-service.openapi.yaml); SQL: [post-db.sql](../db/post-db.sql), [community-db.sql](../db/community-db.sql), [ad-db.sql](../db/ad-db.sql); [Redis](../db/redis.md).

### US-01a — загрузка ленты

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1a | HTTPS GET /feed на Envoy | JWT, userId, pageToken |
| 2 | 2 | GetFeed в feed-service | userId, pageToken |
| 3 | 7a | Redis GET feed key | hit/miss; TTL 60 s; при hit payload около 41 КБ |
| 4 | 8, 9a, 10 | ListSubscriptions, BatchGetPosts и GetAds | три независимые ветви запускаются параллельно при miss ленты |
| 5 | 14a, 11b, 15a | SELECT subscriptions; Redis MGET summaries; Redis GET ads | три внутренних вызова выполняются параллельно после соответствующих вызовов шага 4 |
| 6 | 12f, 16a | SelectFeedPosts; SelectCampaigns | 12f — только при miss хотя бы одного из 25 summaries (1 − 0.99^25 ≈ 22.2%); 16a — только при 5% miss ads cache; ветви параллельны |
| 7 | 1a | Ответ клиенту | feed + ads после завершения обязательных ветвей |
| 8, после ответа | 7b и 15b | Redis SETEX feed + регистрация feed-page keys в `post-feeds`; SET ads | best effort; не блокирует ответ |

При cache hit на связи 7a шаги 4–8 пропускаются и возвращается готовый feed payload. При miss выполняются три параллельные ветви; внутри каждой ветви вызов к хранилищу следует за вызовом сервиса.

### US-01b — открыть пост

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1b | HTTPS GET /posts/{id} | JWT, postId |
| 2 | 3a | GetPost | postId |
| 3 | 11a | Redis GET post:{id} | hit/miss; кэш содержит только post summary |
| 4 | 12a, 12b | SelectPost и SelectComments | SelectComments выполняется всегда; SelectPost — только при miss 11a; если оба запроса нужны, они идут параллельно |
| 5 | 1b | Ответ клиенту | post summary + comments; при hit summary берётся из Redis |
| 6, после ответа | 11c | Redis SET post | заполнение кэша summary при miss, best effort |

### US-01c — проголосовать

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1c | HTTPS POST /posts/{id}/vote | JWT, vote, повтор с тем же payload |
| 2 | 3b | CastVote | userId, postId, vote |
| 3 | 12d | UpsertVote | запись голоса и изменение score в primary DB |
| 4 | 11d | InvalidatePostCache | удалить post summary и связанные feed-page keys |
| 5 | 1c | Ответ клиенту | vote result после подтверждения записи и инвалидации кэша |

### US-02 — комментарий

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1d | HTTPS POST /posts/{id}/comments на Envoy | JWT, body, Idempotency-Key |
| 2 | 3c | CreateComment в post-service | передача body и Idempotency-Key |
| 3 | 12g | CheckIdempotency | поиск результата по ключу; при найденном результате вернуть его без новой записи |
| 4 | 12c | CreateComment | если ключ новый: INSERT comment и обновление comment_count в транзакции |
| 5 | 11d | InvalidatePostCache | если ключ новый: удалить post summary и связанные feed-page keys; при idempotency replay инвалидация не нужна |
| 6 | 1d | Ответ клиенту | commentId; повтор с тем же ключом возвращает прежний результат |

### US-03 — управление сообществом

Ниже три самостоятельных варианта запроса, а не одна обязательная последовательность: создание сообщества, изменение его настроек и назначение модератора.

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1e | HTTPS POST /communities на Envoy | JWT, name, title, description |
| 2 | 4a | CreateCommunity в community-service | валидация и передача данных |
| 3 | 14b | CreateCommunity | INSERT community + owner membership в одной транзакции |
| 4 | 1e | Ответ 201/200 | communityId; повтор с тем же ключом возвращает прежний результат |
| 5 | 1f | HTTPS PATCH /communities/{id} на Envoy | JWT, title/rules |
| 6 | 4b | UpdateCommunity в community-service | запрос изменения |
| 7 | 14f | CheckOwner | проверка владельца до изменения |
| 8 | 14c | UpdateCommunity | UPDATE community после успешной проверки |
| 9 | 1f | Ответ 200 | обновлённые поля сообщества |
| 10 | 1g | HTTPS POST /communities/{id}/moderators на Envoy | JWT, moderatorUserId |
| 11 | 4c | AddModerator в community-service | запрос назначения |
| 12 | 14f | CheckOwner | проверка владельца до изменения |
| 13 | 14d | AddModerator | INSERT membership после успешной проверки |
| 14 | 1g | Ответ 201/200 | назначенная роль; повтор не меняет результат |

### US-04 — модерация

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1h/1i | HTTPS DELETE /posts/{id} или /comments/{id} на Envoy | JWT, moderatorId, reason; выбирается один endpoint |
| 2 | 3d/3e | RemovePost / RemoveComment в post-service | передача команды удаления |
| 3 | 12i | SelectModerationContext | по postId или commentId получить communityId до проверки прав |
| 4 | 13 | CheckModerator в community-service | проверка полномочий модератора для найденного communityId |
| 5 | 14e | CheckModerator в community-db | чтение роли/членства |
| 6 | 12e/12h | SoftDeletePost / SoftDeleteComment | deleted_at и обновление счётчика в post-db |
| 7 | 11d | InvalidatePostCache | удалить post summary и связанные feed-page keys |
| 8 | 1h/1i | Ответ клиенту | 204 No Content |

### US-05 — реклама

Создание и продвижение кампании — две самостоятельные операции. Они не обязаны выполняться в одном запросе или непосредственно друг за другом.

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1a | 1j, 5a | POST /campaigns | advertiserId, budget, targeting; запрос создания |
| 2a | 16b | CreateCampaign | INSERT campaign и запись Idempotency-Key в одной транзакции |
| 3a | 1j | Ответ 201/200 | campaignId, status |
| 1b | 1k, 5b | POST /campaigns/{id}/promote | отдельный запрос продвижения |
| 2b | 16c | PromoteCampaign | UPDATE is_promoted=true; повтор устанавливает то же конечное состояние |
| 3b | 1k | Ответ 200 | campaignId, isPromoted=true |

## 5. CONTRACTS

HTTP API описан в OpenAPI, внутренний пакетный вызов `BatchGetPosts` — в gRPC `.proto`; SQL и Redis-команды вынесены в `db/`. Имена `operationId` и запросов ниже совпадают с этими файлами. Все HTTP-операции имеют `x-scenarios`, а `BatchGetPosts` помечен комментарием сценария в `.proto`. Топиков и очередей в данной архитектуре нет (см. примечания раздела 2), поэтому AsyncAPI не применяется.

| Связь | Откуда → куда | Протокол | Операция | Идемпотентность | Повторять | Не повторять |
|---|---|---|---|---|---|---|
| 1 | Client → Envoy | HTTPS sync | GET /feed; GET /posts/{id}; POST /posts/{id}/vote; POST /posts/{id}/comments; POST/PATCH /communities; POST /communities/{id}/moderators; DELETE /posts/{id}; DELETE /comments/{id}; POST /campaigns; POST /campaigns/{id}/promote | GET идемпотентны; writes используют UPSERT, конечное состояние или Idempotency-Key | 408, 429, 502, 503, 504 | 400, 401, 403, 404, 409, 422 |
| 2 | Envoy → feed-service | HTTP sync | GetFeed | да, read | timeout, 502, 503, 504 | 4xx |
| 3a | Envoy → post-service | HTTP sync | GetPost | да, read | timeout, 502, 503, 504 | 4xx |
| 3b | Envoy → post-service | HTTP sync | CastVote | да, UPSERT по (user_id, post_id); повтор с тем же value не меняет score | timeout, 429, 503/504 с тем же payload | 400, 401, 404, 422 |
| 3c | Envoy → post-service | HTTP sync | CreateComment | да, Idempotency-Key + hash тела + сохранённый результат | timeout/502/503/504 с тем же ключом и телом | 400, 401, 404, 409, 422 |
| 3d | Envoy → post-service | HTTP sync | RemovePost | да, soft-delete | timeout, 503/504 | 400, 401, 403, 404 |
| 3e | Envoy → post-service | HTTP sync | RemoveComment | да, soft-delete | timeout, 503/504 | 400, 401, 403, 404 |
| 4a | Envoy → community-service | HTTP sync | CreateCommunity | да, Idempotency-Key + request_hash; slug также уникален | timeout, 503/504 с тем же ключом и телом | 400, 401, 409, 422 |
| 4b | Envoy → community-service | HTTP sync | UpdateCommunity | да, конечное состояние | timeout, 503/504 | 400, 401, 403, 404 |
| 4c | Envoy → community-service | HTTP sync | AddModerator | да, уникальная пара community/user; owner не понижается | timeout, 503/504 | 400, 401, 403, 404, 409 |
| 5a | Envoy → ad-service | HTTP sync | CreateCampaign | да, Idempotency-Key + hash тела | timeout, 503/504 с тем же ключом и телом | 400, 401, 409, 422 |
| 5b | Envoy → ad-service | HTTP sync | PromoteCampaign | да, конечное состояние + Idempotency-Key/hash | timeout, 503/504 с тем же ключом | 401, 403, 404, 409 |
| 6 | Envoy → Identity Provider | HTTPS background | OIDC discovery + `GET /.well-known/jwks.json` (RefreshJWKS) | да, GET | timeout, 429, 5xx | 4xx кроме 429 |
| 7a | feed-service → Redis | RESP sync | GET feed cache | да, read | timeout: fallback to source | invalid key/serialization |
| 7b | feed-service → Redis | RESP async/best effort | SETEX feed page + SADD/EXPIRE `post-feeds:{postId}` (pipeline, до 25 postId) | да, overwrite и повторная регистрация ключей безопасны | timeout/reconnect; после ответа | invalid key/serialization |
| 8 | feed-service → community-service | HTTP sync | ListSubscriptions | да, read | timeout, 503 | 4xx |
| 9a | feed-service → post-service | gRPC sync | BatchGetPosts | да, read | UNAVAILABLE, DEADLINE_EXCEEDED | INVALID_ARGUMENT; unknown IDs are omitted, not an error |
| 10 | feed-service → ad-service | HTTP sync | GetAds | да, read | timeout, 503 | 4xx |
| 11a | post-service → Redis | RESP sync | GET post | да, read | timeout: DB fallback | invalid key |
| 11b | post-service → Redis | RESP sync | GET post summary | да, read | timeout: DB fallback | invalid key |
| 11c | post-service → Redis | RESP async/best effort | SET post | да, overwrite | retry bounded; after response | invalid key |
| 11d | post-service → Redis | RESP sync | InvalidatePostCache (Lua: DEL post key + indexed feed-page keys) | да, idempotent delete | timeout/reset, bounded | invalid key/serialization |
| 12a | post-service → post-db | PostgreSQL sync | SelectPost | read; повтор безопасен | timeout/reset (ограниченно) | invalid SQL/permission |
| 12b | post-service → post-db | PostgreSQL sync | SelectComments | read; повтор безопасен | timeout/reset (ограниченно) | invalid SQL/permission |
| 12c | post-service → post-db | PostgreSQL sync | CreateComment | Idempotency-Key + unique constraint | deadlock/serialization/reset с тем же ключом | constraint/FK violation |
| 12d | post-service → post-db | PostgreSQL sync | UpsertVote | UPSERT по (user_id, post_id) | transient DB errors с тем же payload | invalid input/FK violation |
| 12e | post-service → post-db | PostgreSQL sync | SoftDeletePost | конечное состояние deleted_at != NULL | transient DB errors | invalid SQL/permission |
| 12f | post-service → post-db | PostgreSQL sync | SelectFeedPosts | read; повтор безопасен | timeout/reset | invalid SQL/permission |
| 12g | post-service → post-db | PostgreSQL sync | CheckIdempotency | read; повтор безопасен | timeout/reset | invalid SQL/permission |
| 12h | post-service → post-db | PostgreSQL sync | SoftDeleteComment | конечное состояние deleted_at != NULL | transient DB errors | invalid SQL/permission |
| 12i | post-service → post-db | PostgreSQL sync | SelectModerationContext | да, read; получает communityId для postId или commentId до авторизации | timeout/reset (bounded) | invalid SQL/permission; unknown target -> 404 |
| 13 | post-service → community-service | HTTP sync | CheckModerator | да, read | timeout, 503 | 4xx |
| 14a | community-service → community-db | PostgreSQL sync | ListSubscriptions | да, read | timeout/reset, bounded | invalid SQL, permission |
| 14b | community-service → community-db | PostgreSQL sync | CreateCommunity | только с тем же idempotency key/slug | deadlock/serialization/reset | unique/FK violation |
| 14c | community-service → community-db | PostgreSQL sync | UpdateCommunity | да, конечное состояние | deadlock/serialization/reset | invalid input/permission |
| 14d | community-service → community-db | PostgreSQL sync | AddModerator | да, unique (community,user) | deadlock/serialization/reset | FK/permission |
| 14e | community-service → community-db | PostgreSQL sync | CheckModerator | да, read | timeout/reset, bounded | invalid SQL, permission |
| 14f | community-service → community-db | PostgreSQL sync | CheckOwner | да, read; выполняется до UpdateCommunity/AddModerator | timeout/reset, bounded | invalid SQL, permission |
| 15a | ad-service → Redis | RESP sync | GET ads cache | да, read | timeout: fallback to DB | invalid key/serialization |
| 15b | ad-service → Redis | RESP async/best effort | SET ads cache | да, overwrite | timeout/reconnect, bounded; after response | invalid key/serialization |
| 16a | ad-service → ad-db | PostgreSQL sync | SelectCampaigns | да, read | timeout, connection reset | invalid SQL, permission error |
| 16b | ad-service → ad-db | PostgreSQL sync | CreateCampaign | да, Idempotency-Key + request_hash + сохранённый результат | deadlock/serialization/reset с тем же ключом и телом | constraint violation, invalid input, hash mismatch (409) |
| 16c | ad-service → ad-db | PostgreSQL sync | PromoteCampaign | да, конечное состояние + Idempotency-Key/request_hash | deadlock/serialization/reset с тем же ключом | 403/404, hash mismatch (409), invalid input |
| 17 | post-db → regional replicas | PostgreSQL streaming replication | WAL replication | доставка WAL повторяема | reconnect | конфликт конфигурации/неверная версия |
| 18 | community-db → regional replicas | PostgreSQL streaming replication | WAL replication | доставка WAL повторяема | reconnect | конфликт конфигурации/неверная версия |
| 19 | ad-db → regional replicas | PostgreSQL streaming replication | WAL replication | доставка WAL повторяема | reconnect | конфликт конфигурации/неверная версия |
| 20 | Prometheus → API Gateway/Envoy | HTTP pull, scrape каждые 30 с | `GET /stats/prometheus` | да, чтение метрик | следующая плановая попытка после timeout/5xx | 4xx/неверная конфигурация target |
| 21 | Prometheus → feed-service | HTTP pull, scrape каждые 30 с | `GET /metrics` | да, чтение метрик | следующая плановая попытка после timeout/5xx | 4xx/неверная конфигурация target |
| 22 | Prometheus → post-service | HTTP pull, scrape каждые 30 с | `GET /metrics` | да, чтение метрик | следующая плановая попытка после timeout/5xx | 4xx/неверная конфигурация target |
| 23 | Prometheus → community-service | HTTP pull, scrape каждые 30 с | `GET /metrics` | да, чтение метрик | следующая плановая попытка после timeout/5xx | 4xx/неверная конфигурация target |
| 24 | Prometheus → ad-service | HTTP pull, scrape каждые 30 с | `GET /metrics` | да, чтение метрик | следующая плановая попытка после timeout/5xx | 4xx/неверная конфигурация target |

**Разделение составных строк по операциям.** В строках ниже буква относится к той же связи на C4; это не новые стрелки. Разделение необходимо, потому что операции имеют разные HTTP-коды, ключи идемпотентности или бюджеты.

| Связь | Операция из спецификации | Идемпотентность и механизм | Повторять | Не повторять |
|---|---|---|---|---|
| 1a | GetFeed (`GET /feed`) | Да, чтение | 408, 429 с Retry-After, 502/503/504 | 400, 401 |
| 1b | GetPost (`GET /posts/{postId}`) | Да, чтение | 408, 502/503/504 | 400, 401, 404 |
| 1c | CastVote (`POST /posts/{postId}/vote`) | Да, UPSERT по `(userId, postId)` при повторе того же `value`; повтор меняет `updated_at`, но не score | 408, 429, 502/503/504 с тем же телом | 400, 401, 404, 422 |
| 1d | CreateComment (`POST /posts/{postId}/comments`) | Да, `Idempotency-Key` + hash тела + сохранённый результат | 408, 429 после Retry-After, 502/503/504 с тем же ключом и телом | 400, 401, 404, 409, 422 |
| 1e | CreateCommunity (`POST /communities`) | Да, `Idempotency-Key` + hash тела | 408, 502/503/504 с тем же ключом и телом | 400, 401, 409, 422 |
| 1f | UpdateCommunity (`PATCH /communities/{communityId}`) | Да, если PATCH задаёт конечные значения полей, а не инкрементирует их | 408, 502/503/504 | 400, 401, 403, 404 |
| 1g | AddModerator (`POST /communities/{communityId}/moderators`) | Да, уникальная пара community/user; повтор оставляет роль moderator | 408, 502/503/504 | 400, 401, 403, 404, 409 |
| 1h | RemovePost (`DELETE /posts/{postId}`) | Да, soft-delete с условием `deleted_at IS NULL` | 408, 502/503/504 | 400, 401, 403, 404 |
| 1i | RemoveComment (`DELETE /comments/{commentId}`) | Да, soft-delete с условием `deleted_at IS NULL` | 408, 502/503/504 | 400, 401, 403, 404 |
| 1j | CreateCampaign (`POST /campaigns`) | Да, `Idempotency-Key` + hash тела и сохранённый результат | 408, 502/503/504 с тем же ключом и телом | 400, 401, 409, 422 |
| 1k | PromoteCampaign (`POST /campaigns/{campaignId}/promote`) | Да, конечное состояние `is_promoted=true` + `Idempotency-Key` | 408, 502/503/504 с тем же ключом | 401, 403, 404, 409 |

## 6. LOAD и TRAFFIC

Расчёт ведётся по операциям workload из ДЗ1. Пиковый RPS = средний RPS × 3. Для US-03b 20 000 операций/сутки и US-05 20 000 операций/сутки — это суммарные количества двух операций в каждой группе; для расчёта принято равное распределение 50/50. Один вызов feed-service к post-service передаёт пакет из 25 постов. Кэш ленты хранит готовый ответ: при cache hit внутренние вызовы community/post/ad не выполняются; при miss выполняются все три ветви. Вызов к ad-service имеет собственный cache hit 95%.

| Связь | Средний RPS: расчёт | Пиковый RPS: расчёт | Что учтено |
|---|---:|---:|---|
| 1 | 2 130.15 | 6 390.45 | сумма операций 1a–1k; расхождение 0.01 RPS при сложении округлённых строк — округление исходных дробей |
| 1a | 1 157.41 | 3 472.22 | US-01a GetFeed |
| 1b | 578.70 | 1 736.11 | US-01b GetPost |
| 1c | 347.22 | 1 041.67 | US-01c CastVote |
| 1d | 34.72 | 104.17 | US-02 CreateComment |
| 1e | 0.058 | 0.174 | US-03a CreateCommunity |
| 1f | 0.116 | 0.347 | 50% US-03b UpdateCommunity |
| 1g | 0.116 | 0.347 | 50% US-03b AddModerator |
| 1h | 5.787 | 17.36 | 50% US-04 RemovePost |
| 1i | 5.787 | 17.36 | 50% US-04 RemoveComment |
| 1j | 0.116 | 0.347 | 50% US-05 CreateCampaign |
| 1k | 0.116 | 0.347 | 50% US-05 PromoteCampaign |
| 2 | 1 157.41 | 3 472.22 | US-01a getFeed |
| 3a | 578.70 | 1 736.11 | US-01b getPost |
| 3b | 347.22 | 1 041.67 | US-01c castVote |
| 3c | 34.72 | 104.17 | US-02 createComment |
| 3d | 5.787 | 17.36 | US-04, 50% запросов removePost (допущение равного распределения) |
| 3e | 5.787 | 17.36 | US-04, 50% запросов removeComment (допущение равного распределения) |
| 4a | 0.058 | 0.174 | US-03a createCommunity |
| 4b | 0.116 | 0.347 | половина US-03b: updateCommunity |
| 4c | 0.116 | 0.347 | половина US-03b: appointModerator |
| 5a | 0.116 | 0.347 | CreateCampaign, 50% US-05 |
| 5b | 0.116 | 0.347 | PromoteCampaign, 50% US-05 |
| 6 | 0.00333 | 0.00333 | фоновое обновление JWKS раз в 300 с |
| 7a | 1 157.41 | 3 472.22 | Redis GET feed; hit/miss определяется здесь |
| 7b | 231.48 | 694.44 | один pipeline на cache miss: SETEX feed page + регистрация до 25 postId в индексе `post-feeds`; 25 SADD на страницу |
| 8 | 231.48 | 694.44 | ListSubscriptions только при miss ленты |
| 9a | 231.48 | 694.44 | один BatchGetPosts на каждый miss ленты, пакет 25 постов |
| 10 | 231.48 | 694.44 | GetAds только при miss ленты |
| 11a | 578.70 | 1 736.11 | Redis GET post при getPost |
| 11b | 231.48 | 694.44 | Redis MGET 25 post summaries на каждый miss ленты; одна пакетная команда |
| 11c | 28.94 | 86.81 | SET post при 5% miss getPost: 578.70 × 0.05 |
| 11d | 393.51 | 1 180.53 | одна инвалидация на CastVote + CreateComment + RemovePost/RemoveComment: 347.22 + 34.72 + 11.57 RPS |
| 12a | 28.94 | 86.81 | SelectPost: 5% miss getPost |
| 12b | 578.70 | 1 736.11 | SelectComments: один запрос на getPost |
| 12c | 34.72 | 104.17 | CreateComment |
| 12d | 347.22 | 1 041.67 | UpsertVote |
| 12e | 5.787 | 17.36 | SoftDeletePost; 50% US-04 (допущение равного распределения) |
| 12h | 5.787 | 17.36 | SoftDeleteComment; 50% US-04 (допущение равного распределения) |
| 12i | 11.57 | 34.72 | SelectModerationContext: один lookup перед проверкой прав на каждый US-04 |
| 12f | 51.43 | 154.29 | batch DB query при хотя бы одном miss среди 25 cached summaries: 231.48 × (1 − 0.99^25) |
| 12g | 34.72 | 104.17 | CheckIdempotency при createComment |
| 13 | 11.57 | 34.72 | CheckModerator при US-04 |
| 14a | 231.48 | 694.44 | ListSubscriptions |
| 14b | 0.058 | 0.174 | CreateCommunity |
| 14c | 0.116 | 0.347 | UpdateCommunity, 50% US-03b |
| 14d | 0.116 | 0.347 | AddModerator, 50% US-03b |
| 14e | 11.57 | 34.72 | CheckModerator |
| 14f | 0.231 | 0.694 | CheckOwner: одно чтение на каждую операцию управления; 0.231 RPS combined |
| 15a | 231.48 | 694.44 | Redis GET ads только при miss ленты |
| 15b | 11.57 | 34.72 | Redis SET ads при 5% miss ad cache |
| 16a | 11.57 | 34.72 | SelectCampaigns при 5% miss ad cache |
| 16b | 0.116 | 0.347 | CreateCampaign; 50% US-05 (допущение равного распределения) |
| 16c | 0.116 | 0.347 | PromoteCampaign; 50% US-05 (допущение равного распределения) |
| 17 | 405.61 | 1 216.83 | оценка WAL по 35.045 млн записей/сутки из ДЗ1 |
| 18 | 0.289 | 0.868 | оценка WAL по 25 000 операций/сутки |
| 19 | 0.231 | 0.694 | оценка WAL по 20 000 операций/сутки |
| 20 | 0.0333 | 0.0333 | один scrape каждые 30 с; Prometheus → Envoy |
| 21 | 0.0333 | 0.0333 | один scrape каждые 30 с; Prometheus → feed-service |
| 22 | 0.0333 | 0.0333 | один scrape каждые 30 с; Prometheus → post-service |
| 23 | 0.0333 | 0.0333 | один scrape каждые 30 с; Prometheus → community-service |
| 24 | 0.0333 | 0.0333 | один scrape каждые 30 с; Prometheus → ad-service |

**Проверка fan-out:** связь 1 остаётся 2 130.15 RPS. Сумма входных пользовательских связей 2, 3a–3e, 4a–4c и 5a–5b должна совпадать с ней с учётом округления; связь 1 и её подстроки 1a–1k не суммируются повторно. Внутренние вызовы не прибавляются к входному RPS. Успешный cache hit по feed исключает связи 8, 9a, 10; feed miss составляет 20% потока. Для US-03b, US-04 (removePost/removeComment) и US-05 (CreateCampaign/PromoteCampaign) распределение парных операций 50/50 — явное допущение, которое следует заменить фактической статистикой при её появлении.

| Связь | Размер запроса + ответа | Источник размера | Средний МБ/с | Пиковый МБ/с |
|---|---:|---|---:|---:|
| 1 | 26.26 КБ (средневзвешенно) | workload ДЗ1; точное взвешивание по числу операций | 55.92865 | 167.78594 |
| 1a | 41 КБ | US-01a GET feed request + response | 47.45381 | 142.36143 |
| 1b | 14 КБ | US-01b getPost request + response | 8.10180 | 24.30540 |
| 1c | 0.8 КБ | US-01c castVote request + response | 0.27778 | 0.83333 |
| 1d | 2.5 КБ | US-02 createComment request + response | 0.08680 | 0.26040 |
| 1e | 3 КБ | US-03a createCommunity request + response | 0.00017 | 0.00052 |
| 1f | 3 КБ | US-03b updateCommunity request + response; 50% операций | 0.00035 | 0.00104 |
| 1g | 1 КБ | US-03b appointModerator request + response; 50% операций | 0.00012 | 0.00035 |
| 1h | 0.6 КБ | US-04 removePost request + response; 50% операций | 0.00347 | 0.01041 |
| 1i | 0.6 КБ | US-04 removeComment request + response; 50% операций | 0.00347 | 0.01041 |
| 1j | 4 КБ | US-05 CreateCampaign request + response; 50% операций | 0.00046 | 0.00139 |
| 1k | 4 КБ | US-05 PromoteCampaign request + response; 50% операций | 0.00046 | 0.00139 |
| 2 | 41 КБ | US-01a: GET feed request + feed response | 47.45381 | 142.36143 |
| 3a | 14 КБ | US-01b: getPost request + response | 8.10180 | 24.30540 |
| 3b | 0.8 КБ | US-01c: castVote request + response | 0.27778 | 0.83333 |
| 3c | 2.5 КБ | US-02: createComment request + response | 0.08680 | 0.26040 |
| 3d | 0.6 КБ | US-04: removePost; 50% операций (оценка) | 0.00347 | 0.01041 |
| 3e | 0.6 КБ | US-04: removeComment; 50% операций (оценка) | 0.00347 | 0.01041 |
| 4a | 3 КБ | US-03a: createCommunity request + response | 0.00017 | 0.00052 |
| 4b | 2 КБ | US-03b: updateCommunity; 50% операций (оценка) | 0.00023 | 0.00070 |
| 4c | 2 КБ | US-03b: appointModerator; 50% операций (оценка) | 0.00023 | 0.00070 |
| 5a | 4 КБ | US-05: CreateCampaign request + response | 0.00046 | 0.00139 |
| 5b | 4 КБ | US-05: PromoteCampaign request + response | 0.00046 | 0.00139 |
| 6 | 5 КБ | JWKS document: проектная оценка | 0.00002 | 0.00005 |
| 7a | 33 КБ (средневзвешенно) | Redis GET key + 80% hit × 41 КБ payload; 20% miss | 38.19453 | 114.58359 |
| 7b | 41 КБ | Redis SET feed payload при 20% miss | 9.49068 | 28.47204 |
| 8 | 1 КБ | ListSubscriptions: subscription IDs | 0.23148 | 0.69444 |
| 9a | 325 КБ | BatchGetPosts: пакет до 25 × 13 КБ (оценка) | 75.23100 | 225.69300 |
| 10 | 2 КБ | GetAds request + response | 0.46296 | 1.38888 |
| 11a | 12.55 КБ (средневзвешенно) | Redis GET post key + 95% hit × 13 КБ payload; 5% miss | 7.26269 | 21.78806 |
| 11b | 325 КБ | Redis MGET 25 post summaries, 25 × 13 КБ | 75.23100 | 225.69300 |
| 11c | 13 КБ | Redis SET post summary при miss | 0.37622 | 1.12866 |
| 11d | 0.2 КБ + variable | Redis Lua invalidation: DEL post key + indexed feed-page keys; 0.2 КБ — базовый запрос, ответ зависит от числа страниц | 0.07870* | 0.23611* |
| 12a | 2.08 КБ (оценка) | SelectPost SQL request + result | 0.06020 | 0.18059 |
| 12b | 2.08 КБ (оценка) | SelectComments SQL request + result | 1.20370 | 3.61109 |
| 12c | 2.08 КБ (оценка) | CreateComment SQL transaction | 0.07222 | 0.21665 |
| 12d | 2.08 КБ (оценка) | UpsertVote SQL transaction | 0.72222 | 2.16665 |
| 12e | 2.08 КБ (оценка) | SoftDeletePost; 50% US-04 | 0.01203 | 0.03610 |
| 12f | 2.08 КБ (оценка) | SelectFeedPosts batch SQL query при miss summary | 0.10697 | 0.32092 |
| 12g | 2.08 КБ (оценка) | CheckIdempotency SQL read | 0.07222 | 0.21665 |
| 12h | 2.08 КБ (оценка) | SoftDeleteComment; 50% US-04 | 0.01203 | 0.03610 |
| 12i | 2.08 КБ (оценка) | SelectModerationContext SQL lookup по postId/commentId | 0.02407 | 0.07220 |
| 13 | 0.5 КБ | CheckModerator request + response | 0.00579 | 0.01735 |
| 14a | 1 КБ (оценка) | ListSubscriptions SQL request + result | 0.23148 | 0.69444 |
| 14b | 1 КБ (оценка) | CreateCommunity SQL transaction | 0.00006 | 0.00017 |
| 14c | 1 КБ (оценка) | UpdateCommunity SQL update | 0.00012 | 0.00035 |
| 14d | 1 КБ (оценка) | AddModerator SQL insert/upsert | 0.00012 | 0.00035 |
| 14e | 1 КБ (оценка) | CheckModerator SQL read | 0.01157 | 0.03471 |
| 14f | 1 КБ (оценка) | CheckOwner SQL read; update + appoint combined | 0.00023 | 0.00069 |
| 15a | 0.2 КБ | Redis GET ads key | 0.04630 | 0.13889 |
| 15b | 2 КБ | Redis SET ads payload при 5% miss | 0.02314 | 0.06942 |
| 16a | 4 КБ | SelectCampaigns SQL при 5% miss ads cache | 0.04628 | 0.13884 |
| 16b | 4 КБ | CreateCampaign SQL; 50% US-05 | 0.00046 | 0.00139 |
| 16c | 4 КБ | PromoteCampaign SQL; 50% US-05 | 0.00046 | 0.00139 |
| 17 | WAL stream, 1 КБ/запись | оценка 35.045 млн записей/сутки | 0.40561 | 1.21683 |
| 18 | WAL stream, 1 КБ/запись | оценка 25 тыс. операций/сутки | 0.00029 | 0.00087 |
| 19 | WAL stream, 1 КБ/запись | оценка 20 тыс. операций/сутки | 0.00023 | 0.00069 |
| 20 | 6 КБ (оценка) | scrape request 1 КБ + response 5 КБ; замерить фактический размер | 0.00020 | 0.00020 |
| 21 | 6 КБ (оценка) | scrape request 1 КБ + response 5 КБ; замерить фактический размер | 0.00020 | 0.00020 |
| 22 | 6 КБ (оценка) | scrape request 1 КБ + response 5 КБ; замерить фактический размер | 0.00020 | 0.00020 |
| 23 | 6 КБ (оценка) | scrape request 1 КБ + response 5 КБ; замерить фактический размер | 0.00020 | 0.00020 |
| 24 | 6 КБ (оценка) | scrape request 1 КБ + response 5 КБ; замерить фактический размер | 0.00020 | 0.00020 |
Для трафика используется десятичное преобразование: МБ/с = RPS × размер в КБ / 1 000. Размеры payload — оценки из workload, а не измеренные размеры сериализованных HTTP/gRPC/Redis сообщений; для точного sizing нужны замеры на сериализованном трафике. Для batch-операций 325 КБ — размер пакета из 25 постов. `7b` включает до 25 индексных SADD команд в одном pipeline; их малый служебный payload не включён в размер 41 КБ. `11d` помечен `*`: указанный трафик — нижняя оценка только для базового запроса, фактический ответ растёт с числом feed pages, удаляемых Lua-скриптом.

## 7. BUDGET

Значения — бюджеты end-to-end; вложенные вызовы не должны превышать бюджет родителя. Суммируются последовательные участки, параллельные учитываются по максимуму. Для cache-miss ветвей учитывается медленный DB путь, а не только быстрый cache hit. В таблице 7.1 указаны таймауты одной попытки и максимумы с retry; для внутренних вызовов отдельно добавлен сервисный overhead. Родительский timeout должен быть больше суммы/максимума вложенного участка.

### US-01 p99 = 500 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Client → Envoy (1a) | последовательно | 1 × 40 мс | 40 мс |
| Envoy → feed (2) | последовательно | 1 × 380 мс; включает внутренний fan-out | 380 мс |
| feed cache lookup (7a) | внутри feed | 1 × 5 мс | включён в 380 мс |
| subscriptions (8 + 14a) | последовательный участок при miss | 1 × 70 мс DB + 20 мс service overhead = 90 мс | включён в 380 мс |
| post batch (9a + 11b + 12f) | параллельно ads | 1 × 170 мс DB + 20 мс service overhead = 190 мс | включён в 380 мс |
| ads (10 + 15a/16a) | параллельно post | 1 × 110 мс DB + 20 мс service overhead = 130 мс | включён в 380 мс |
| сериализация/ответ | последовательно | 1 × 40 мс | 40 мс |
| **Итого worst-case miss** | | | **460 мс ≤ 500 мс** |

### Дополнительные бюджеты US-01: getPost и castVote

| Сценарий | Последовательный путь | Максимум |
|---|---|---:|
| getPost | 1b client/gateway 40 + 3a post-service 350 end-to-end (Redis GET 5; при miss DB 210; comments read parallel) + response 40 | 430 мс ≤ 500 мс |
| castVote | 1c client/gateway 40 + 3b post-service 80 + 12d UpsertVote 210 + 11d cache invalidation 25 + response 40 | 395 мс ≤ 500 мс |

### US-02 p99 = 800 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + app overhead (1d, 3c) | последовательно | 1 × 80 мс | 80 мс |
| CheckIdempotency (12g) | последовательно | 1 × 20 мс | 20 мс |
| запись комментария (12c) | последовательно | 2 × 200 мс + 20 мс = 420 мс | 420 мс |
| cache invalidation (11d) | последовательно | 2 × 10 мс + 5 мс | 25 мс |
| сборка ответа | последовательно | — | 80 мс |
| **Итого** | | | **625 мс ≤ 800 мс** |

### US-03 p99 = 1200 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + community-service (1e/4a, 1f/4b, 1g/4c) | последовательно | 1 × 150 мс на выбранную операцию | 150 мс |
| проверка прав + community-db | последовательно | 2 × 250 мс + 20 мс = 520 мс | 520 мс |
| бизнес-логика/ответ | последовательно | — | 250 мс |
| **Итого** | | | **920 мс ≤ 1 200 мс** |

### US-04 p99 = 800 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + post-service (1h/1i, 3d/3e) | последовательно | 1 × 100 мс | 100 мс |
| SelectModerationContext (12i) | последовательно | 2 × 45 мс + 10 мс | 100 мс |
| CheckModerator (13 включает внутренний 14e) | последовательно | 2 × 35 мс + 10 мс + 20 мс service overhead | 100 мс |
| soft-delete DB (12e/12h) | последовательно | 2 × 85 мс + 10 мс | 180 мс |
| cache invalidation (11d) | последовательно | 2 × 10 мс + 5 мс | 25 мс |
| ответ | последовательно | — | 80 мс |
| **Итого** | | | **585 мс ≤ 800 мс** |

### US-05 p99 = 1600 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + ad-service (1j/1k, 5a/5b) | последовательно | 1 × 100 мс | 100 мс |
| validation + ad-db (16b/16c) | последовательно | 2 × 300 мс + 20 мс = 620 мс | 620 мс |
| ответ | последовательно | — | 300 мс |
| **Итого** | | | **1020 мс ≤ 1600 мс** |

### Фоновые связи

| Связь | Цель | Таймаут/повторы | Бюджет |
|---|---|---|---:|
| 7b, 11c, 15b | заполнение кэша | 2 попытки × 100 мс, backoff 100 мс | 300 мс; не блокирует ответ |
| 17–19 | межрегиональная репликация | непрерывный поток WAL, reconnect | p95 inter-region RTT ≤300 мс по NFR-06; replication lag измеряется отдельно и задаётся отдельным RPO/SLO |

### 7.1. Таймауты синхронных связей

Все значения — таймауты на одну попытку. Повтор допускается только для transient ошибок, перечисленных в CONTRACTS. `n × t + (n−1) × p` — максимальное время с учётом повторов.

| Связь | Операция | Попытки × таймаут + пауза | Максимум |
|---|---|---:|---:|
| 1a–1k | HTTPS client → Envoy | 1 × 40 мс | 40 мс; общий ingress timeout для всех публичных операций |
| 2 | GetFeed | 1 × 380 мс end-to-end | 380 мс; includes nested service calls and fan-out |
| 3a | GetPost | 1 × 350 мс end-to-end | 350 мс |
| 3b | CastVote end-to-end | 2 × 100 мс + 10 мс + 80 мс service overhead | 290 мс |
| 3c | CreateComment end-to-end | 2 × 200 мс + 20 мс + 20 мс idempotency lookup + 80 мс app/gateway overhead | 520 мс |
| 3d | RemovePost end-to-end | 1 × 585 мс (100 + 100 + 100 + 180 + 25 + 80 мс вложенных участков) | 585 мс |
| 3e | RemoveComment end-to-end | 1 × 585 мс (100 + 100 + 100 + 180 + 25 + 80 мс вложенных участков) | 585 мс |
| 4a | CreateCommunity | 2 × 250 мс + 20 мс + 30 мс app margin | 550 мс |
| 4b | UpdateCommunity | 2 × 250 мс + 20 мс + 30 мс app margin | 550 мс |
| 4c | AddModerator | 2 × 250 мс + 20 мс + 30 мс app margin | 550 мс |
| 5a | CreateCampaign | 2 × 300 мс + 20 мс + 30 мс app margin | 650 мс |
| 5b | PromoteCampaign | 2 × 300 мс + 20 мс + 30 мс app margin | 650 мс |
| 6 | RefreshJWKS | 2 × 500 мс + 100 мс | 1 100 мс; фон |
| 7a | Redis GET feed | 1 × 5 мс | 5 мс; miss/timeout → источник |
| 7b | Redis SET feed | 2 × 100 мс + 100 мс | 300 мс; после ответа |
| 8 | ListSubscriptions end-to-end | 2 × 30 мс + 10 мс + 20 мс service overhead | 90 мс |
| 9a | BatchGetPosts gRPC end-to-end | 2 × 80 мс + 10 мс + 20 мс service overhead | 190 мс |
| 10 | GetAds incl. cache-miss DB read | 2 × 50 мс + 10 мс + 20 мс service overhead | 130 мс |
| 11a | Redis GET post | 1 × 5 мс | 5 мс; miss → DB |
| 11b | Redis MGET post summaries | 1 × 5 мс | 5 мс; miss → DB |
| 11c | Redis SET post | 2 × 100 мс + 100 мс | 300 мс; после ответа |
| 11d | InvalidatePostCache | 2 × 10 мс + 5 мс | 25 мс; retry before ack |
| 12a | SelectPost | 2 × 100 мс + 10 мс | 210 мс |
| 12b | SelectComments | 2 × 100 мс + 10 мс | 210 мс |
| 12c | CreateComment | 2 × 200 мс + 20 мс | 420 мс |
| 12d | UpsertVote | 2 × 100 мс + 10 мс | 210 мс |
| 12e | SoftDeletePost | 2 × 85 мс + 10 мс | 180 мс |
| 12f | SelectFeedPosts | 2 × 80 мс + 10 мс | 170 мс |
| 12g | CheckIdempotency | 1 × 20 мс | 20 мс; no retry in this path |
| 12h | SoftDeleteComment | 2 × 85 мс + 10 мс | 180 мс |
| 12i | SelectModerationContext | 2 × 45 мс + 10 мс | 100 мс |
| 13 | CheckModerator HTTP end-to-end | 2 × 35 мс + 10 мс + 20 мс service overhead | 100 мс |
| 14a | ListSubscriptions | 2 × 30 мс + 10 мс | 70 мс |
| 14b | CreateCommunity | 2 × 100 мс + 10 мс | 210 мс |
| 14c | UpdateCommunity | 2 × 100 мс + 10 мс | 210 мс |
| 14d | AddModerator | 2 × 100 мс + 10 мс | 210 мс |
| 14e | CheckModerator | 2 × 35 мс + 10 мс | 80 мс |
| 14f | CheckOwner | 2 × 50 мс + 10 мс | 110 мс |
| 15a | Redis GET ads | 1 × 5 мс | 5 мс; miss → DB |
| 15b | Redis SET ads | 2 × 100 мс + 100 мс | 300 мс; после ответа |
| 16a | SelectCampaigns | 2 × 50 мс + 10 мс | 110 мс |
| 16b | CreateCampaign | 2 × 300 мс + 20 мс | 620 мс |
| 16c | PromoteCampaign | 2 × 300 мс + 20 мс | 620 мс |

Для межрегиональной репликации 17–19 повтор выполняет механизм PostgreSQL streaming replication: соединение восстанавливается автоматически, а отставание измеряется отдельно; целевой предел — p95 ≤300 мс по NFR-06.

### 7.2. Бюджет мониторинговых scrape-связей вне пользовательского пути

| Связь | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| 20–24 | периодический HTTP scrape, вне пути ответа | 1 попытка × 10 с; в рамках текущего scrape повтор не выполняется, следующий запуск через 30 с | 10 с на scrape; пропуск одного scrape не считается пользовательской ошибкой, но виден через `up=0` |

Размер 6 КБ для scrape — допущение для sizing, а не измеренный payload. Фактический размер и длительность проверяются по `scrape_duration_seconds` и `scrape_samples_post_metric_relabeling`.

## 8. SLO и error budget

Окно — скользящие 30 дней. Объём запросов берётся из workload модели; бюджеты приблизительные. NFR-02 трактуется как доля сохранённых подтверждённых записей 99.999% за 30 суток. Multi-AZ RDS защищает от отказа AZ в primary-регионе; межрегиональная репликация асинхронна, поэтому при полной потере primary-региона возможна потеря WAL, ещё не доставленного в standby. Архитектура не обещает RPO=0 для такого отказа; это ограничение учтено в описании границ SLO.

| НФТ | Хорошее событие/состояние | SLO и окно | Бюджет ошибок |
|---|---|---|---|
| NFR-01 availability 99.9% | HTTP-запрос завершён не 5xx и не gateway timeout | ≥99.9% за 30 дней | 0.1%; при 184.045 млн операций/сутки — около 184 045 неуспешных запросов/сутки и 5 521 350 за 30 дней при равномерном трафике; эквивалент 43.2 мин простоя/30 дней |
| NFR-02 durability 99.999% | подтверждённая запись остаётся доступной после отказа в пределах заявленного сценария восстановления; проверяется числом подтверждённых записей до/после восстановления | не менее 99.999% подтверждённых записей за скользящие 30 суток; проверка после тестов AZ и регионального восстановления. Межрегиональная репликация асинхронная, поэтому абсолютный RPO=0 для потери primary-региона не заявляется | 0.001% записей; при 35.045 млн подтверждённых записей/сутки и 30 сутках: 35.045 млн × 30 × 0.00001 = **10 513.5**, то есть не более 10 513 целых потерянных записей (теоретический бюджет; операционная цель должна быть существенно строже). В знаменатель включён дополнительный оценочный поток 1 млн новых постов/сутки из ДЗ1; его API/сценарий создания поста не входит в пять базовых User Story и остаётся вне трассировки ДЗ2. |
| NFR-03 consistency 99.9% | чтение после подтверждённой записи соответствует последнему подтверждённому значению в пределах локального региона | ≥99.9% проверочных чтений/записей за 30 дней | 0.1%; проверять 1 млн sampled операций — ≤1 000 несогласованных |
| NFR-04 daily backups | успешный backup каждой БД за последние 24 часа | 100% ежедневных запусков за 30 дней | 0 пропущенных ежедневных backup (90 успешных backup за 30 дней для трёх БД); неуспешный запуск требует немедленного повтора до истечения 24-часового окна |
| NFR-05 ≥3 regions | приложение и копии данных развернуты в трёх географических регионах | 3 региона постоянно; ежемесячный аудит | 0 допустимых регионов ниже трёх |
| NFR-06 inter-region p95 ≤300ms | RTT между каждой парой регионов в выборке; хорошими считаются измерения не выше 300 мс | p95 RTT ≤300 мс за скользящие 30 суток | 5% измерений могут превышать 300 мс; абсолютное число зависит от частоты проб, поэтому в отчёте фиксируется доля, а не минуты |


### Дополнительные SLO производительности из таблицы задержек ДЗ1

Сохраняются все три перцентиля ДЗ1: US-01 p50/p95/p99 = 100/250/500 мс; US-02 = 150/350/800 мс; US-03 = 300/750/1 200 мс; US-04 = 150/350/800 мс; US-05 = 400/1 000/1 600 мс. p50 и p95 — целевые перцентили распределения, p99 — верхняя граница хорошего события. p99 трактуется как не менее 99% запросов быстрее указанного порога за скользящие 30 суток.

| Сценарий | Хорошее событие | SLO | Бюджет медленных запросов за 30 дней |
|---|---|---|---:|
| US-01 | запрос ленты/поста/голоса завершён быстрее 500 мс | ≥99% ≤500 мс | 1% от 5.4 млрд ≈ 54 млн |
| US-02 | создание комментария быстрее 800 мс | ≥99% ≤800 мс | 1% от 90 млн = 900 000 |
| US-03 | операция сообщества быстрее 1 200 мс | ≥99% ≤1 200 мс | 1% от 750 000 = 7 500 |
| US-04 | удаление контента быстрее 800 мс | ≥99% ≤800 мс | 1% от 30 млн = 300 000 |
| US-05 | создание/продвижение кампании быстрее 1 600 мс | ≥99% ≤1 600 мс | 1% от 600 000 = 6 000 |

## 9. METRICS

Метки M1–M11 соответствуют точкам измерения на C4-схеме. Сценарные SLO измеряются на точке входа (M1), чтобы учитывать полный пользовательский путь; метрики сервисов и хранилищ объясняют причины нарушения. Метрики AWS managed Redis/RDS берутся из CloudWatch/RDS API; приложение/Envoy экспортируют `/metrics`. В PR3 ServiceMonitor настроен для прикладных сервисов; интеграцию CloudWatch с Prometheus необходимо включить отдельно.

Проверки NFR-02 выполняются controlled AZ failover и восстановлением из backup: сравнивается журнал подтверждённых записей до/после восстановления; региональное переключение проводится ежемесячно. NFR-03 проверяется synthetic read-after-write: записать уникальный маркер в primary, прочитать из primary и read replica, измерить долю stale reads; чтение с реплики допускается после replication watermark/заданного окна. NFR-05 проверяется ежемесячным аудитом размещения кластеров и копий данных.

| Контейнер | Что измеряем и зачем | Метрика/проверка | Источник | SLO |
|---|---|---|---|---|
| API Gateway / Envoy (M1) | Доля 5xx/timeout и end-to-end latency по маршрутам; здесь измеряется пользовательский результат. Ошибки JWKS видны на outbound cluster. | `istio_requests_total`, `istio_request_duration_milliseconds_bucket`, `envoy_cluster_upstream_rq_xx`, `envoy_cluster_upstream_cx_connect_fail` | Istio/Envoy, Prometheus | NFR-01; latency US-01–US-05; доступность Identity Provider — косвенно |
| feed-service (M2) | Задержка сборки ленты, ошибки и доля cache hit; объясняет деградацию US-01a. | `http_server_requests_total`, `http_server_request_duration_seconds_bucket`, `cache_hits_total`, `cache_misses_total` | приложение `/metrics` | NFR-01; latency US-01 |
| post-service (M3) | Ошибки чтения/записи, latency, повторы и корректность операций голоса/комментария/модерации. | `http_server_requests_total`, `http_server_request_duration_seconds_bucket`, `db_write_errors_total`, `idempotency_replays_total` | приложение `/metrics` | NFR-01–03; latency US-01, US-02, US-04 |
| community-service (M4) | Ошибки проверки прав, задержка операций сообщества и отказов авторизации. | `http_server_requests_total`, `http_server_request_duration_seconds_bucket`, `authorization_denied_total` | приложение `/metrics` | NFR-01, NFR-03; latency US-03, US-04 |
| ad-service (M5) | Ошибки создания/продвижения кампаний, latency и cache hit выдачи рекламы. | `campaign_create_total`, `campaign_promote_total`, `http_server_request_duration_seconds_bucket`, `cache_hits_total` | приложение `/metrics` | NFR-01; latency US-05 и косвенно US-01 |
| Redis Cluster (M6) | Память, вытеснения, hit ratio и нагрузка CPU; eviction снижает hit ratio и увеличивает обращения к PostgreSQL. | `BytesUsedForCache`, `Evictions`, `CacheHits`, `CacheMisses`, `EngineCPUUtilization` | AWS CloudWatch API (`AWS/ElastiCache`) | диагностика NFR-01 и latency US-01; отдельный SLO cache hit из допущений |
| post-db (M7) | DB latency/соединения, replication lag и доступность резервных копий. | `DatabaseConnections`, `ReadLatency`, `WriteLatency`, `ReplicaLag`; `DescribeDBSnapshots` → `rds_backup_last_success_timestamp` | AWS CloudWatch (`AWS/RDS`) и RDS API; custom metric формируется интеграцией | NFR-02–04; косвенно NFR-01/latency |
| community-db (M8) | DB latency/соединения, replication lag и наличие ежедневного backup. | `DatabaseConnections`, `ReadLatency`, `WriteLatency`, `ReplicaLag`; `DescribeDBSnapshots` → `rds_backup_last_success_timestamp` | AWS CloudWatch (`AWS/RDS`) и RDS API; custom metric формируется интеграцией | NFR-02–04 |
| ad-db (M9) | DB latency/соединения, replication lag и наличие ежедневного backup. | `DatabaseConnections`, `ReadLatency`, `WriteLatency`, `ReplicaLag`; `DescribeDBSnapshots` → `rds_backup_last_success_timestamp` | AWS CloudWatch (`AWS/RDS`) и RDS API; custom metric формируется интеграцией | NFR-02–04 |
| Региональные DB replicas (M10) | Отставание WAL, межрегиональный RTT и наличие данных во всех трёх регионах. | `ReplicaLag`, `inter_region_rtt_seconds`; ежемесячный failover/region audit и сверка контрольных записей | AWS CloudWatch (`AWS/RDS`); synthetic probe между регионами; RDS API | NFR-02, NFR-05, NFR-06 |
| Prometheus + Operator (M11) | Полнота сбора, доступность targets, объём TSDB и заполнение PVC. | `up`, `prometheus_tsdb_head_series`, `prometheus_tsdb_storage_blocks_bytes`, `prometheus_target_scrapes_exceeded_sample_limit_total`, `kube_persistentvolumeclaim_status_*` | Prometheus self-scrape и kube-state-metrics | диагностика; не заменяет бизнес-SLO |
| Identity Provider (внешняя система) | Доступность OIDC discovery/JWKS на стороне клиента; собственные метрики провайдера недоступны. | `envoy_cluster_upstream_rq_xx`, `envoy_cluster_upstream_cx_connect_fail` на M1; синтетический GET JWKS | Envoy на нашей стороне; synthetic probe | NFR-01 (влияние на auth); отдельный SLO провайдера не контролируется нами |

Метрики `http_server_*`, `cache_*`, `db_write_errors_total`, `idempotency_replays_total` и `campaign_*` — имена, которые должны быть реализованы в приложениях; это требования к instrumentation, а не утверждение, что исходники сервисов уже находятся в репозитории. CloudWatch/RDS интеграция для Redis/RDS также должна быть подключена к Prometheus отдельно от текущих ServiceMonitor.

## 10. Ограничения расчётной модели

Коэффициент пика 3, cache hit ratios 80%/95%/99%/95%, payload sizes и capacity assumptions — расчётные допущения, не результаты production telemetry. Для US-04 и парных операций US-03b/US-05 принято равное распределение 50/50; для трафика SQL применён средний payload 2.08 КБ на операцию, поскольку сериализованные SQL protocol payload ещё не измерены. Источники для последующей калибровки: access logs/API analytics, Redis INFO/keyspace counters, PostgreSQL `pg_stat_statements`, application request counters и нагрузочный тест. Один входной запрос соответствует одной операции workload; внутренний fan-out учитывается в строках связей, но не прибавляется к входному RPS. Контрольная сумма входной связи 1 сверяется с суммой пользовательских операций.
