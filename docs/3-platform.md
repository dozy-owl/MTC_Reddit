# Reddit — ДЗ 3

## 1. Исходные данные и выбор платформы

Используется архитектура ДЗ 2: Envoy/Istio Gateway, `feed-service`, `post-service`, `community-service`, `ad-service`, Redis и три PostgreSQL БД.

Prod размещается в трёх AWS регионах (`us-east-1` — primary write; `us-west-2`, `eu-west-1` — региональные копии и чтение). NFR-05 требует не менее трёх регионов; NFR-06 ограничивает межрегиональный p95 значением 300 мс. Три AZ одного региона не считаются тремя регионами. AWS выбран благодаря наличию managed EKS, RDS и ElastiCache в трёх регионах.

В каждом регионе — отдельный EKS-кластер с тремя зонами доступности и одинаковыми Helm-чартами. PostgreSQL primary находится в `us-east-1`, cross-region read replicas — в двух других регионах.

Запись голосований, комментариев, сообществ и кампаний направляется в primary. Для read-your-writes чтение после записи также направляется в primary. В регионах B/C write timeout составляет не менее 500 мс. Повторные non-idempotent writes без Idempotency-Key не выполняются. При удалённой записи пользовательские latency SLO могут быть нарушены; для их строгого соблюдения потребуется региональная write ownership/sharding, что выходит за рамки текущей модели. Региональные read replicas обслуживают чтения с допустимым отставанием. Redis — локальный восстанавливаемый кэш в каждом регионе.

## 2. C4 Deployment

Исходник: [deployment.puml](diagrams/deployment.puml).

В каждом регионе развёрнуты:
- EKS с тремя зонами;
- Istio ingress gateway и sidecar proxy;
- четыре прикладных сервиса;
- Prometheus и Prometheus Operator;
- региональный Redis cache.

В primary-регионе находятся три managed PostgreSQL primary. В двух других регионах размещены read replicas каждой БД.

Используется in-tree controller с аннотацией `service.beta.kubernetes.io/aws-load-balancer-type: nlb`; он deprecated. При переходе на внешний AWS Load Balancer Controller потребуется `lb_controller.tf` и IRSA. Внешний DNS управляется вне этого репозитория; latency/health routing не входит в выбранную схему.

## 3. REPLICAS — расчёт числа реплик

<!-- ### Расчёт нагрузки по операциям ДЗ2

Значения LOAD из ДЗ2 пересчитаны в peak RPS с коэффициентом пика 3. Региональный штатный поток равен общему peak / 3. При потере одного региона два оставшихся принимают общий поток / 2.

Для sizing принят capacity на pod при CPU target 70%; значения должны быть подтверждены нагрузочным тестом.

| Сервис / операция | Peak global RPS по LOAD ДЗ2 | Регион штатно (/3) | Регион при потере региона (/2) | Capacity pod | Минимум для отказа региона |
|---|---:|---:|---:|---:|---:|
| feed-service: getFeed | 3 472 | 1 157 | 1 736 | 200 RPS | 9 |
| post-service: getPost | 1 736 | 579 | 868 | 200 RPS | 5 |
| post-service: castVote | 1 042 | 347 | 521 | 100 RPS | 6 |
| post-service: createComment | 104 | 35 | 52 | 50 RPS | 2 |
| post-service: batch hydration (25 post IDs, связь 9a) | 694 (20% от getFeed) | 231 | 347 | 200 batch RPS | 2 |
| post-service: moderation | 35 | 12 | 17 | 50 RPS | 1 |
| community-service: subscriptions + moderation + community writes | 731 global estimated service calls | 244 | 366 | 150 RPS | 3 |
| ad-service: GetAds | 694 (20% от getFeed) | 231 | 347 | 250 RPS | 2 |

### Обоснование производительности реплик -->

Значения RPS на реплику  – допущения.

Для расчёта используется сценарий отказа одного региона: нагрузка распределяется между двумя оставшимися регионами. При целевой загрузке HPA 70% от `requests.cpu` дополнительно рассчитывается условный CPU-бюджет одного запроса:

$$
T_{CPU} = \frac{requests.cpu \cdot 0.7}{RPS_{replica}}
$$

