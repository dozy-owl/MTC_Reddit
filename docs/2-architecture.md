# Reddit — ДЗ №2: C4 Container и трассировка сценариев

## 1. C4, уровень 2 (Container)

Схема показывает один регион. В остальных двух регионах развернуты такие же сервисы; данные реплицируются между регионами (связи 17–19). Сплошные стрелки — синхронные вызовы; пунктирные — фоновые операции или репликация. Номер каждой стрелки используется в трассировке ниже.

```mermaid
flowchart TB
  users["Пользователи<br/>Web / Mobile"]
  gw["API Gateway<br/>Envoy<br/>TLS, JWT, маршрутизация"]
  idp["Identity Provider<br/>Внешняя система, OIDC"]
  feed["feed-service<br/>Go<br/>Формирование ленты"]
  post["post-service<br/>Go<br/>Посты, комментарии, голоса"]
  community["community-service<br/>Go<br/>Сабреддиты, подписки, модераторы"]
  ad["ad-service<br/>Go<br/>Рекламные кампании и выдача рекламы"]
  redis[("Redis Cluster<br/>Кэш ленты, постов и рекламы")]
  postdb[("post-db<br/>PostgreSQL<br/>Посты, комментарии, голоса")]
  communitydb[("community-db<br/>PostgreSQL<br/>Сабреддиты, подписки, модераторы")]
  addb[("ad-db<br/>PostgreSQL<br/>Рекламные кампании")]
  replicas[("Реплики в регионах B и C<br/>PostgreSQL")]
  prom[("Prometheus + Prometheus Operator<br/>мониторинг метрик")]

  users -->|1| gw
  gw -->|2| feed
   gw -->|"3a, 3b, 3c, 3d, 3e"| post
  gw -->|"4a, 4b, 4c"| community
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
  gw -.->|"20a"| prom
  feed -.->|"20b"| prom
  post -.->|"20c"| prom
  community -.->|"20d"| prom
  ad -.->|"20e"| prom
  redis -.->|"20f"| prom
  postdb -.->|"20g"| prom
  communitydb -.->|"20h"| prom
  addb -.->|"20i"| prom
```

### Контейнеры и ответственность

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
| Реплики регионов B и C | Копии данных для геораспределённости | PostgreSQL |

## 2. Примечания

- Связь 6 используется для обновления ключей JWKS от Identity Provider; проверка JWT на обычном запросе выполняется шлюзом по локально закэшированным ключам.
- Связи 17–19 — репликация данных в другие регионы.
- Redis используется как кэш; основное постоянное хранение выполняется в PostgreSQL.
- Идентификаторы пользователя (userId, ownerId, advertiserId, moderatorUserId текущего пользователя) берутся из JWT subject claim; тело запроса и query-параметры их не содержат. JWT проверяется на Envoy.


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
| 1 | 1 | HTTPS GET /feed на Envoy | JWT, userId, pageToken |
| 2 | 2 | GetFeed в feed-service | userId, pageToken |
| 3 | 7a | Redis GET feed key | hit/miss; TTL 60 s; при hit payload около 41 КБ |
| 4 | 8, 9a, 10 | При miss: ListSubscriptions, BatchGetPosts и GetAds | три независимые ветви запускаются параллельно |
| 5 | 14a | SELECT subscriptions | выполняется после вызова 8; только при miss ленты |
| 6 | 11b | Redis MGET post summaries | выполняется внутри post-service после 9a; пакет до 25 summary |
| 7 | 12f | SelectFeedPosts | только если среди 25 summary есть хотя бы один cache miss; вероятность 1 − 0.99^25 ≈ 22.2% |
| 8 | 15a, затем 16a при miss | Redis GET ads; SelectCampaigns | 16a выполняется только при 5% miss ads cache |
| 9 | 1 | Ответ клиенту | feed + ads после завершения параллельных ветвей |
| 10, после ответа | 7b и 15b | Redis SET feed / ads | best effort; не блокирует ответ |

При cache hit на связи 7a шаги 4–8 пропускаются и возвращается готовый feed payload. При miss выполняются три параллельные ветви; внутри каждой ветви вызов к хранилищу следует за вызовом сервиса.

### US-01b — открыть пост

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1 | HTTPS GET /posts/{id} | JWT, postId |
| 2 | 3a | GetPost | postId |
| 3 | 11a | Redis GET post:{id} | hit/miss |
| 4 | 12a | SelectPost | только при 5% cache miss поста |
| 4 | 12b | SelectComments | на каждый getPost; параллельно с 12a при miss |
| 5 | 1 | Ответ клиенту | post + comments |
| 6 | 11c | Redis SET post | заполнение кэша после ответа, best effort |

### US-01c — проголосовать

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1 | HTTPS POST /posts/{id}/vote | JWT, vote, idempotency semantics |
| 2 | 3b | CastVote | userId, postId, vote |
| 3 | 12d | UPSERT vote / update score | запись в primary DB |
| 4 | 1 | Ответ клиенту | vote result |

