# Prometheus + Grafana, installed from the kube-prometheus-stack Helm chart and
# configured entirely from Terraform. A fresh install already scrapes the
# cluster and renders it - there is nothing to click in the UI afterwards.
#
# What lands in the cluster:
#   * Prometheus Operator + Prometheus  - scrape and store the metrics
#   * Grafana                           - dashboards (standard k8s set + Dealsbe)
#   * Alertmanager                      - routes what the bundled rules fire
#   * kube-state-metrics                - Kubernetes object metrics (HPA, replicas)
#   * node-exporter                     - per-node CPU / memory / disk

resource "kubernetes_namespace" "this" {
  metadata {
    name = var.namespace
    labels = {
      "app.kubernetes.io/part-of" = "dealsbe-monitoring"
    }
  }
}

resource "helm_release" "kube_prometheus_stack" {
  name       = var.release_name
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = var.chart_version
  namespace  = kubernetes_namespace.this.metadata[0].name

  # The chart installs its CRDs and waits for several StatefulSets to become
  # ready; on a fresh cluster that comfortably exceeds the 5 minute default.
  timeout = 900
  wait    = true

  values = [templatefile("${path.module}/values.yaml", {
    storage_class           = var.storage_class
    prometheus_retention    = var.prometheus_retention
    prometheus_storage_size = var.prometheus_storage_size
    grafana_service_type    = var.grafana_service_type
    grafana_admin_user      = var.grafana_admin_user
    grafana_storage_size    = var.grafana_storage_size
    alertmanager_enabled    = var.alertmanager_enabled
  })]

  # Only pin the Grafana admin password when the caller supplied one; otherwise
  # the chart generates a random password into the "grafana" secret. Passing it
  # through set_sensitive keeps it out of the rendered values and the plan output.
  dynamic "set_sensitive" {
    for_each = var.grafana_admin_password != "" ? [1] : []
    content {
      name  = "grafana.adminPassword"
      value = var.grafana_admin_password
    }
  }
}

# ---------------------------------------------------------------------------
# The Dealsbe dashboard
# ---------------------------------------------------------------------------
# Grafana's sidecar imports any ConfigMap labelled grafana_dashboard="1", so a
# dashboard ships as code with the infrastructure instead of being clicked
# together in the UI (and lost on the next redeploy).
#
# The JSON is read with file() rather than templatefile() on purpose: Grafana
# dashboards are full of ${...} tokens of their own ($__rate_interval and
# friends) which templatefile would try to interpolate. A single replace() puts
# the real namespace in without touching anything else.
resource "kubernetes_config_map" "dealsbe_dashboard" {
  metadata {
    name      = "dealsbe-dashboard"
    namespace = kubernetes_namespace.this.metadata[0].name
    labels = {
      grafana_dashboard = "1"
    }
  }

  data = {
    "dealsbe.json" = replace(
      file("${path.module}/dashboards/dealsbe.json"),
      "__APP_NAMESPACE__",
      var.app_namespace,
    )
  }

  depends_on = [helm_release.kube_prometheus_stack]
}