Это максимальный средний CPU-бюджет на запрос при заданной производительности и целевой загрузке CPU, а не измеренное время обработки.

#### Расчёт нагрузки и CPU-бюджета

| Сервис / операция | Пиковая нагрузка из ДЗ2, RPS (глобально) | Нагрузка на один регион при отказе региона, RPS | Принятая производительность, RPS/реплику | Число реплик | Требуемая производительность на реплику, RPS | CPU requests | CPU-бюджет на запрос |
|---|---:|---:|---:|---:|---:|---:|---:|
| `feed-service / getFeed` | 3472.22 | 1736.11 | 200 | 9 | 192.90 | 500m | 1.75 мс |
| `post-service / getPost` | 1736.11 | 868.06 | 200 | Общий пул: 13 | — | 750m | 2.63 мс |
| `post-service / castVote` | 1041.67 | 520.84 | 100 | Общий пул: 13 | — | 750m | 5.25 мс |
| `post-service / createComment` | 104.17 | 52.09 | 50 | Общий пул: 13 | — | 750m | 10.50 мс |
| `post-service / BatchGetPosts` | 694.44 | 347.22 | 200 | Общий пул: 13 | — | 750m | 2.63 мс |
| `post-service / moderation` | 34.72 | 17.36 | 50 | Общий пул: 13 | — | 750m | 10.50 мс |
| `community-service` | 731 | 366 | 150 | 3 | 122.00 | 300m | 1.40 мс |
| `ad-service / GetAds` | 694.44 | 347.22 | 250 | 2 | 173.61 | 300m | 0.84 мс |

Для `feed-service`, `community-service` и `ad-service` требуемая производительность одной реплики рассчитывается делением региональной нагрузки на число реплик. Например, для `feed-service`:

$$
RPS_{replica} = \frac{3472.22 / 2}{9} = 192.90
$$

Суммарная принятая производительность девяти реплик составляет:

$$
Capacity = 9 \cdot 200 = 1800 \text{ RPS}
$$

Относительный запас относительно расчётной нагрузки:

$$
Reserve = \frac{1800 - 1736.11}{1736.11} \cdot 100\%
\approx 3.7\%
$$

Для `post-service` операции используют общий пул реплик. Поэтому количество реплик рассчитывается по сумме долей нагрузки относительно принятой производительности каждого типа операций:

$$
N_{post} =
\left\lceil
\frac{868.06}{200} +
\frac{520.84}{100} +
\frac{347.22}{200} +
\frac{52.09}{50} +
\frac{17.36}{50}
\right\rceil
=
13
$$

CPU-бюджет рассчитывается отдельно для каждого типа операций. Например, для `getFeed` при `requests.cpu = 500m` и 200 RPS:

$$
T_{CPU} = \frac{500 \cdot 0.7}{200} = 1.75 \text{ мс}
$$

Для `post-service` при `requests.cpu = 750m`:
- чтение и пакетное получение постов: $750 \cdot 0.7 / 200 = 2.625$ мс;
- запись голоса: $750 \cdot 0.7 / 100 = 5.25$ мс;
- создание комментария и модерация: $750 \cdot 0.7 / 50 = 10.5$ мс.

#### Обоснование допущений

