# Reddit — ДЗ 3

## 1. Исходные данные и выбор платформы

Используется архитектура ДЗ 2: Envoy/Istio Gateway, `feed-service`, `post-service`, `community-service`, `ad-service`, Redis и три PostgreSQL БД.

Prod размещается в трёх AWS регионах (`us-east-1` — primary write; `us-west-2`, `eu-west-1` — региональные копии и чтение). Обоснование: NFR-05 требует ≥3 регионов; NFR-06 ограничивает межрегиональный p95 ≤300 мс; три AZ одного региона не считаются тремя регионами. Выбор AWS — три реально существующих географических региона и managed EKS/RDS/ElastiCache.

В каждом регионе — отдельный EKS-кластер, три зоны доступности, одинаковые Helm-чарты. PostgreSQL primary в `us-east-1`, cross-region read replicas в двух других регионах. Запись голосований, комментариев, сообществ и кампаний направляется в primary; read-your-writes — чтение после записи также идёт в primary. В регионах B/C write timeout ≥500 мс (2 попытки для non-idempotent writes без Idempotency-Key не выполняются); при удалённой записи пользовательские latency SLO могут быть нарушены — для строгого соблюдения требуется региональная write ownership/sharding, что выходит за текущую модель. Региональные read replicas обслуживают чтения с допустимым отставанием. Redis — локальный восстанавливаемый кэш в каждом регионе.

## 2. C4 Deployment

Исходник: [deployment.puml](diagrams/deployment.puml).

В каждом регионе развёрнуты:
- EKS с тремя зонами;
- Istio ingress gateway и sidecar proxy;
- четыре прикладных сервиса;
- Prometheus и Prometheus Operator;
- региональный Redis cache.

В primary регионе находятся три managed PostgreSQL primary. В двух других регионах размещены read replicas каждой БД. Используется in-tree controller (аннотация service.beta.kubernetes.io/aws-load-balancer-type: nlb); deprecated, при переходе на внешний AWS Load Balancer Controller потребуется lb_controller.tf и IRSA. Внешний DNS управляется вне этого репозитория; latency/health routing не является частью выбранной схемы.

## 3. REPLICAS — расчёт числа реплик

### Расчёт нагрузки по операциям ДЗ2

Региональный штатный поток = общий peak / 3. При потере одного региона два оставшихся принимают общий поток / 2. Для sizing принят capacity на pod при CPU target 70%; значения должны быть подтверждены нагрузочным тестом.

| Сервис / операция | Peak global RPS по LOAD ДЗ2 | Регион штатно (/3) | Регион при потере региона (/2) | Capacity pod | Минимум для отказа региона |
|---|---:|---:|---:|---:|---:|
| feed-service: getFeed | 3 472 | 1 157 | 1 736 | 200 RPS | ceil(1 736/200)=9 |
| post-service: getPost | 1 736 | 579 | 868 | 200 RPS | 5 |
| post-service: castVote | 1 042 | 347 | 521 | 100 RPS | 6 |
| post-service: createComment | 104 | 35 | 52 | 50 RPS | 2 |
| post-service: batch hydration (25 post IDs, связь 9a) | 3 472 feed RPS × 20% miss | 231 | 347 | 200 batch RPS | 2 |
| post-service: moderation | 35 | 12 | 18 | 50 RPS | 1 |
| community-service: subscriptions + moderation + community writes | 731 global estimated service calls | 244 | 366 | 150 RPS | 3 |
| ad-service: GetAds | 3 472 | 1 157 | 1 736 | 250 RPS | 7 |

Для post-service операции используют общий CPU pool. При отказе одного региона на один оставшийся регион приходятся: getPost 868 RPS, castVote 521 RPS, batch hydration 347 RPS (20% от 1 736 feed RPS), createComment 52 RPS и moderation 18 RPS. При условной производительности реплики 200/100/200/50/50 RPS соответственно суммарная потребность составляет 868/200 + 521/100 + 347/200 + 52/50 + 18/50 = 12.69 эквивалента реплики; округление вверх даёт 13. Поэтому в prod для post-service заданы min 13/max 14. Расчёт выполнен по линейной модели. HPA feed/post/ad использует `ContainerResource` CPU по контейнеру приложения, target 70%.

PDB в prod: feed `minAvailable: 6`, post `minAvailable: 9`, community `minAvailable: 2`, ad `minAvailable: 5`. Это позволяет обслуживать один узел/плановое drain с ограничением добровольных eviction; PDB не защищает от внезапного отказа AZ.