### US-02 — комментарий

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1 | HTTPS POST /posts/{id}/comments на Envoy | JWT, body, Idempotency-Key |
| 2 | 3c | CreateComment в post-service | передача body и Idempotency-Key |
| 3 | 12c (включая 12g) | CreateComment в одной транзакции: 12g — SELECT idempotency_keys по ключу; если ключ есть и request_hash совпал — вернуть сохранённый ответ; если hash другой — 409; если ключа нет — 12c: INSERT idempotency_keys → INSERT comments → UPDATE posts.comment_count → проверка rowcount = 1, иначе rollback. Успешный путь: 2 SQL-вызова (SELECT + INSERT-блок). Конкурентный конфликт: 3-е обращение — повторный SELECT отдельным statement после ON CONFLICT DO NOTHING. | см. db/post-queries.sql |
| 5 | 1 | Ответ клиенту | commentId; повтор с тем же ключом возвращает прежний результат |

### US-03 — управление сообществом

Ниже три самостоятельных варианта запроса, а не одна обязательная последовательность: создание сообщества, изменение его настроек и назначение модератора.

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1 | HTTPS POST /communities на Envoy | JWT, name, title, description |
| 2 | 4a | CreateCommunity в community-service | валидация и передача данных |
| 3 | 14b | CreateCommunity | INSERT community + owner membership в одной транзакции |
| 4 | 1 | HTTPS PATCH /communities/{id} на Envoy | JWT, title/rules |
| 5 | 4b | UpdateCommunity в community-service | запрос изменения |
| 6 | 14f | CheckOwner | проверка владельца до изменения |
| 7 | 14c | UpdateCommunity | UPDATE community после успешной проверки |
| 8 | 1 | HTTPS POST /communities/{id}/moderators на Envoy | JWT, moderatorUserId |
| 9 | 4c | AddModerator в community-service | запрос назначения |
| 10 | 14f | CheckOwner | проверка владельца до изменения |
| 11 | 14d | AddModerator | INSERT membership после успешной проверки |

### US-04 — модерация

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1 | 1 | HTTPS DELETE /posts/{id} или /comments/{id} на Envoy | JWT, moderatorId, reason |
| 2 | 3d/3e | RemovePost / RemoveComment в post-service | передача команды удаления |
| 3 | 13 | CheckModerator в community-service | проверка полномочий модератора |
| 4 | 14e | CheckModerator в community-db | чтение роли/членства |
| 5 | 12e/12h | SoftDeletePost / SoftDeleteComment | deleted_at и обновление счётчика в post-db |
| 6 | 11d | InvalidatePostCache | DEL post:{id} и связанных feed cache keys |
| 7 | 1 | Ответ клиенту | 204 No Content |

### US-05 — реклама

Создание и продвижение кампании — две самостоятельные операции. Они не обязаны выполняться в одном запросе или непосредственно друг за другом.

| Шаг | Связь | Операция | Данные |
|---|---|---|---|
| 1a | 1, 5 | POST /campaigns | advertiserId, budget, targeting; запрос создания |
| 2a | 16b | CreateCampaign | INSERT campaign и запись Idempotency-Key в одной транзакции |
| 3a | 1 | Ответ 201/200 | campaignId, status |
| 1b | 1, 5 | POST /campaigns/{id}/promote | отдельный запрос продвижения |
| 2b | 16b | PromoteCampaign | UPDATE is_promoted=true; повтор устанавливает то же конечное состояние |
| 3b | 1 | Ответ 200 | campaignId, isPromoted=true |


Запись idempotency_keys и создание сущности выполняются в одной транзакции; при ошибке любой операции (включая UPDATE posts с rowcount != 1) транзакция откатывается, ключ не фиксируется. Конкурентный запрос блокируется на уникальном индексе до завершения первого; после коммита первого запроса второй отдельным SQL statement читает сохранённый результат и сравнивает request_hash. Обработка рассчитана на READ COMMITTED; для других уровней изоляции — обработка serialization failure.

## 5. CONTRACTS