| Сервис | Основание для выбора исходной оценки | Условия применимости и ограничения |
|---|---|---|
| `feed-service` | В ДЗ2 для `getFeed` принята доля попаданий в Redis-кэш 80%. При попадании запрос обслуживается из кэша; при промахе выполняются внутренние вызовы к сервисам подписок, постов и рекламы. Размер страницы до 25 постов, размер ответа 40 KB. Это позволяет рассматривать обработку как кэш-зависимую, а не как выполнение полного набора операций с БД на каждый запрос. | 200 RPS/реплику — допущение. Оно применимо при сохранении доли попаданий в кэш, размера страницы и объёма ответа, принятых в ДЗ2. CPU-бюджет при этом составляет 1.75 мс на запрос. |
| `post-service` | В ДЗ2 для `getPost` принята доля попаданий в кэш 95%; для кратких описаний постов в ленте — 99%. `BatchGetPosts` выполняет пакетное получение до 25 постов. Для операций записи приняты отдельные, более низкие значения производительности, чем для чтения. | 200 RPS для чтения и пакетного получения, 100 RPS для записи голоса и 50 RPS для создания комментария и модерации — допущения. Они предполагают отсутствие длительных блокировок, значительного роста повторных запросов и существенного увеличения объёма данных. |
| `community-service` | Основная часть нагрузки приходится на `ListSubscriptions`, вызываемый при промахе кэша ленты. Остальные внутренние операции дают меньшую добавочную нагрузку. Суммарная частота вызовов рассчитана по операциям из ДЗ2. | 150 RPS/реплику — допущение. Оно применимо при сохранении частоты вызовов и размера обрабатываемых списков подписок, принятых в модели нагрузки. |
| `ad-service` | `GetAds` вызывается при промахе кэша ленты. Для собственного кэша рекламы в ДЗ2 принята доля попаданий 95%, поэтому обращение к БД требуется только при оставшихся 5% промахов. | 250 RPS/реплику — проектное допущение. Оно применимо при сохранении доли попаданий в кэш и размера рекламного ответа из модели ДЗ2. |

#### Запас производительности

| Сервис | Нагрузка при отказе региона, RPS | Расчётная производительность реплик, RPS | Запас относительно нагрузки |
|---|---:|---:|---:|
| `feed-service` | 1736.11 | 1800 | 3.7% |
| `community-service` | 366 | 450 | 23.0% |
| `ad-service` | 347.22 | 500 | 44.0% |

Для `post-service` запас определяется общей моделью производительности операций: сумма долей нагрузки составляет приблизительно 12.69 условной реплики при 13 выделенных репликах. Запас относительно принятой модели составляет около 2.4%.

Для community-service учтена сумма внутренних операций ДЗ2: около 731 RPS на всю систему, 244 RPS на регион в штатном режиме и 366 RPS при потере региона.

Для post-service операции используют общий CPU pool. При отказе одного региона на один оставшийся регион приходятся: getPost 868 RPS, castVote 521 RPS, batch hydration 347 RPS, createComment 52 RPS и moderation 17 RPS.

При условной производительности реплики 200/100/200/50/50 RPS соответственно суммарная потребность составляет:

`868/200 + 521/100 + 347/200 + 52/50 + 17/50 = 12.69`

Округление вверх даёт 13. Поэтому в prod для post-service заданы min 13/max 14. Расчёт выполнен по линейной модели. HPA feed/post/ad использует `ContainerResource` CPU по контейнеру приложения, target 70%.

Конфигурация реплик prod:

| Сервис | minReplicas | maxReplicas |
|---|---:|---:|
| feed-service | 9 | 10 |
| post-service | 13 | 14 |
| community-service | 3 | 3 |
| ad-service | 2 | 3 |

PDB в prod: feed `minAvailable: 6`, post `minAvailable: 9`, community `minAvailable: 2`, ad `minAvailable: 2`. PDB ограничивает добровольные eviction, но не защищает от внезапного отказа AZ.

## 4. REQUESTS — ресурсы кластера prod

В каждом регионе размещается одинаковый набор. Requests учитывают Istio sidecar: +0.1 CPU и +128 MiB на каждый pod приложения.

| Что размещается | Количество × requests | CPU | Память |
|---|---|---:|---:|
| feed-service (HPA max) | 10 × (0.5 CPU + 0.1 sidecar; 512+128 MiB) | 6.0 | 6 400 MiB |
| post-service (HPA max) | 14 × (0.75 + 0.1; 768+128 MiB) | 11.9 | 12 544 MiB |
| community-service | 3 × (0.3 + 0.1; 384+128 MiB) | 1.2 | 1 536 MiB |
| ad-service (HPA max) | 3 × (0.3 + 0.1; 384+128 MiB) | 1.2 | 1 536 MiB |
| Canary post-service (резерв ДЗ4) | 1 × (0.75 + 0.1; 768+128 MiB) | 0.85 | 896 MiB |
| Istio ingress gateway + istiod | суммарный резерв на все поды | 2.0 | 2 048 MiB |
| Prometheus, Operator, exporters | суммарный резерв | 2.0 | 8 192 MiB |
| **Итого на регион при максимуме HPA** | | **25.15 CPU** | **33 152 MiB (~32.38 GiB)** |