## 4. REQUESTS — ресурсы кластера prod

В каждом регионе размещается одинаковый набор. Requests учитывают Istio sidecar: +0.1 CPU и +128 MiB на каждый pod приложения.

| Что размещается | Количество × requests | CPU | Память |
|---|---|---:|---:|
| feed-service (HPA max) | 10 × (0.5 CPU + 0.1 sidecar; 512+128 MiB) | 6.0 | 6 400 MiB |
| post-service (HPA max) | 14 × (0.75 + 0.1; 768+128 MiB) | 11.9 | 12 544 MiB |
| community-service | 3 × (0.3 + 0.1; 384+128 MiB) | 1.2 | 1 536 MiB |
| ad-service (HPA max) | 8 × (0.3 + 0.1; 384+128 MiB) | 3.2 | 4 096 MiB |
| Canary post-service (резерв ДЗ4) | 1 × (0.75 + 0.1; 768+128 MiB) | 0.85 | 896 MiB |
| Istio ingress gateway + istiod | суммарный резерв на все поды | 2.0 | 2 048 MiB |
| Prometheus, Operator, exporters | суммарный резерв | 2.0 | 8 192 MiB |
| **Итого на регион при максимуме HPA** | | **27.15 CPU** | **35 712 MiB (~34.88 GiB)** |

В резерв мониторинга входят Prometheus (1 CPU/4 GiB), Operator (0.5 CPU/1 GiB), node-exporter на трёх узлах (0.3 CPU/384 MiB), kube-state-metrics (0.1 CPU/256 MiB) и запас до 2 CPU/8 GiB. Резерв 2 CPU/8 GiB — бюджетная строка. PersistentVolume Prometheus — 100 GiB.

## 5. NODES — узлы и отказ зоны

Prod: три узла `m6i.4xlarge` на регион, по одному в каждой из трёх AZ. На узел приходится 16 vCPU и 64 GiB RAM. Для планирования считаем доступными подам 14 CPU и 58 GiB на узел после системного резерва.

| Проверка | Нужно | Доступно | Размещение |
|---|---:|---:|---|
| Штатный режим, один регион | 27.15 CPU / 34.88 GiB | 3 × (14 CPU / 58 GiB) = 42 CPU / 174 GiB | по одной AZ на узел; pod spread по зонам |
| После отказа одной AZ | 27.15 CPU / 34.88 GiB | 2 × (14 CPU / 58 GiB) = 28 CPU / 116 GiB | все обязательные реплики размещаются на двух оставшихся узлах |
| После отказа одного региона | два surviving региона принимают до 1.5× штатной региональной нагрузки | два других региона имеют по 3 узла каждый | HPA feed/post/ad масштабирует в пределах max 10/14/8; если расчёт N-1 требует больше, текущие Helm limits недостаточны и должны быть повышены после нагрузочного теста; PostgreSQL reads идут на региональные replicas |

Число узлов фиксировано, autoscaling узлов в этом варианте не включён. Kubernetes scheduler распределяет поды по зонам с `topologySpreadConstraints`; PDB не позволяет добровольно удалить больше подов, чем допускает `minAvailable`. Физическая отказоустойчивость между регионами обеспечивается отдельными EKS-кластерами и RDS read replicas.

### Пример размещения подов после отказа одной AZ

При отказе одной зоны остаются два узла. Для проверки взят одновременный максимум HPA. Один допустимый вариант размещения:

| Оставшийся узел | Размещение | Requests CPU | Память |
|---|---|---:|---:|
| Узел A | feed ×5 (3.0), post ×7 (5.95), community ×1 (0.4), ad ×4 (1.6), canary post ×1 (0.85), gateway ×1 (0.4), istiod ×1 (0.4), Prometheus (1.0), kube-state-metrics (0.1), node-exporter (0.1) | **13.80 CPU** | **≈17.88 GiB** |
| Узел B | feed ×5 (3.0), post ×7 (5.95), community ×2 (0.8), ad ×4 (1.6), gateway ×1 (0.4), istiod ×1 (0.4), Operator (0.5), node-exporter (0.1), запас мониторинга (0.2), запас Istio (0.4) | **13.35 CPU** | **≈17.00 GiB** |