| Связь | Откуда → куда | Протокол | Операция | Идемпотентность | Повторять | Не повторять |
|---|---|---|---|---|---|---|
| 1 | Client → Envoy | HTTPS sync | GET /feed; GET /posts/{id}; POST /posts/{id}/vote; POST /posts/{id}/comments; POST/PATCH /communities; POST /communities/{id}/moderators; DELETE /posts/{id}; DELETE /comments/{id}; POST /campaigns; POST /campaigns/{id}/promote | GET идемпотентны; writes используют UPSERT, конечное состояние или Idempotency-Key | 408, 429, 502, 503, 504 | 400, 401, 403, 404, 409, 422 |
| 2 | Envoy → feed-service | HTTP sync | GetFeed | да, read | timeout, 502, 503, 504 | 4xx |
| 3a | Envoy → post-service | HTTP sync | GetPost | да, read | timeout, 502, 503, 504 | 4xx |
| 3b | Envoy → post-service | HTTP sync | CastVote | да, UPSERT по (user_id, post_id) | timeout при повторе с тем же payload, 429, 503 | 400, 401, 403, 404, 409 |
| 3c | Envoy → post-service | HTTP sync | CreateComment | да, Idempotency-Key + уникальный индекс | timeout/502/503 с тем же ключом | 400, 401, 403, 404, 422 |
| 3d/3e | Envoy → post-service | HTTP sync | RemovePost / RemoveComment | да, soft-delete | timeout, 503 | 400, 401, 403, 404 |
| 4a | Envoy → community-service | HTTP sync | CreateCommunity | да, уникальный slug + idempotency key | timeout, 503 с тем же ключом | 400, 401, 403, 409, 422 |
| 4b | Envoy → community-service | HTTP sync | UpdateCommunity | да, конечное состояние | timeout, 503 | 400, 401, 403, 404, 409 |
| 4c | Envoy → community-service | HTTP sync | AddModerator | да, уникальная пара community/user | timeout, 503 | 400, 401, 403, 404, 409 |
| 5a | Envoy → ad-service | HTTP sync | CreateCampaign | да, Idempotency-Key + request_hash | timeout, 503 с тем же ключом | 400, 401, 403, 422, 409 |
| 5b | Envoy → ad-service | HTTP sync | PromoteCampaign | да (идемпотентность конечного состояния is_promoted=true) | timeout, 503 | 400, 401, 403, 404 || 6 | Envoy → Identity Provider | HTTPS background | RefreshJWKS | да, GET | timeout, 429, 5xx | 4xx кроме 429 |
| 7a | feed-service → Redis | RESP sync | GET feed cache | да, read | timeout: fallback to source | invalid key/serialization |
| 7b | feed-service → Redis | RESP async/best effort | SET feed cache | да, overwrite | timeout/reconnect; после ответа | invalid key/serialization |
| 8 | feed-service → community-service | HTTP sync | ListSubscriptions | да, read | timeout, 503 | 4xx |
| 9a | feed-service → post-service | gRPC sync | BatchGetPosts | да, read | UNAVAILABLE, DEADLINE_EXCEEDED | INVALID_ARGUMENT, NOT_FOUND |
| 10 | feed-service → ad-service | HTTP sync | GetAds | да, read | timeout, 503 | 4xx |
| 11a | post-service → Redis | RESP sync | GET post | да, read | timeout: DB fallback | invalid key |
| 11b | post-service → Redis | RESP sync | GET post summary | да, read | timeout: DB fallback | invalid key |
| 11c | post-service → Redis | RESP async/best effort | SET post | да, overwrite | retry bounded; after response | invalid key |
| 11d | post-service → Redis | RESP sync | DEL post/feed cache | да, idempotent delete | retry before ack, bounded | invalid key |
| 12a | post-service → post-db | PostgreSQL sync | SelectPost | read; повтор безопасен | timeout/reset (ограниченно) | invalid SQL/permission |
| 12b | post-service → post-db | PostgreSQL sync | SelectComments | read; повтор безопасен | timeout/reset (ограниченно) | invalid SQL/permission |
| 12c | post-service → post-db | PostgreSQL sync | CreateComment | Idempotency-Key + unique constraint | deadlock/serialization/reset с тем же ключом | constraint/FK violation |
| 12d | post-service → post-db | PostgreSQL sync | UpsertVote | UPSERT по (user_id, post_id) | transient DB errors с тем же payload | invalid input/FK violation |
| 12e | post-service → post-db | PostgreSQL sync | SoftDeletePost | конечное состояние deleted_at != NULL | transient DB errors | invalid SQL/permission |
| 12f | post-service → post-db | PostgreSQL sync | SelectFeedPosts | read; повтор безопасен | timeout/reset | invalid SQL/permission |
| 12g | post-service → post-db | PostgreSQL sync | CheckIdempotency | read; отдельный SQL-запрос внутри транзакции 12c; отдельного внешнего вызова нет | — | — |
| 12h | post-service → post-db | PostgreSQL sync | SoftDeleteComment | конечное состояние deleted_at != NULL | transient DB errors | invalid SQL/permission |
| 13 | post-service → community-service | HTTP sync | CheckModerator | да, read | timeout, 503 | 4xx |
| 14a | community-service → community-db | PostgreSQL sync | ListSubscriptions | да, read | timeout/reset, bounded | invalid SQL, permission |
| 14b | community-service → community-db | PostgreSQL sync | CreateCommunity | только с тем же idempotency key/slug | deadlock/serialization/reset | unique/FK violation |
| 14c | community-service → community-db | PostgreSQL sync | UpdateCommunity | да, конечное состояние | deadlock/serialization/reset | invalid input/permission |
| 14d | community-service → community-db | PostgreSQL sync | AddModerator | да, unique (community,user) | deadlock/serialization/reset | FK/permission |
| 14e | community-service → community-db | PostgreSQL sync | CheckModerator | да, read | timeout/reset, bounded | invalid SQL, permission |
| 14f | community-service → community-db | PostgreSQL sync | CheckOwner | да, read; выполняется до UpdateCommunity/AddModerator | timeout/reset, bounded | invalid SQL, permission |
| 15a | ad-service → Redis | RESP sync | GET ads cache | да, read | timeout: fallback to DB | invalid key |
| 15b | ad-service → Redis | RESP async/best effort | SET ads cache | да, overwrite | reconnect; после ответа | invalid key |
| 16a | ad-service → ad-db | PostgreSQL sync | SelectCampaigns | да, read | timeout, connection reset | invalid SQL, permission error |
| 16b | ad-service → ad-db | PostgreSQL sync | CreateCampaign | да, Idempotency-Key + request_hash + response_json | deadlock/reset с тем же ключом | constraint violation, 409 при hash mismatch |
| 16c | ad-service → ad-db | PostgreSQL sync | PromoteCampaign | да, конечное состояние is_promoted=true | deadlock/reset | 0 строк → 403/404 |
| 17 | post-db → regional replicas | PostgreSQL streaming replication | WAL replication | доставка WAL повторяема | reconnect | конфликт конфигурации/неверная версия |
| 18 | community-db → regional replicas | PostgreSQL streaming replication | WAL replication | доставка WAL повторяема | reconnect | конфликт конфигурации/неверная версия |
| 19 | ad-db → regional replicas | PostgreSQL streaming replication | WAL replication | доставка WAL повторяема | reconnect | конфликт конфигурации/неверная версия |
| 20a–20i | Контейнеры → Prometheus | HTTP scrape (HTTPS только если TLS настроен) | /metrics | да, read | При ошибке scrape сбор помечается как неуспешный; следующая попытка — в следующем запланированном интервале сбора. Правила HTTP-retry API к scrape не применяются. | — |

