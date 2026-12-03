output "argocd_admin_password_command" {
  description = "Read the initial ArgoCD admin password (delete the secret after changing it)"
  value       = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath=\"{.data.password}\" | base64 -d"
}

output "argocd_port_forward_command" {
  description = "ArgoCD UI is private (ClusterIP): reach it through a port-forward at https://localhost:8080"
  value       = "kubectl -n argocd port-forward svc/argocd-server 8080:80"
}

output "grafana_port_forward_command" {
  description = "Grafana is private (ClusterIP): reach it at http://localhost:3000"
  value       = "kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80"
}