Суммарно на двух узлах: 27.15 CPU и около 34.88 GiB requests, что укладывается в 28 CPU / 116 GiB allocatable. В каждом регионе сохраняется 3 узла в штатном режиме; после отказа AZ поды перераспределяются на 2 узла. Проверка N-1 региона: два surviving региона должны выдержать до 1.5× штатной нагрузки; минимумы по сервисам — 9/13/7 feed/post/ad, но это ещё не подтверждает смешанную нагрузку post-service. Фактические Helm max — 10/14/8; каждый регион имеет 3 узла ×14 CPU =42 CPU allocatable. В штатном режиме три узла делят тот же набор подов примерно поровну.

Dev: один EKS-кластер в `us-east-1`, одна AZ, один узел `t3.xlarge` (4 vCPU, 16 GiB). По одной реплике каждого приложения; requests каждого app container: 100m CPU/128Mi, sidecar: 100m/128Mi. Четыре приложения суммарно 0.8 CPU/1GiB. Istio control plane/gateway: 0.5 CPU/512Mi; мониторинг: 0.5 CPU/1GiB. Итого около 1.8 CPU/2.5GiB.

## 6. STORAGE — хранилища

| Хранилище | Исходные данные и расчёт | Выбранная конфигурация | Сохранность и восстановление |
|---|---|---|---|
| post-db | 5.7 GB/day × 365 = 2.0805 TB raw; +30% indexes/WAL/headroom = 2.70465 TB; при max 80% заполнения требуется 2.70465/0.8 = 3.381 TB | AWS RDS PostgreSQL primary 4 000 GB gp3, Multi-AZ; cross-region read replicas в B и C | Multi-AZ для отказа AZ, cross-region replicas, автоматические backups 30 дней, ежедневная проверка backup |
| community-db | 5 000 community create/day × 2 KB + 20 000 management/day × 2 KB; 365d < 20 GB raw; ×3 индексы/рост и 80% fill < 75 GB | RDS PostgreSQL 100 GB gp3 (conservative round-up), Multi-AZ; replicas в B/C | ежедневные backups, Multi-AZ и региональные replicas |
| ad-db | 20 000 campaigns/day × 4 KB × 365 = 29.2 GB raw; ×2.5 indexes/metadata/headroom / 0.8 fill = 91.25 GB | RDS PostgreSQL 100 GB gp3, Multi-AZ; replicas в B/C | ежедневные backups, Multi-AZ и региональные replicas |
| Redis | TTL 60s; региональная скорость 77–231 feed entries/s × 60s × 41KB ≈ 0.19–0.57 GB, plus post/ad keys and 2× safety ≈ 2 GB | ElastiCache Redis `cache.t4g.small` (dev) / `cache.r7g.xlarge` prod, 3 nodes (primary + 2 replicas) в каждом регионе согласно Terraform; | при потере данных полностью восстанавливается из PostgreSQL |
| Prometheus | метрики за 15 дней | EBS gp3 PVC 100 GiB на кластер prod | метрики диагностические, постоянное хранилище не является бизнес-данными |

Dev: managed RDS `db.t4g.small`, post-db 50 GB, community/ad DB по 20 GB; Redis `cache.t4g.small`; Prometheus PVC 10 GiB. Dev не предназначен для расчётной нагрузки.

## 7. Helm-чарты приложений

Для каждого прикладного сервиса создан отдельный чарт в `deploy/`:
- `deploy/feed-service`
- `deploy/post-service`
- `deploy/community-service`
- `deploy/ad-service`

У каждого чарта есть `values-dev.yaml` и `values-prod.yaml`. Образы: `ghcr.io/mtc-reddit/<service>:1.0.0`.

Сервисы получают настройки соединений из Kubernetes Secret `reddit-app-secrets` (сам Secret и значения не хранятся в Git). Ключи: `POST_DB_WRITE_DSN`, `POST_DB_READ_DSN`, `COMMUNITY_DB_WRITE_DSN`, `COMMUNITY_DB_READ_DSN`, `AD_DB_WRITE_DSN`, `AD_DB_READ_DSN`, `REDIS_ADDR`, `REDIS_TLS`. В регионе A read/write DSN указывают на primary; в B/C write DSN направляются в primary через VPC peering (маршруты, SG и DNS resolution peering включены), read DSN — на локальную RDS read replica; Redis всегда локальный. Пароли — отдельные прикладные DB users, хранящиеся в AWS Secrets Manager; root Terraform создаёт RDS master secret автоматически.