## 6. LOAD и TRAFFIC

Расчёт ведётся по операциям workload из ДЗ1. Пиковый RPS = средний RPS $\times$ 3. Для US-03b 20 000 операций/сутки и US-05 20 000 операций/сутки — это суммарные количества двух операций в каждой группе; для расчёта принято равное распределение 50/50. Один вызов feed-service к post-service передаёт пакет из 25 постов. Кэш ленты хранит готовый ответ: при cache hit внутренние вызовы community/post/ad не выполняются; при miss выполняются все три ветви. Вызов к ad-service имеет собственный cache hit 95%.

| Связь | Средний RPS: расчёт | Пиковый RPS: расчёт | Что учтено |
|---|---:|---:|---|
| 1 | 2 130.15 | 6 390.45 | сумма входных операций workload |
| 2 | 1 157.41 | 3 472.22 | US-01a getFeed |
| 3a | 578.70 | 1 736.11 | US-01b getPost |
| 3b | 347.22 | 1 041.67 | US-01c castVote |
| 3c | 34.72 | 104.17 | US-02 createComment |
| 3d/3e | 11.57 | 34.72 | US-04, removePost/removeComment вместе |
| 4a | 0.058 | 0.174 | US-03a createCommunity |
| 4b | 0.116 | 0.347 | половина US-03b: updateCommunity |
| 4c | 0.116 | 0.347 | половина US-03b: appointModerator |
| 5 | 0.231 | 0.694 | US-05, createCampaign/promoteCampaign вместе |
| 6 | 0.00333 | 0.00333 | фоновое обновление JWKS раз в 300 с |
| 7a | 1 157.41 | 3 472.22 | Redis GET feed; hit/miss определяется здесь |
| 7b | 231.48 | 694.44 | SET feed при 20% miss: 1 157.41 $\times$ 0.20 |
| 8 | 231.48 | 694.44 | ListSubscriptions только при miss ленты |
| 9a | 231.48 | 694.44 | один BatchGetPosts на каждый miss ленты, пакет 25 постов |
| 10 | 231.48 | 694.44 | GetAds только при miss ленты |
| 11a | 578.70 | 1 736.11 | Redis GET post при getPost |
| 11b | 231.48 | 694.44 | Redis MGET 25 post summaries на каждый miss ленты; одна пакетная команда |
| 11c | 28.94 | 86.81 | SET post при 5% miss getPost: 578.70 $\times$ 0.05 |
| 11d | 11.57 | 34.72 | cache invalidation при US-04 |
| 12a | 28.94 | 86.81 | SelectPost: 5% miss getPost |
| 12b | 578.70 | 1 736.11 | SelectComments: один запрос на getPost |
| 12c | 34.72 | 104.17 | CreateComment |
| 12d | 347.22 | 1 041.67 | UpsertVote |
| 12e + 12h | 11.57 | 34.72 | SoftDeletePost + SoftDeleteComment; суммарно |
| 12f | 51.43 | 154.29 | batch DB query при хотя бы одном miss среди 25 cached summaries: 231.48 $\times$ (1 − 0.99^25) |
| 12g | 34.72 | 104.17 | CheckIdempotency — отдельный SQL-запрос внутри транзакции 12c; отдельного внешнего вызова/пользовательской операции нет; RPS равен 12c |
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
| 16b | 0.231 | 0.694 | CreateCampaign + PromoteCampaign, суммарно; каждая операция около 0.116 RPS |
| 17 | 405.61 | 1 216.83 | оценка WAL по 35.045 млн записей/сутки из ДЗ1 |
| 18 | 0.289 | 0.868 | оценка WAL по 25 000 операций/сутки |
| 19 | 0.231 | 0.694 | оценка WAL по 20 000 операций/сутки |

