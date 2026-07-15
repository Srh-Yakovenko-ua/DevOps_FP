output "namespace" {
  description = "Namespace Prometheus and Grafana run in."
  value       = kubernetes_namespace.this.metadata[0].name
}

output "grafana_service_name" {
  description = "Name of the Grafana Service."
  value       = "grafana"
}

output "grafana_port_forward_command" {
  description = "Opens Grafana on http://localhost:3000 (user: admin)."
  value       = "kubectl port-forward svc/grafana 3000:80 -n ${var.namespace}"
}

output "grafana_admin_password_command" {
  description = "Prints the Grafana admin password."
  value       = "kubectl -n ${var.namespace} get secret grafana -o jsonpath='{.data.admin-password}' | base64 -d"
}

output "grafana_url_command" {
  description = "Prints the Grafana LoadBalancer URL. Only meaningful when grafana_service_type is LoadBalancer."
  value       = "kubectl -n ${var.namespace} get svc grafana -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'"
}

output "prometheus_port_forward_command" {
  description = "Opens the Prometheus UI on http://localhost:9090."
  value       = "kubectl port-forward svc/${var.release_name}-kube-prometheus-prometheus 9090:9090 -n ${var.namespace}"
}

output "dashboard_config_map" {
  description = "ConfigMap holding the Dealsbe Grafana dashboard."
  value       = kubernetes_config_map.dealsbe_dashboard.metadata[0].name
}
