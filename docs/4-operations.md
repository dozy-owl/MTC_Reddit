# Reddit — ДЗ 4. Управление трафиком, доставка и наблюдаемость

## 1. Управление трафиком через Istio

Ресурсы находятся в `deploy/mesh/` (namespace `reddit`) и `deploy/ingress/` (namespace `istio-ingress`). Они включены в dev и prod.

- **Gateway** `reddit-gateway` (`deploy/ingress/templates/gateway.yaml`) выбирает ingress gateway ДЗ 3 по метке `istio: ingress`. Хосты ограничены `reddit/<host>`, поэтому VirtualService может быть привязан только из namespace `reddit`. В prod HTTP перенаправляется на HTTPS; TLS Secret `reddit-api-tls` создаётся вне Git. В dev используется только HTTP.
- **VirtualService** `public-api` направляет внешние запросы к сервисам (связи 2, 3a–3e, 4a–4c, 5a–5b). VirtualService `community-service`, `post-service`, `ad-service` задают таймауты и повторы межсервисных вызовов (связи 8, 9a, 10, 13). Значения хранятся в `deploy/mesh/values.yaml`. Маршруты `/internal/*` через шлюз не опубликованы.
- **PeerAuthentication** (`deploy/mesh/templates/peerauthentication.yaml`): для namespace `reddit` включён `STRICT` mTLS. Для порта метрик 9090 задано исключение `PERMISSIVE`, поскольку Prometheus находится вне mesh. Метрики вынесены с API-порта 8080 на отдельный порт 9090.
- **Повторы не дублируются:** в клиентах feed-service и post-service повторы выключены (`HTTP_CLIENT_MAX_RETRIES=0`, `GRPC_CLIENT_RETRY_ENABLED=false`). Межсервисные повторы выполняет Envoy. Повторы запросов к PostgreSQL и Redis остаются в драйверах приложений.

### MAPPING — контракт и бюджет → настройки Istio

Бюджеты взяты из BUDGET ([ДЗ 2, §7.1](2-architecture.md)), идемпотентность и условия повторов — из CONTRACTS. Для `n` попыток общий таймаут рассчитывается как `timeout = n × t + (n − 1) × p`, где `t` — таймаут одной попытки, `p` — пауза. Число повторов `attempts = n − 1`.

Повторы Envoy включены только там, где в бюджет помещаются две попытки. Для остальных связей задано `attempts: 0`. Внешние связи 2, 3a–3e, 4a–4c и 5a–5b не повторяются на уровне родительского маршрута: их бюджет уже включает вложенные вызовы к БД и другим сервисам.