**Проверка fan-out:** связь 1 остаётся 2 130.15 RPS. Сумма входных пользовательских связей 2, 3a–3e, 4a–4c и 5 должна совпадать с ней с учётом объединённых сценариев и групповых строк. Внутренние вызовы не прибавляются к входному RPS. Успешный cache hit по feed исключает связи 8, 9a, 10; feed miss составляет 20% потока. Для US-03b и US-05 распределение операций 50/50 — явное допущение, которое следует заменить фактической статистикой при её появлении.

| Связь | Размер запроса + ответа | Источник размера | Средний МБ/с | Пиковый МБ/с |
|---|---:|---|---:|---:|
| 1 | 26.3 КБ (средневзвешенно) | workload ДЗ1, сумма payload / число входных запросов | 56.02 | 168.07 |
| 2 | 41 КБ | feed response из workload | 47.45 | 142.36 |
| 3a | 14 КБ | getPost request/response | 8.10 | 24.31 |
| 3b | 0.8 КБ | vote request/response | 0.28 | 0.83 |
| 3c | 2.5 КБ | comment request/response | 0.09 | 0.26 |
| 3d/3e | 0.6 КБ | moderation request/response | 0.007 | 0.021 |
| 4a | 3 КБ | createCommunity request/response | 0.00017 | 0.00052 |
| 4b/4c | 2 КБ | update/appoint request/response | 0.00023 | 0.00069 |
| 5 | 4 КБ | campaign request/response | 0.00092 | 0.00278 |
| 6 | 5 КБ | оценка размера JWKS document | <0.001 | <0.001 |
| 7a | 33 КБ (средневзвешенно) | GET key + 80% hit $\times$ 41 КБ payload; 20% miss | 38.19 | 114.57 |
| 7b | 41 КБ | SET feed payload при miss | 9.49 | 28.47 |
| 8 | 1 КБ | subscription IDs | 0.23 | 0.69 |
| 9a | 325 КБ | 25 $\times$ 13 КБ, batch request/response estimate | 75.23 | 225.69 |
| 10 | 2 КБ | GetAds request/response | 0.46 | 1.39 |
| 11a | 12.55 КБ (средневзвешенно) | GET key + 95% hit $\times$ 13 КБ payload; 5% miss | 7.26 | 21.78 |
| 11b | 325 КБ | Redis MGET 25 summaries, 25 $\times$ 13 КБ | 75.23 | 225.69 |
| 11c | 13 КБ | SET post cache payload | 0.38 | 1.13 |
| 11d | 0.2 КБ | Redis DEL keys | 0.002 | 0.007 |
| 12a–12h | в среднем 2.08 КБ | взвешенная оценка SQL request/response по RPS операций 12a–12h | 2.26 | 6.79 |
| 13 | 0.5 КБ | CheckModerator request/response | 0.006 | 0.017 |
| 14a–14f | 1 КБ | оценка SQL request/response $\times$ 243.9 RPS | 0.24 | 0.73 |
| 15a | 0.2 КБ | Redis GET ads key | 0.046 | 0.139 |
| 15b | 2 КБ | Redis SET ads payload | 0.023 | 0.069 |
| 16a | 4 КБ | SelectCampaigns при miss ads cache | 0.046 | 0.139 |
| 16b | 4 КБ | CreateCampaign/PromoteCampaign request/response | 0.00092 | 0.00278 |
| 17 | WAL stream, 1 КБ/запись | оценка 35.045 млн записей/сутки | 0.406 | 1.217 |
| 18 | WAL stream, 1 КБ/запись | оценка 25 тыс. записей/сутки | 0.00029 | 0.00087 |
| 19 | WAL stream, 1 КБ/запись | оценка 20 тыс. записей/сутки | 0.00023 | 0.00069 |

Для трафика используется десятичное преобразование: МБ/с = RPS $\times$ размер в КБ / 1 000. Размеры payload — оценки из workload, а не измеренные размеры сериализованных HTTP/gRPC/Redis сообщений; для точного sizing нужны замеры на сериализованном трафике. Для batch-операций 325 КБ — размер пакета из 25 постов.

## 7. BUDGET