### Обоснование HPA для feed-service

Для `feed-service` выбрано `requests.cpu = 500m`, `limits.cpu = 2`, целевое значение HPA — 70%.

При целевой загрузке одна реплика использует до:

$
500m \cdot 0.7 = 350m
$

При принятой производительности 200 RPS это соответствует CPU-бюджету:

$
T_{CPU} = \frac{350}{200} = 1.75 \text{ мс/запрос}
$

В сценарии отказа региона девять реплик получают 1736.11 RPS:

$
RPS_{pod} = \frac{1736.11}{9} = 192.90
$

Расчётная загрузка CPU составляет:

$
70\% \cdot \frac{192.90}{200} \approx 67.5\%
$

Таким образом, девяти реплик достаточно для пикового потока при отказе региона: расчётная загрузка ниже целевого порога HPA.

Десятая реплика требуется при устойчивом росте нагрузки выше:

$
9 \cdot 200 = 1800 \text{ RPS}
$

Это на 63.89 RPS больше расчётного пика 1736.11 RPS. После масштабирования до десяти реплик суммарная принятая производительность составит 2000 RPS.

Цель HPA 70% выбрана как порог масштабирования до достижения полной загрузки `requests.cpu`, оставляя 30% запаса относительно CPU requests. `limits.cpu = 2` задаёт верхнюю границу потребления CPU, но не используется для расчёта порога HPA.

В резерв мониторинга входят Prometheus (1 CPU/4 GiB), Operator (0.5 CPU/1 GiB), node-exporter на трёх узлах (0.3 CPU/384 MiB), kube-state-metrics (0.1 CPU/256 MiB) и запас до 2 CPU/8 GiB. Резерв 2 CPU/8 GiB — бюджетная строка. PersistentVolume Prometheus — 100 GiB.

## 5. NODES — узлы и отказ зоны

Prod: три узла `m6i.4xlarge` на регион, по одному в каждой из трёх AZ. На узел приходится 16 vCPU и 64 GiB RAM. Для планирования считаем доступными подам 14 CPU и 58 GiB на узел после системного резерва.

| Проверка | Нужно | Доступно | Размещение |
|---|---:|---:|---|
| Штатный режим, один регион | 25.15 CPU / 32.38 GiB | 3 × (14 CPU / 58 GiB) = 42 CPU / 174 GiB | по одной AZ на узел; pod spread по зонам |
| После отказа одной AZ | 25.15 CPU / 32.38 GiB | 2 × (14 CPU / 58 GiB) = 28 CPU / 116 GiB | все обязательные реплики размещаются на двух оставшихся узлах |
| После отказа одного региона | два surviving региона принимают до 1.5× штатной региональной нагрузки | два других региона имеют по 3 узла каждый | HPA feed/post/ad масштабирует в пределах max 10/14/3; минимумы N-1 — 9/13/2 |

Число узлов фиксировано, autoscaling узлов в этом варианте не включён. Kubernetes scheduler распределяет поды по зонам с `topologySpreadConstraints`; PDB ограничивает добровольное удаление подов. Межрегиональная отказоустойчивость обеспечивается отдельными EKS-кластерами и RDS read replicas.

### Пример размещения подов после отказа одной AZ

При отказе одной зоны остаются два узла. Для проверки взят одновременный максимум HPA. Один допустимый вариант размещения:

| Оставшийся узел | Размещение | Requests CPU | Память |
|---|---|---:|---:|
| Узел A | feed ×5 (3.0), post ×7 (5.95), community ×1 (0.4), ad ×2 (0.8), canary post ×1 (0.85), gateway ×1 (0.4), istiod ×1 (0.4), Prometheus (1.0), kube-state-metrics (0.1), node-exporter (0.1) | **13.00 CPU** | **≈16.88 GiB** |
| Узел B | feed ×5 (3.0), post ×7 (5.95), community ×2 (0.8), ad ×1 (0.4), gateway ×1 (0.4), istiod ×1 (0.4), Operator (0.5), node-exporter (0.1), запас мониторинга (0.2), запас Istio (0.4) | **12.15 CPU** | **≈15.50 GiB** |