| Связь | Операция и идемпотентность | Бюджет и расчёт | Ресурс и маршрут | timeout | retries |
|---|---|---|---|---|---|
| 2 | GetFeed, да (чтение) | 380 мс; t = 380 мс; n = 1 | `public-api`, `US-01a-getFeed` | 380ms | attempts: 0 |
| 3a | GetPost, да (чтение) | 350 мс; t = 350 мс; n = 1 | `public-api`, `US-01b-getPost` | 350ms | attempts: 0 |
| 3b | CastVote, да (UPSERT по (user_id, post_id)) | 300 мс; t = 300 мс; n = 1 | `public-api`, `US-01c-castVote` | 300ms | attempts: 0 |
| 3c | CreateComment, да (Idempotency-Key) | 620 мс; t = 620 мс; n = 1 | `public-api`, `US-02-createComment` | 620ms | attempts: 0 |
| 3d | RemovePost, да (soft-delete) | 655 мс; t = 655 мс; n = 1 | `public-api`, `US-04-removePost` | 655ms | attempts: 0 |
| 3e | RemoveComment, да (soft-delete) | 655 мс; t = 655 мс; n = 1 | `public-api`, `US-04-removeComment` | 655ms | attempts: 0 |
| 4a | CreateCommunity, да (slug + ключ) | 550 мс; t = 550 мс; n = 1 | `public-api`, `US-03a-createCommunity` | 550ms | attempts: 0 |
| 4b | UpdateCommunity, да (конечное состояние) | 550 мс; t = 550 мс; n = 1 | `public-api`, `US-03b-updateCommunity` | 550ms | attempts: 0 |
| 4c | AddModerator, да (уникальная пара) | 550 мс; t = 550 мс; n = 1 | `public-api`, `US-03b-addModerator` | 550ms | attempts: 0 |
| 5a | CreateCampaign, да (Idempotency-Key + request_hash) | 650 мс; t = 650 мс; n = 1 | `public-api`, `US-05-createCampaign` | 650ms | attempts: 0 |
| 5b | PromoteCampaign, да (is_promoted = true) | 650 мс; t = 650 мс; n = 1 | `public-api`, `US-05-promoteCampaign` | 650ms | attempts: 0 |
| 8 | ListSubscriptions, да (чтение) | 190 мс; t = 90 мс; n = 2; p = 10 мс | `community-service`, `L8-ListSubscriptions` | 190ms | attempts: 1; perTryTimeout: 90ms; retryOn: `gateway-error,connect-failure,refused-stream`; backoff: 10ms |
| 9a | BatchGetPosts (gRPC), да (чтение) | 200 мс; t = 200 мс; n = 1 | `post-service`, `L9a-BatchGetPosts` | 200ms | attempts: 0 |
| 10 | GetAds, да (чтение) | 270 мс; t = 130 мс; n = 2; p = 10 мс | `ad-service`, `L10-GetAds` | 270ms | attempts: 1; perTryTimeout: 130ms; retryOn: `gateway-error,connect-failure,refused-stream`; backoff: 10ms |
| 13 | CheckModerator, да (чтение) | 270 мс; t = 130 мс; n = 2; p = 10 мс | `community-service`, `L13-CheckModerator` | 270ms | attempts: 1; perTryTimeout: 130ms; retryOn: `gateway-error,connect-failure,refused-stream`; backoff: 10ms |

`gateway-error` включает ответы 502/503/504 и истечение таймаута попытки. Для связей 8, 10 и 13 повторы ограничены указанными условиями; остальные коды из CONTRACTS не включены.

Проверка бюджетов:

- Связь 2: параллельные ветви 8, 9a и 10 учитываются по максимальному времени: `20 + 5 + max(190, 200, 270) = 295 мс ≤ 380 мс`.
- US-01: `40 + 380 + 40 = 460 мс ≤ 500 мс`.
- US-04: `150 + 270 + 235 + 100 = 755 мс ≤ 800 мс`.

**Связи вне mesh**

| Связи | Где заданы таймауты и повторы |
|---|---|
| 1 (клиент → шлюз) | Таймаут клиента и повторы 408/429/502/503/504 задаются в клиентском приложении; серверная сторона — маршруты `public-api` |
| 6 (JWKS у Identity Provider) | Внешняя система; RequestAuthentication в ДЗ 4 не входит |
| 7a/7b, 11a–11d, 15a/15b | Redis (RESP): таймауты и повторы клиента Redis в приложении, значения из BUDGET |
| 12a–12h, 14a–14f, 16a–16c | PostgreSQL: таймауты запросов и повторы драйвера в приложении, значения из BUDGET |
| 17–19 | Потоковая репликация PostgreSQL (RDS), переподключение выполняет сама БД |
| 20a–20i | Scrape Prometheus: `interval` и `scrapeTimeout` в ресурсах сбора |

### POOL — DestinationRule `post-service`

Выбран `post-service`: он принимает HTTP-запросы от шлюза (3a–3e) и gRPC-запросы от feed-service (9a). Запросы различаются по стоимости: голосование дешевле пакетного получения 25 постов.

Манифест: `deploy/mesh/templates/destinationrule.yaml`.