Значения — бюджеты end-to-end; вложенные вызовы не должны превышать бюджет родителя. Суммируются последовательные участки, параллельные учитываются по максимуму. Для cache-miss ветвей учитывается медленный DB путь, а не только быстрый cache hit. В таблице 7.1 указаны таймауты одной попытки и максимумы с retry; для внутренних вызовов отдельно добавлен сервисный overhead. Родительский timeout должен быть больше суммы/максимума вложенного участка.

### US-01 p99 = 500 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Client → Envoy (1) | последовательно | 1 $\times$ 40 мс | 40 мс |
| Envoy → feed (2) | последовательно | 1 $\times$ 380 мс; включает внутренний fan-out | 380 мс |
| feed cache lookup (7a) | внутри feed | 1 $\times$ 5 мс | включён в 380 мс |
| subscriptions (8 + 14a) | последовательный участок при miss | 1 $\times$ 70 мс DB + 20 мс service overhead = 90 мс | включён в 380 мс |
| post batch (9a + 11b + 12f) | параллельно ads | 1 $\times$ 170 мс DB + 20 мс service overhead = 190 мс | включён в 380 мс |
| ads (10 + 15a/16a) | параллельно post | 1 $\times$ 110 мс DB + 20 мс service overhead = 130 мс | включён в 380 мс |
| сериализация/ответ | последовательно | 1 $\times$ 40 мс | 40 мс |
| **Итого worst-case miss** | | | **460 мс ≤ 500 мс** |

### Дополнительные бюджеты US-01: getPost и castVote

| Сценарий | Последовательный путь | Максимум |
|---|---|---:|
| getPost | client/gateway 40 + post-service 350 end-to-end (Redis GET 5; при miss DB 210; комментарии параллельно) + response 40 | 430 мс ≤ 500 мс |
| castVote | client/gateway 40 + post-service 80 + DB UpsertVote 210 + response 40 | 370 мс ≤ 500 мс |

### US-02 p99 = 800 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + app overhead (1, 3c) | последовательно | 1 $\times$ 100 мс: TLS, JWT, маршрутизация Envoy, приём запроса, сериализация | 100 мс |
| запись комментария (12c, включая 12g) | последовательно | 2 $\times$ 250 мс + 20 мс = 520 мс: SELECT idempotency_keys + INSERT-блок | 520 мс |
| обработка и ответ | последовательно | формирование ответа, обратная передача через Envoy, сетевой ответ | 120 мс |
| **Итого** | | | **740 мс ≤ 800 мс** |

US-02 total = 740 = 3c (620) + ответ (120)

### US-03 p99 = 1200 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + community-service | последовательно | 1 $\times$ 150 мс | 150 мс |
| проверка прав + community-db | последовательно | 2 $\times$ 250 мс + 20 мс = 520 мс | 520 мс |
| бизнес-логика/ответ | последовательно | — | 250 мс |
| **Итого** | | | **920 мс ≤ 1 200 мс** |

### US-04 p99 = 800 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + post-service | последовательно | 1 $\times$ 150 мс | 150 мс |
| CheckModerator (13 включает внутренний 14e) | последовательно | 2 $\times$ 50 мс + 10 мс + 20 мс service overhead = 130 мс | 130 мс |
| soft-delete DB + cache invalidation | последовательно | DB 2 $\times$ 100 + 10; Redis 2 $\times$ 10 + 5 | 235 мс |
| ответ | последовательно | — | 100 мс |
| **Итого** | | | **615 мс ≤ 800 мс** |

### US-05 p99 = 1600 мс

| Участок | Тип | Таймаут и повторы | Бюджет |
|---|---|---|---:|
| Gateway + ad-service | последовательно | 1 $\times$ 100 мс | 100 мс |
| validation + ad-db (16b) | последовательно | 2 $\times$ 300 мс + 20 мс = 620 мс | 620 мс |
| ответ | последовательно | — | 300 мс |
| **Итого** | | | **1020 мс ≤ 1600 мс** |

### Фоновые связи

| Связь | Цель | Таймаут/повторы | Бюджет |
|---|---|---|---:|
| 7b, 11c, 15b | заполнение кэша | 2 попытки $\times$ 100 мс, backoff 100 мс | 300 мс; не блокирует ответ |
| 17–19 | межрегиональная репликация | непрерывный поток WAL, reconnect | p95 inter-region RTT ≤300 мс по NFR-06; replication lag измеряется отдельно и задаётся отдельным RPO/SLO |

### 7.1. Таймауты синхронных связей

Все значения — таймауты на одну попытку. Повтор допускается только для transient ошибок, перечисленных в CONTRACTS. `n $\times$ t + (n−1) $\times$ p` — максимальное время с учётом повторов.

