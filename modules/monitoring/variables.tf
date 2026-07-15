# ---------------------------------------------------------------------------
# Release / placement
# ---------------------------------------------------------------------------
variable "release_name" {
  description = "Helm release name for the kube-prometheus-stack"
  type        = string
  default     = "monitoring"
}

variable "namespace" {
  description = "Namespace Prometheus and Grafana run in"
  type        = string
  default     = "monitoring"
}

variable "chart_version" {
  description = "Version of the prometheus-community/kube-prometheus-stack Helm chart"
  type        = string
}

variable "storage_class" {
  description = "StorageClass used for the Prometheus TSDB and the Grafana volume"
  type        = string
  default     = "gp3"
}

# ---------------------------------------------------------------------------
# Prometheus
# ---------------------------------------------------------------------------
variable "prometheus_retention" {
  description = "How long Prometheus keeps scraped metrics"
  type        = string
  default     = "7d"
}

variable "prometheus_storage_size" {
  description = "Size of the persistent volume backing the Prometheus TSDB"
  type        = string
  default     = "20Gi"
}

# ---------------------------------------------------------------------------
# Grafana
# ---------------------------------------------------------------------------
variable "grafana_service_type" {
  description = "Kubernetes Service type for Grafana (ClusterIP keeps it private; reach it with kubectl port-forward)"
  type        = string
  default     = "ClusterIP"

  validation {
    condition     = contains(["ClusterIP", "NodePort", "LoadBalancer"], var.grafana_service_type)
    error_message = "grafana_service_type must be ClusterIP, NodePort or LoadBalancer."
  }
}

variable "grafana_admin_user" {
  description = "Grafana admin username"
  type        = string
  default     = "admin"
}

variable "grafana_admin_password" {
  description = "Grafana admin password. Empty lets the chart generate a random one (stored in the grafana secret)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "grafana_storage_size" {
  description = "Size of the persistent volume backing Grafana"
  type        = string
  default     = "5Gi"
}

# ---------------------------------------------------------------------------
# Alerting
# ---------------------------------------------------------------------------
variable "alertmanager_enabled" {
  description = "Install Alertmanager alongside Prometheus. The stack's default alert rules fire into it."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Application under observation
# ---------------------------------------------------------------------------
variable "app_namespace" {
  description = "Namespace of the application the bundled Dealsbe dashboard reports on"
  type        = string
  default     = "dealsbe"
}