| Поле | Значение | Влияние |
|---|---|---|
| `trafficPolicy.loadBalancer.simple` | `LEAST_REQUEST` | Новый запрос направляется на реплику с меньшим числом активных запросов (выбор из двух случайных). Реплика, занятая дорогим запросом 9a, получает меньше новых запросов. |
| `trafficPolicy.connectionPool.tcp.maxConnections` / `http.http1MaxPendingRequests` / `http.http2MaxRequests` | 200 / 100 / 200 | Ограничивает число соединений и ожидающих запросов к post-service на один прокси-клиент. Оценка: около 972 RPS по post-service / 3 пода шлюза = 324 RPS на под. При задержке до 350 мс одновременно выполняется около 114 запросов (`324 × 0.35`). Лимит 200 даёт запас. При превышении лимита прокси возвращает 503 вместо накопления очереди. |
| `trafficPolicy.outlierDetection.consecutive5xxErrors` | 5; `interval: 10s`; `baseEjectionTime: 30s`; `maxEjectionPercent: 30` | Реплика с пятью последовательными 5xx исключается из балансировки на 30 секунд. Не более 30% реплик исключается одновременно. Для post-service с 13–14 репликами это не более 4 реплик. |
| `tls.mode` | `ISTIO_MUTUAL` | Явно включает mTLS между сервисами. |

## 2. Доставка через Argo CD

Манифесты:
- `deploy/argocd/projects.yaml`;
- `deploy/argocd/applicationset-dev.yaml`;
- `deploy/argocd/applicationset-prod.yaml`.

ApplicationSet `reddit-dev` создаёт семь приложений (четыре сервиса, `mesh`, `ingress`, `monitoring`) для dev-кластера. `reddit-prod` создаёт по семь приложений для каждого из трёх prod-кластеров. Используются те же Helm-чарты и файлы `values-<окружение>.yaml`. Адреса кластеров условные.

**Различия окружений**

| Настройка | dev | prod | Причина |
|---|---|---|---|
| Ревизия | ветка `main` | тег `v4.0.0` | dev получает последние изменения; prod обновляется после ревью и изменения тега |
| Синхронизация | автоматическая | автоматическая | В prod изменения поступают только после смены закреплённого тега |
| Удаление (`prune`) | включено | выключено | В prod удаление ресурсов из Git не должно автоматически останавливать трафик |
| Исправление отклонений (`selfHeal`) | включено | включено | Ручные изменения в обоих окружениях возвращаются к состоянию Git |

**Права.** Для окружений созданы отдельные AppProject: `reddit-dev` и `reddit-prod`. Разрешён только репозиторий проекта, кластеры соответствующего окружения и namespace `reddit`, `istio-ingress`, `monitoring`.

Разрешённые namespaced-ресурсы: Deployment, Service, HPA, PDB, VirtualService, DestinationRule, Gateway, PeerAuthentication, Telemetry, ServiceMonitor, PodMonitor, PrometheusRule. Из cluster-scoped ресурсов разрешён только Namespace. Secret не разрешён: `reddit-app-secrets` создаётся вне Git.

Роль `deployer` может просматривать и синхронизировать приложения проекта.

**HPA.** При включённом autoscaling чарты не задают `spec.replicas`. ApplicationSet дополнительно игнорирует изменения `/spec/replicas` через `ignoreDifferences` и `RespectIgnoreDifferences=true`, чтобы Argo CD не перезаписывал количество реплик, установленное HPA.

**Мониторинг.** Чарт `monitoring/` доставляется приложением `monitoring` в namespace `monitoring`. Манифесты из `monitoring/scrape/` включаются в чарт. Файлы правил `monitoring/rules/*.rules.yaml` содержат правила Prometheus; шаблон `monitoring/templates/prometheusrule.yaml` оборачивает их в ресурсы `PrometheusRule`. Исходные файлы правил отдельно в кластер не применяются. CRD Prometheus Operator и Istio устанавливаются Terraform (ДЗ 3).

