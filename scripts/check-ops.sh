#!/usr/bin/env bash
# Проверки ДЗ#4 без кластера: Helm-релизы обоих окружений, манифесты Argo CD и мониторинга, правила Prometheus.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
K8S_VERSION="${K8S_VERSION:-1.36.0}"
CRDS="https://raw.githubusercontent.com/datreeio/CRDs-catalog/main"
KC=(kubeconform -strict -summary -kubernetes-version "$K8S_VERSION"
    -schema-location default
    -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json")

for tool in helm kubeconform promtool python3; do
  command -v "$tool" >/dev/null || { echo "$tool is required"; exit 1; }
done

namespace_for() {
  case "$1" in
    ingress) echo istio-ingress ;;
    monitoring) echo monitoring ;;
    *) echo reddit ;;
  esac
}

# 1. Helm-релизы приложений, mesh, ingress и monitoring в dev и prod
CHARTS=()
for dir in "$ROOT"/deploy/*/ "$ROOT"/monitoring/; do
  [ -f "$dir/Chart.yaml" ] && CHARTS+=("${dir%/}")
done
for chart in "${CHARTS[@]}"; do
  name="$(basename "$chart")"
  ns="$(namespace_for "$name")"
  for env in dev prod; do
    values="$chart/values-$env.yaml"
    echo "== $name / $env (namespace $ns)"
    helm lint "$chart" -f "$values" --namespace "$ns"
    helm template "$name" "$chart" -f "$values" --namespace "$ns" | "${KC[@]}"
  done
done

# 2. Манифесты Argo CD
echo "== deploy/argocd"
"${KC[@]}" "$ROOT"/deploy/argocd/*.yaml

# 3. Правила Prometheus: обычные файлы правил
echo "== promtool: monitoring/rules"
promtool check rules "$ROOT"/monitoring/rules/*.rules.yaml

# 4. Правила из PrometheusRule: spec извлекается из отрендеренного манифеста
echo "== promtool: spec of rendered PrometheusRule (dev, prod)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
for env in dev prod; do
  helm template monitoring "$ROOT/monitoring" -f "$ROOT/monitoring/values-$env.yaml" --namespace monitoring >"$TMP/rendered-$env.yaml"
  python3 - "$TMP/rendered-$env.yaml" "$TMP/$env" <<'PY'
import sys, os, yaml
src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
n = 0
for doc in yaml.safe_load_all(open(src)):
    if doc and doc.get("kind") == "PrometheusRule":
        name = doc["metadata"]["name"]
        with open(os.path.join(out, name + ".rules.yaml"), "w") as f:
            yaml.safe_dump(doc["spec"], f, allow_unicode=True)
        n += 1
if n == 0:
    sys.exit("no PrometheusRule rendered")
print(f"extracted {n} PrometheusRule spec(s)")
PY
  promtool check rules "$TMP/$env"/*.rules.yaml
done
echo "ДЗ#4: все проверки пройдены. Кластер не использовался."
