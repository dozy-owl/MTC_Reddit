resource "helm_release" "istio_base_use1" {
  provider         = helm.use1
  name             = "istio-base"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "base"
  version          = var.istio_version
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
}

resource "helm_release" "istio_base_usw2" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.usw2
  name             = "istio-base"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "base"
  version          = var.istio_version
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
}

resource "helm_release" "istio_base_euw1" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.euw1
  name             = "istio-base"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "base"
  version          = var.istio_version
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
}

resource "helm_release" "istiod_use1" {
  provider         = helm.use1
  name             = "istiod"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "istiod"
  version          = var.istio_version
  namespace        = "istio-system"
  create_namespace = true
  values           = [file(var.istiod_values_file)]
  depends_on       = [helm_release.istio_base_use1]
}

resource "helm_release" "istiod_usw2" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.usw2
  name             = "istiod"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "istiod"
  version          = var.istio_version
  namespace        = "istio-system"
  create_namespace = true
  values           = [file(var.istiod_values_file)]
  depends_on       = [helm_release.istio_base_usw2]
}

resource "helm_release" "istiod_euw1" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.euw1
  name             = "istiod"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "istiod"
  version          = var.istio_version
  namespace        = "istio-system"
  create_namespace = true
  values           = [file(var.istiod_values_file)]
  depends_on       = [helm_release.istio_base_euw1]
}

resource "helm_release" "gateway_use1" {
  provider         = helm.use1
  name             = "istio-ingress"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "gateway"
  version          = var.istio_version
  namespace        = "istio-ingress"
  create_namespace = true
  values           = [file(var.gateway_values_file)]
  depends_on       = [helm_release.istiod_use1]
}

resource "helm_release" "gateway_usw2" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.usw2
  name             = "istio-ingress"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "gateway"
  version          = var.istio_version
  namespace        = "istio-ingress"
  create_namespace = true
  values           = [file(var.gateway_values_file)]
  depends_on       = [helm_release.istiod_usw2]
}

resource "helm_release" "gateway_euw1" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.euw1
  name             = "istio-ingress"
  repository       = "https://istio-release.storage.googleapis.com/charts"
  chart            = "gateway"
  version          = var.istio_version
  namespace        = "istio-ingress"
  create_namespace = true
  values           = [file(var.gateway_values_file)]
  depends_on       = [helm_release.istiod_euw1]
}

resource "kubernetes_storage_class_v1" "gp3_use1" {
  provider = kubernetes.use1
  metadata {
    name = "gp3"
  }
  storage_provisioner = "ebs.csi.aws.com"
  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
}

resource "kubernetes_storage_class_v1" "gp3_usw2" {
  count    = var.environment == "prod" ? 1 : 0
  provider = kubernetes.usw2
  metadata {
    name = "gp3"
  }
  storage_provisioner = "ebs.csi.aws.com"
  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
}

resource "kubernetes_storage_class_v1" "gp3_euw1" {
  count    = var.environment == "prod" ? 1 : 0
  provider = kubernetes.euw1
  metadata {
    name = "gp3"
  }
  storage_provisioner = "ebs.csi.aws.com"
  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
}

resource "helm_release" "monitoring_use1" {
  provider         = helm.use1
  name             = "monitoring"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = var.prometheus_chart_version
  namespace        = "monitoring"
  create_namespace = true
  values           = [file(var.monitoring_values_file)]
  depends_on       = [kubernetes_storage_class_v1.gp3_use1]
}

resource "helm_release" "monitoring_usw2" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.usw2
  name             = "monitoring"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = var.prometheus_chart_version
  namespace        = "monitoring"
  create_namespace = true
  values           = [file(var.monitoring_values_file)]
  depends_on       = [kubernetes_storage_class_v1.gp3_usw2]
}

resource "helm_release" "monitoring_euw1" {
  count            = var.environment == "prod" ? 1 : 0
  provider         = helm.euw1
  name             = "monitoring"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = var.prometheus_chart_version
  namespace        = "monitoring"
  create_namespace = true
  values           = [file(var.monitoring_values_file)]
  depends_on       = [kubernetes_storage_class_v1.gp3_euw1]
}