## 3. Сбор метрик

Prometheus выбирает ресурсы сбора по меткам. В `kind: Prometheus` (kube-prometheus-stack 96.2.1) `serviceMonitorSelector`, `podMonitorSelector` и `ruleSelector` равны `matchLabels: release=monitoring`. Селекторы namespace пусты, поэтому выбираются ресурсы из всех namespace.

У каждого ServiceMonitor, PodMonitor и PrometheusRule задана метка `release: monitoring`. Prometheus Operator формирует конфигурацию сбора, а Prometheus обнаруживает цели через Kubernetes API: Endpoints для ServiceMonitor и поды для PodMonitor.

**Строгий mTLS и дублирование метрик**

Prometheus находится вне mesh и не имеет sidecar. Поэтому:
- метрики приложений собираются с порта 9090, для которого PeerAuthentication разрешает plaintext;
- метрики Istio proxy собираются с порта 15090 контейнера `istio-proxy` (`http-envoy-prom`, путь `/stats/prometheus`).

Дублирование исключено:
- объединение метрик Istio отключено аннотацией `prometheus.istio.io/merge-metrics: "false"`;
- ServiceMonitor приложений удалены из чартов сервисов; используется один набор в `monitoring/scrape/`;
- ServiceMonitor на порту 9090 и PodMonitor на порту 15090 собирают разные источники метрик.

**Интервал сбора — 30 секунд**

Самое короткое окно rate в правилах — 5 минут. За это время при интервале 30 секунд получается 10 измерений. Для расчёта требуется не менее четырёх, поэтому интервал не должен превышать 75 секунд. Интервал 30 секунд оставляет запас на два пропущенных scrape. Значение `scrapeInterval: 30s` задано также в `infra/platform/monitoring-values-*.yaml`.

### SCRAPE

| Источник | Вид и имя ресурса | Селектор | Порт | Путь | Интервал |
|---|---|---|---:|---|---|
| Метрики feed-service, post-service, community-service, ad-service | ServiceMonitor `reddit-app-metrics` (`monitoring/scrape/servicemonitor-app-metrics.yaml`) | Service с меткой `app.kubernetes.io/part-of=reddit` в `reddit` | `http-metrics` (9090) | `/metrics` | 30s |
| Прокси Istio в подах четырёх сервисов | PodMonitor `reddit-istio-proxy` (`monitoring/scrape/podmonitor-istio-proxy-apps.yaml`) | Поды с меткой `app.kubernetes.io/part-of=reddit` в `reddit` | `http-envoy-prom` (15090) | `/stats/prometheus` | 30s |
| Входной шлюз Istio | PodMonitor `istio-ingress-gateway` (`monitoring/scrape/podmonitor-istio-ingress-gateway.yaml`) | Поды с меткой `istio=ingress` в `istio-ingress` | `http-envoy-prom` (15090) | `/stats/prometheus` | 30s |


## 4. SLI: доступность и задержка сценария US-01

Для главного сценария US-01 (лента, пост, голос) используются два SLO из таблицы SLO ([ДЗ 2, §8](2-architecture.md)):
- доступность NFR-01: не менее 99.9% запросов без 5xx за 30 суток;
- задержка: p99 не более 500 мс, то есть не менее 99% запросов быстрее 500 мс за 30 суток.

**Метрики**

В METRICS ДЗ 2 для шлюза используются `istio_requests_total` и `istio_request_duration_milliseconds_bucket`. Серии шлюза фильтруются по `reporter="source"` и `source_workload="istio-ingress"`.

**Выделение трафика сценария**

Telemetry `gateway-scenario-label` (`deploy/ingress/templates/telemetry.yaml`) добавляет к `REQUEST_COUNT` и `REQUEST_DURATION` метку `scenario` со значением имени маршрута VirtualService (`xds.route_name`): `US-01a-getFeed`, `US-01b-getPost`, `US-01c-castVote`.