| Связь | Операция | Попытки $\times$ таймаут + пауза | Максимум |
|---|---|---:|---:|
| 1 | HTTPS client → Envoy | 1 $\times$ 40 мс | 40 мс |
| 2 | GetFeed | 1 $\times$ 380 мс end-to-end | 380 мс; includes nested service calls and fan-out |
| 3a | GetPost | 1 $\times$ 350 мс end-to-end | 350 мс |
| 3b | CastVote | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 3c | CreateComment (до формирования и передачи ответа) | 2 $\times$ 250 мс + 20 мс + 100 мс app/gateway overhead | 620 мс |
| 3d/3e | RemovePost / RemoveComment end-to-end | 1 $\times$ 615 мс (150 + 130 + 235 + 100 мс вложенных участков) | 615 мс |
| 4a | CreateCommunity | 2 $\times$ 250 мс + 20 мс + 30 ms app margin | 550 мс |
| 4b/4c | UpdateCommunity / AddModerator | 2 $\times$ 250 мс + 20 мс + 30 ms app margin | 550 мс |
| 5 | CreateCampaign / PromoteCampaign | 2 $\times$ 300 мс + 20 мс + 30 ms app margin | 650 мс |
| 6 | RefreshJWKS | 2 $\times$ 500 мс + 100 мс | 1 100 мс; фон |
| 7a | Redis GET feed | 1 $\times$ 5 мс | 5 мс; miss/timeout → источник |
| 7b | Redis SET feed | 2 $\times$ 100 мс + 100 мс | 300 мс; после ответа |
| 8 | ListSubscriptions end-to-end | 2 $\times$ 30 мс + 10 мс + 20 мс service overhead | 90 мс |
| 9a | BatchGetPosts gRPC end-to-end | 2 $\times$ 80 мс + 10 мс + 20 мс service overhead | 190 мс |
| 10 | GetAds incl. cache-miss DB read | 2 $\times$ 50 мс + 10 мс + 20 мс service overhead | 130 мс |
| 11a/11b | Redis GET post | 1 $\times$ 5 мс | 5 мс; miss → DB |
| 11c | Redis SET post | 2 $\times$ 100 мс + 100 мс | 300 мс; после ответа |
| 11d | Redis DEL cache | 2 $\times$ 10 мс + 5 мс | 25 мс; retry before ack |
| 12a | SelectPost | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 12b | SelectComments | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 12c | CreateComment | 2 $\times$ 250 мс + 20 мс | 520 мс |
| 12d | UpsertVote | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 12e | SoftDeletePost | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 12f | SelectFeedPosts | 2 $\times$ 80 мс + 10 мс | 170 мс |
| 12g | CheckIdempotency | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 12h | SoftDeleteComment | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 13 | CheckModerator HTTP end-to-end | 2 $\times$ 50 мс + 10 мс + 20 мс service overhead | 130 мс |
| 14a | ListSubscriptions | 2 $\times$ 30 мс + 10 мс | 70 мс |
| 14b | CreateCommunity | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 14c | UpdateCommunity | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 14d | AddModerator | 2 $\times$ 100 мс + 10 мс | 210 мс |
| 14e | CheckModerator | 2 $\times$ 50 мс + 10 мс | 110 мс |
| 14f | CheckOwner | 2 $\times$ 50 мс + 10 мс | 110 мс |
| 15a | Redis GET ads | 1 $\times$ 5 мс | 5 мс; miss → DB |
| 15b | Redis SET ads | 2 $\times$ 100 мс + 100 мс | 300 мс; после ответа |
| 16a | SelectCampaigns | 2 $\times$ 50 мс + 10 мс | 110 мс |
| 16b | CreateCampaign / PromoteCampaign | 2 $\times$ 300 мс + 20 мс | 620 мс |

Для межрегиональной репликации 17–19 повтор выполняет механизм PostgreSQL streaming replication: соединение восстанавливается автоматически, а отставание измеряется отдельно; целевой предел — p95 ≤300 мс по NFR-06.

## 8. SLO и error budget

Окно — скользящие 30 дней. Объём запросов берётся из workload модели; бюджеты приблизительные. NFR-02 трактуется как доля сохранённых подтверждённых записей 99.999% за 30 суток. Multi-AZ RDS защищает от отказа AZ в primary-регионе; межрегиональная репликация асинхронна, поэтому при полной потере primary-региона возможна потеря WAL, ещё не доставленного в standby. Архитектура не обещает RPO=0 для такого отказа; это ограничение учтено в описании границ SLO.

