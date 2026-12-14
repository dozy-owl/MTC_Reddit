# Reddit — ДЗ 1–3

## Документы
- [ДЗ 1 — требования и workload](docs/1-requirements.md)
- [ДЗ 2 — C4 Container, трассировка, контракты, LOAD/TRAFFIC, BUDGET, SLO и METRICS](docs/2-architecture.md)
- [ДЗ 3 — Deployment, REPLICAS, REQUESTS, NODES, STORAGE, Helm и Terraform](docs/3-platform.md)
- [C4 Deployment, исходник PlantUML](docs/diagrams/deployment.puml)

## Структура
- `api/` — OpenAPI HTTP-контракты и gRPC `.proto`.
- `db/` — SQL-схемы и запросы PostgreSQL, Redis key/command contract.
- `deploy/` — Helm-чарты четырёх прикладных сервисов, values для dev/prod.
- `infra/terraform/` — AWS инфраструктура.
- `infra/platform/` — Helm-релизы Istio и kube-prometheus-stack.
- `scripts/check.sh` — локальная проверка чартов, манифестов и Terraform.

При выполнении дз использовался ии для редакции файлов, генерации ряда файлов по критериям (*.yaml и пр) и проверки