SLI рассчитывается по `scenario=~"US-01.*"`. Поддержка `xds.route_name` предполагается для версии прокси 1.32.1 и требует проверки в кластере. Если метка недоступна, SLI рассчитывается по всему трафику шлюза: условие `scenario=~"US-01.*"` удаляется из `monitoring/rules/slo-us01.rules.yaml`.

**Бакет**

Порог 500 мс совпадает с существующей границей `le="500"` стандартных бакетов `istio_request_duration_milliseconds`. Границы бакетов не менялись.

**Хранение метрик**

Окно SLO — 30 суток. В prod задано `retention: 35d`, `retentionSize: 80GiB`, том 100 GiB (`infra/platform/monitoring-values-prod.yaml`).

Оценка объёма без фактических замеров:
- 200 000 рядов на кластер;
- 30 секунд между измерениями;
- 2 байта на сэмпл;
- 35 суток хранения.

Получается:

`200 000 / 30 = 6 667 samples/s`

`6 667 × 2 × 86 400 × 35 ≈ 40 GB`

С учётом 15% на WAL и уплотнение блоков — около 46 GB (примерно 43 GiB). Это меньше ограничения `retentionSize: 80GiB` и тома 100 GiB.

Оценка числа рядов включает метрики приложений, sidecar, шлюза, kubelet, cAdvisor, kube-state-metrics, node-exporter и самого мониторинга. Это инженерная оценка, которую необходимо уточнить по фактическим данным Prometheus.

Если число рядов увеличится вдвое, ограничение `retentionSize` сохранит размер TSDB, но срок хранения сократится. Контроль выполняется по `prometheus_tsdb_storage_blocks_bytes`.

Оценка памяти: 200 тыс. рядов по 3–4 KiB — около 0.8 GiB при request 4 GiB. В dev задано хранение 3 суток и том 10 GiB; это окружение не покрывает полное 30-дневное окно SLO.

| НФТ / SLO | Целевое значение и окно | Бюджет ошибок | Recording rule | Бакет | Алерт | Окна и порог | Severity |
|---|---|---|---|---|---|---|---|
| NFR-01, доступность US-01 | ≥ 99.9% запросов без 5xx за 30 суток | 0.1%; при N = (100 + 50 + 30) млн × 30 = 5.4 млрд запросов бюджет — 5.4 млн ошибок | `slo:us01_availability_bad_ratio:30d` (`slo-us01.rules.yaml`) | — | `US01AvailabilityFastBurn` | 1 ч и 5 мин; >14.4×, доля 5xx >1.44% в обоих окнах | page |
| p99 US-01 | ≤ 500 мс; ≥99% запросов быстрее 500 мс за 30 суток | 1%; 54 млн медленных запросов из 5.4 млрд | `slo:us01_latency_p99_500ms_slow_ratio:30d` (`slo-us01.rules.yaml`) | `le="500"` | `US01LatencyP99FastBurn` | 1 ч и 5 мин; >14.4×, доля медленных запросов >14.4% в обоих окнах | page |

Доля плохих событий за полное окно доступности рассчитывается как:

`sum(increase(istio_requests_total{..., response_code=~"5..|0"}[30d])) / sum(increase(istio_requests_total{...}[30d]))`

Для задержки:

`1 - sum(increase(istio_request_duration_milliseconds_bucket{..., le="500"}[30d])) / sum(increase(istio_request_duration_milliseconds_count{...}[30d]))`

Ряды за 30 суток вычисляются раз в 5 минут. Короткие окна 5 минут и 1 час — раз в 30 секунд.

## 5. Оповещения о расходовании бюджета

Для каждого SLO задан один алерт в `monitoring/rules/slo-us01-alerts.rules.yaml`.