| НФТ | Хорошее событие/состояние | SLO и окно | Бюджет ошибок |
|---|---|---|---|
| NFR-01 availability 99.9% | HTTP-запрос завершён не 5xx и не gateway timeout | ≥99.9% за 30 дней | 0.1%; при 184.045 млн операций/сутки — около 184 045 неуспешных запросов/сутки при равномерном трафике; эквивалент 43.2 мин простоя/30 дней |
| NFR-02 durability 99.999% | подтверждённая запись остаётся доступной после отказа в пределах заявленного сценария восстановления; проверяется числом подтверждённых записей до/после восстановления | не менее 99.999% подтверждённых записей за скользящие 30 суток; проверка после тестов AZ и регионального восстановления. Межрегиональная репликация асинхронная, поэтому абсолютный RPO=0 для потери primary-региона не заявляется | 0.001% записей; при 35.045 млн записей/сутки и 30 сутках: 35.045 млн $\times$ 30 $\times$ 0.00001 = **10 513.5 записей** (теоретический бюджет; операционная цель должна быть существенно строже) |
| NFR-03 consistency 99.9% | чтение после подтверждённой записи соответствует последнему подтверждённому значению в пределах локального региона | ≥99.9% проверочных чтений/записей за 30 дней | 0.1%; проверять 1 млн sampled операций — ≤1 000 несогласованных |
| NFR-04 daily backups | успешный backup каждой БД за последние 24 часа | 100% ежедневных запусков за 30 дней | 0 пропущенных ежедневных backup; 1 неуспешный запуск требует немедленного повторения |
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

Проверки NFR-02 выполняются регулярным тестом восстановления и failover: controlled AZ failover для Multi-AZ RDS, проверка непрерывности подтверждённых записей и ежемесячное учение регионального переключения (manual promotion). NFR-03 проверяется synthetic read-after-write: записать уникальный маркер в primary, прочитать из primary и региональной read replica, измерить stale-read rate отдельно; чтение из replica допускается только после установленного replication watermark/окна.


| Контейнер | Что измеряем и зачем | Метрика/проверка | Источник | SLO |
|---|---|---|---|---|
| API Gateway / Envoy | доля успешных запросов и latency | envoy_cluster_upstream_rq_xx, envoy_http_downstream_rq_time | Envoy stats / Prometheus | NFR-01, latency |
| feed-service | latency, ошибки, cache hit | http_server_request_duration_seconds, http_server_requests_total, cache_hits_total | приложение | NFR-01 |
| post-service | latency и успешность write | http_server_request_duration_seconds, db_write_errors_total | приложение | NFR-01–03 |
| community-service | ошибки прав и DB | http_server_requests_total, authorization_denied_total | приложение | NFR-01, NFR-03 |
| ad-service | создание кампаний и latency | campaign_create_total, http_server_request_duration_seconds | приложение | NFR-01 |
| Redis Cluster | память, hit ratio, доступность | redis_up, redis_memory_used_bytes, redis_keyspace_hits_total / redis_keyspace_misses_total | redis_exporter | диагностика |
| post-db | транзакции, replication lag, backup | pg_stat_database_xact_commit, pg_replication_lag, AWS/RDS backup status через CloudWatch `AWS/RDS:BackupRetentionPeriod` + RDS API `DescribeDBSnapshots` (собственная экспортируемая метрика `rds_backup_last_success_timestamp`) | postgres_exporter / cloud API | NFR-02–04 |
| community-db | транзакции, replication lag, backup | pg_stat_database_xact_commit, pg_replication_lag, AWS/RDS backup status через CloudWatch `AWS/RDS:BackupRetentionPeriod` + RDS API `DescribeDBSnapshots` (собственная экспортируемая метрика `rds_backup_last_success_timestamp`) | postgres_exporter / cloud API | NFR-02–04 |
| ad-db | транзакции, backup | pg_stat_database_xact_commit, AWS/RDS backup status через CloudWatch `AWS/RDS:BackupRetentionPeriod` + RDS API `DescribeDBSnapshots` (собственная экспортируемая метрика `rds_backup_last_success_timestamp`) | postgres_exporter / cloud API | NFR-02–04 |
| Prometheus / Operator | доступность сбора, ошибки scrape, объём TSDB и заполнение PVC | up, prometheus_tsdb_head_series, prometheus_tsdb_storage_blocks_bytes, prometheus_target_scrapes_exceeded_sample_limit_total, kube_persistentvolumeclaim_status_* | Prometheus self-scrape и kube-state-metrics | диагностика; косвенно NFR-01–06 |
| Identity Provider | доступность JWKS endpoint | envoy_cluster_upstream_rq_xx, envoy_cluster_upstream_cx_connect_fail | Envoy stats на шлюзе | NFR-01 |
| региональные DB replicas | отставание WAL и наличие трёх регионов | pg_replication_lag; inter_region_request_duration_seconds; ежемесячный аудит регионов | postgres_exporter, приложение и AWS API | NFR-05, NFR-06 |





## 10. Ограничения расчётной модели

Коэффициент пика 3, cache hit ratios 80%/95%/99%/95%, payload sizes и capacity assumptions — расчётные допущения, не результаты production telemetry. Источники для последующей калибровки: access logs/API analytics, Redis INFO/keyspace counters, PostgreSQL `pg_stat_statements`, application request counters и нагрузочный тест. Один входной запрос соответствует одной операции workload; внутренний fan-out учитывается в строках связей, но не прибавляется к входному RPS. Контрольная сумма входной связи 1 сверяется с суммой пользовательских операций.