Суммарно на двух узлах: 25.15 CPU и около 32.38 GiB requests, что укладывается в 28 CPU / 116 GiB allocatable. В каждом регионе сохраняется 3 узла в штатном режиме; после отказа AZ поды перераспределяются на 2 узла.

Проверка N-1 региона: два surviving региона должны выдержать до 1.5× штатной региональной нагрузки. Минимумы по сервисам — 9/13/2 feed/post/ad. Фактические Helm max — 10/14/3. Каждый регион имеет 3 узла ×14 CPU =42 CPU allocatable. В штатном режиме три узла делят тот же набор подов примерно поровну.

Dev: один EKS-кластер в `us-east-1`, одна AZ, один узел `t3.xlarge` (4 vCPU, 16 GiB). По одной реплике каждого приложения; requests каждого app container: 100m CPU/128Mi, sidecar: 100m/128Mi. Четыре приложения суммарно 0.8 CPU/1GiB. Istio control plane/gateway: 0.5 CPU/512Mi; мониторинг: 0.5 CPU/1GiB. Итого около 1.8 CPU/2.5GiB.

## 6. STORAGE — хранилища

| Хранилище | Исходные данные и расчёт | Выбранная конфигурация | Сохранность и восстановление |
|---|---|---|---|
| post-db | 5.7 GB/day × 365 = 2.0805 TB raw; +30% indexes/WAL/headroom = 2.70465 TB; при max 80% заполнения требуется 2.70465/0.8 = 3.381 TB | AWS RDS PostgreSQL primary 4 000 GB gp3, Multi-AZ; cross-region read replicas в B и C | Multi-AZ для отказа AZ, cross-region replicas, автоматические backups 30 дней, ежедневная проверка backup |
| community-db | 5 000 community create/day × 2 KB + 20 000 management/day × 2 KB; 365d < 20 GB raw; ×3 индексы/рост и 80% fill < 75 GB | RDS PostgreSQL 100 GB gp3, Multi-AZ; replicas в B/C | ежедневные backups, Multi-AZ и региональные replicas |
| ad-db | 20 000 campaigns/day × 4 KB × 365 = 29.2 GB raw; ×2.5 indexes/metadata/headroom / 0.8 fill = 91.25 GB | RDS PostgreSQL 100 GB gp3, Multi-AZ; replicas в B/C | ежедневные backups, Multi-AZ и региональные replicas |
| Redis | TTL 60s; пиковая региональная скорость заполнения feed cache: 231–347 entries/s × 60s × 41KB ≈ 0.57–0.85 GB; с двукратным запасом — до 1.7 GB, без учёта post/ad keys | ElastiCache Redis `cache.t4g.small` (dev) / `cache.r7g.xlarge` prod, 3 nodes (primary + 2 replicas) в каждом регионе согласно Terraform | при потере данных полностью восстанавливается из PostgreSQL |
| Prometheus | метрики за 15 дней | EBS gp3 PVC 100 GiB на кластер prod | метрики диагностические, постоянное хранилище не является бизнес-данными |

Dev: managed RDS `db.t4g.small`, post-db 50 GB, community/ad DB по 20 GB; Redis `cache.t4g.small`; Prometheus PVC 10 GiB. Dev не предназначен для расчётной нагрузки.

### Ограничение потери данных при отказе региона

Допустимое отставание реплики — не более **1 секунды**. Это составляет $\approx$ 11,6% от бюджета потери данных 8,64 с, рассчитанного для сохранности 99,999% за 30 суток.

Отставание контролируется по метрике AWS CloudWatch `ReplicaLag` с интервалом 1 с. При превышении 1 с срабатывает критическое оповещение и приостанавливается приём новых записей до восстановления репликации.

При отказе primary-региона разрешается переключение записи только на реплику с подтверждённым отставанием не более 1 с. Если это условие не выполнено, автоматическое переключение запрещено.

## 7. Helm-чарты приложений

Для каждого прикладного сервиса создан отдельный чарт в `deploy/`:
- `deploy/feed-service`
- `deploy/post-service`
- `deploy/community-service`
- `deploy/ad-service`