Скорость расходования бюджета равна доле плохих событий, делённой на допустимую долю. Порог — 14.4: при такой скорости бюджет на 30 суток закончится примерно за 2.08 суток.

Для алертов используются длинное окно 1 час и короткое окно 5 минут. Условие срабатывания — превышение порога в обоих окнах одновременно в течение `for: 2m`.

Пороги:
- доступность: `14.4 × 0.001 = 0.0144`;
- задержка: `14.4 × 0.01 = 0.144`.

Метки: `severity: page`, `scenario: US-01`, `sli: availability | latency_p99`. В аннотациях `summary` и `description` указаны сценарий и показатель.

Recording rules `...:rate5m` и `...:rate1h` определены в `monitoring/rules/slo-us01.rules.yaml`.

**Загрузка правил**

Argo CD применяет `PrometheusRule` (`slo-us01`, `slo-us01-alerts`) с меткой `release: monitoring` в namespace `monitoring`. Prometheus Operator выбирает их по `ruleSelector`, формирует ConfigMap правил и передаёт их Prometheus.

Алерты направляются в Alertmanager через `alerting.alertmanagers`: `alertmanager-operated.monitoring:9093`. Адрес задаётся в `alertingEndpoints` values мониторинга.

## 6. Локальная проверка

Из корня репозитория:

```bash
bash scripts/check-ops.sh
bash scripts/check.sh
```

`check-ops.sh` выполняет:

1. `helm lint` и `helm template` для четырёх сервисов, `mesh`, `ingress` и `monitoring` в dev и prod.
2. `kubeconform -strict -summary` для сгенерированных манифестов с Kubernetes schema 1.36.0 и схемами CRD.
3. `kubeconform` для манифестов `deploy/argocd/*.yaml`.
4. `promtool check rules` для файлов `monitoring/rules/*.rules.yaml`.
5. Извлечение `spec` ресурсов PrometheusRule из отрендеренных чартов мониторинга и проверку правил через `promtool`.

`check.sh` дополнительно выполняет проверки ДЗ 3: `terraform init -backend=false`, `terraform validate`, а также рендеринг Istio и `kube-prometheus-stack 96.2.1`.

Версии инструментов:
- Helm CLI 3.16+ (локальный прогон — 4.3.3);
- kubeconform 0.6.7;
- promtool 3.5.0;
- Kubernetes schemas 1.36.0;
- Istio 1.32.1;
- kube-prometheus-stack 96.2.1;
- Terraform >= 1.10.

Источник схем CRD: `https://raw.githubusercontent.com/datreeio/CRDs-catalog/main` (Istio, Argo CD, Prometheus Operator).

Проверки статические. Они не подтверждают поддержку `xds.route_name` в Telemetry, работу Argo CD и Prometheus в кластере, фактическое число рядов и объём TSDB. `terraform validate` в текущем окружении не запускался из-за недоступности реестра провайдеров. Файлы `.tf` в `infra/platform` не менялись. Для CRD из вывода `kube-prometheus-stack` используется `-ignore-missing-schemas`, поскольку для самих объектов CustomResourceDefinition отсутствуют схемы в каталоге.

## Изменения в чартах и платформе

- Чарты сервисов: отдельный порт метрик 9090, gRPC-порт 9000 у post-service, метка `app.kubernetes.io/part-of=reddit`, аннотация `prometheus.istio.io/merge-metrics: "false"`.
- При включённом HPA `spec.replicas` не задаётся.
- Повторы в клиентах отключены; `servicemonitor.yaml` удалён из чартов сервисов.
- Добавлены `deploy/mesh/`, `deploy/ingress/`, `deploy/argocd/` и чарт `monitoring/`.
- `infra/platform/monitoring-values-*.yaml`: `scrapeInterval: 30s`, `externalLabels.environment`, `alertingEndpoints`.
- В prod заданы `retention: 35d` и `retentionSize: 80GiB`.