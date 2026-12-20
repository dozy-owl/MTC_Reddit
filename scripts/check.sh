#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
K8S_VERSION="1.36.0"

command -v helm >/dev/null || { echo "helm is required"; exit 1; }
command -v kubeconform >/dev/null || { echo "kubeconform is required"; exit 1; }
command -v terraform >/dev/null || { echo "terraform is required"; exit 1; }

for chart in "$ROOT"/deploy/*; do
  [ -f "$chart/Chart.yaml" ] || continue
  for env in dev prod; do
    values="$chart/values-$env.yaml"
    echo "Checking $(basename "$chart") / $env"
    helm lint "$chart" -f "$values"
    helm template "$(basename "$chart")" "$chart" -f "$values" |
      kubeconform -strict -kubernetes-version "$K8S_VERSION" -schema-location default \
        -schema-location "https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"
  done
done

for dir in "$ROOT/infra/terraform" "$ROOT/infra/platform"; do
  echo "Validating $dir"
  (cd "$dir" && terraform init -backend=false && terraform validate)
done

ISTIO_VERSION="1.32.1"
PROM_VERSION="96.2.1"
helm repo add --force-update istio https://istio-release.storage.googleapis.com/charts
helm repo add --force-update prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

for env in dev prod; do
  helm template istio-base istio/base --version "$ISTIO_VERSION" --namespace istio-system --include-crds >/tmp/istio-base-"$env".yaml
  helm template istiod istio/istiod --version "$ISTIO_VERSION" --namespace istio-system \
    -f "$ROOT/infra/platform/istiod-values-$env.yaml" >/tmp/istiod-"$env".yaml
  helm template istio-ingress istio/gateway --version "$ISTIO_VERSION" --namespace istio-ingress \
    -f "$ROOT/infra/platform/gateway-values-$env.yaml" >/tmp/istio-gateway-"$env".yaml
  for manifest in /tmp/istio-base-"$env".yaml /tmp/istiod-"$env".yaml /tmp/istio-gateway-"$env".yaml; do
    kubeconform -strict -kubernetes-version "$K8S_VERSION" <"$manifest"
  done
done
for env in dev prod; do
  helm template monitoring prometheus-community/kube-prometheus-stack \
    --version "$PROM_VERSION" --namespace monitoring \
    -f "$ROOT/infra/platform/monitoring-values-$env.yaml" \
    --include-crds --kube-version "$K8S_VERSION" >/tmp/monitoring-"$env".yaml
  kubeconform -strict -kubernetes-version "$K8S_VERSION" \
    -ignore-missing-schemas </tmp/monitoring-"$env".yaml
  for crd in servicemonitors.monitoring.coreos.com podmonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com prometheuses.monitoring.coreos.com; do
    grep -q "name: $crd" /tmp/monitoring-"$env".yaml || { echo "CRD $crd missing ($env)"; exit 1; }
  done
  grep -q 'kind: Prometheus' /tmp/monitoring-"$env".yaml || { echo "Prometheus resource missing ($env)"; exit 1; }
  grep -q 'kube-prometheus-operator' /tmp/monitoring-"$env".yaml || { echo "Prometheus Operator release resources missing ($env)"; exit 1; }
done

bash "$ROOT/scripts/check-ops.sh"

echo "All local checks completed. No cloud resources were created."