В чартах также включён `ServiceMonitor` для `/metrics` с интервалом 30 секунд; Prometheus Operator установлен через `kube-prometheus-stack`. В текущих monitoring values `grafana.enabled=false` и `alertmanager.enabled=false`: Prometheus собирает метрики, но Grafana/Alertmanager в этом комплекте не развёрнуты.

В чартах:
- `startupProbe`, `readinessProbe`, `livenessProbe` на `/healthz` и `/ready` не допускают отправку трафика до готовности приложения;
- `holdApplicationUntilProxyStarts: true` задерживает запуск приложения до готовности Istio proxy;
- `terminationGracePeriodSeconds: 45`; `preStop` — `sleep 5`; Envoy настроен на `terminationDrainDuration: 30s`;
- requests/limits соответствуют REPLICAS;
- prod включает PDB и topology spread по AZ;
- HPA включён для feed-service, post-service и ad-service с `ContainerResource` по контейнеру приложения; community фиксирован. PDB в prod: feed 6, post 9, community 2, ad 5; dev HPA/PDB выключены.

## 8. Terraform и состояние

`infra/terraform/` — общий Terraform-код для dev и prod. Отличия задаются `envs/dev.tfvars` и `envs/prod.tfvars`. В prod создаются три VPC/EKS кластера, managed PostgreSQL primary и cross-region replicas, Redis cache в каждом регионе. В dev создаётся один кластер и минимальные managed-хранилища.

`infra/platform/` — Helm-релизы Istio base, istiod, gateway и `kube-prometheus-stack`; здесь же создаётся StorageClass `gp3` для PVC Prometheus. В EKS-кластере Terraform устанавливает managed add-on `aws-ebs-csi-driver`, его права добавлены node IAM role. `infra/platform/` управляет тремя prod-кластерами через три aliased Helm provider (`helm.use1`, `helm.usw2`, `helm.euw1`) и три aliased Kubernetes provider. Значения `cluster_name`, `vpc_id`, `lb_controller_role_arn` для каждого кластера получаются через `terraform_remote_state` из `infra` state. Это даёт один `infra` state и один `platform` state на prod; для dev — один `infra` и один `platform` state (один кластер `use1`).

Предусмотрены backend-файлы для облачной инфраструктуры и платформы. Используется S3 backend с `use_lockfile = true` (Terraform >=1.10); bucket создан заранее, включены versioning и шифрование. В prod: один `infra` state и один `platform` state (три кластера управляются через три aliased Helm/Kubernetes provider). В dev: один `infra` и один `platform` state (один кластер). Backend-файлы: `envs/prod.backend.hcl`, `envs/dev.backend.hcl` — по одному на окружение.

## 9. Проверки без создания облачных ресурсов

Версии: Terraform >=1.10, AWS provider 6.75.0, Helm provider 2.17, Kubernetes provider 2.35, Helm CLI 3.16+, kubeconform 0.6.x, Kubernetes/EKS 1.36, Istio 1.32.1, kube-prometheus-stack 96.2.1, Kubernetes schema 1.36.0. Проверки не выполняют `apply` и не создают платные ресурсы.

Из корня проекта:
```bash
bash scripts/check.sh
```

Скрипт выполняет:
- `helm lint` и `helm template` для каждого application chart в dev и prod;
- `kubeconform -strict` для сгенерированных манифестов;
- `terraform init -backend=false` и `terraform validate` для `infra/terraform/` и `infra/platform/`.

Скрипт также выполняет `helm template` для Istio base, istiod, gateway и kube-prometheus-stack в dev/prod; для kube-prometheus-stack используется `--include-crds` и `--kube-version 1.36.0`. Проверяются CRD Prometheus, ServiceMonitor, PodMonitor, PrometheusRule, Deployment оператора и `kind: Prometheus`. Terraform `validate` не читает tfvars: имена и типы всех переменных в `envs/*.tfvars` сверены вручную с `variables.tf`. Для app-чартов `ServiceMonitor` — CRD Prometheus Operator, поэтому при локальном `kubeconform` используется `-ignore-missing-schemas`; тип `ServiceMonitor` создаётся самим kube-prometheus-stack. Проверки `terraform validate` не проверяют доступность AWS, реальные квоты, цены, IAM и фактическую производительность. `helm template` не подтверждает работоспособность приложения и доступность его образа.