У каждого чарта есть `values-dev.yaml` и `values-prod.yaml`. Образы: `ghcr.io/mtc-reddit/<service>:1.0.0`.

Сервисы получают настройки соединений из Kubernetes Secret `reddit-app-secrets` (сам Secret и значения не хранятся в Git). Ключи: `POST_DB_WRITE_DSN`, `POST_DB_READ_DSN`, `COMMUNITY_DB_WRITE_DSN`, `COMMUNITY_DB_READ_DSN`, `AD_DB_WRITE_DSN`, `AD_DB_READ_DSN`, `REDIS_ADDR`, `REDIS_TLS`.

В регионе A read/write DSN указывают на primary; в B/C write DSN направляются в primary через VPC peering, read DSN — на локальную RDS read replica; Redis всегда локальный. Пароли — отдельные прикладные DB users, хранящиеся в AWS Secrets Manager; root Terraform создаёт RDS master secret автоматически.

В чартах включён `ServiceMonitor` для `/metrics` с интервалом 30 секунд; Prometheus Operator установлен через `kube-prometheus-stack`. В текущих monitoring values `grafana.enabled=false` и `alertmanager.enabled=false`: Prometheus собирает метрики, но Grafana/Alertmanager в этом комплекте не развёрнуты.

В чартах:
- `startupProbe`, `readinessProbe`, `livenessProbe` на `/healthz` и `/ready` не допускают отправку трафика до готовности приложения;
- `holdApplicationUntilProxyStarts: true` задерживает запуск приложения до готовности Istio proxy;
- `terminationGracePeriodSeconds: 45`; `preStop` — `sleep 5`; Envoy настроен на `terminationDrainDuration: 30s`;
- requests/limits соответствуют расчёту REPLICAS;
- prod включает PDB и topology spread по AZ;
- HPA включён для feed-service, post-service и ad-service с `ContainerResource` по контейнеру приложения; community фиксирован.

PDB в prod: feed 6, post 9, community 2, ad 2. В dev HPA/PDB выключены.

## 8. Terraform и состояние

`infra/terraform/` — общий Terraform-код для dev и prod. Отличия задаются `envs/dev.tfvars` и `envs/prod.tfvars`. В prod создаются три VPC/EKS-кластера, managed PostgreSQL primary и cross-region replicas, Redis cache в каждом регионе. В dev создаётся один кластер и минимальные managed-хранилища.

`infra/platform/` — Helm-релизы Istio base, istiod, gateway и `kube-prometheus-stack`; здесь же создаётся StorageClass `gp3` для PVC Prometheus. В EKS-кластере Terraform устанавливает managed add-on `aws-ebs-csi-driver`, его права добавлены в node IAM role.

`infra/platform/` управляет тремя prod-кластерами через три aliased Helm provider (`helm.use1`, `helm.usw2`, `helm.euw1`) и три aliased Kubernetes provider. Значения `cluster_name`, `vpc_id`, `lb_controller_role_arn` для каждого кластера получаются через `terraform_remote_state` из `infra` state. Это даёт один `infra` state и один `platform` state на prod; для dev — один `infra` и один `platform` state.

Предусмотрены backend-файлы для облачной инфраструктуры и платформы. Используется S3 backend с `use_lockfile = true` (Terraform >=1.10); bucket создан заранее, включены versioning и шифрование.

В prod: один `infra` state и один `platform` state (три кластера управляются через три aliased Helm/Kubernetes provider). В dev: один `infra` и один `platform` state (один кластер). Backend-файлы: `envs/prod.backend.hcl`, `envs/dev.backend.hcl` — по одному на окружение.

## 9. Проверка

Версии: Terraform >=1.10, AWS provider 6.75.0, Helm provider 2.17, Kubernetes provider 2.35, Helm CLI 3.16+, kubeconform 0.6.x, Kubernetes/EKS 1.36, Istio 1.32.1, kube-prometheus-stack 96.2.1, Kubernetes schema 1.36.0. Проверки не выполняют `apply` и не создают платные ресурсы.

Из корня проекта:

```bash
bash scripts/check.sh