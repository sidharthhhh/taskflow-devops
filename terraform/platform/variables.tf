variable "aws_region" {
  description = "AWS region (Sydney)"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "Project name"
  type        = string
  default     = "taskflow"
}

variable "environment" {
  description = "Environment"
  type        = string
  default     = "prod"
}

variable "cluster_name" {
  description = "EKS cluster created by the infra layer (output cluster_name)"
  type        = string
  default     = "taskflow-prod-cluster"
}

variable "github_repo" {
  description = "GitHub repository (owner/repo) that ArgoCD tracks"
  type        = string
  default     = "sidharthhhh/taskflow-devops"
}

variable "argocd_target_revision" {
  description = "Git branch/tag tracked by ArgoCD"
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "argo/argo-cd Helm chart version"
  type        = string
  default     = "10.18.2"
}

variable "external_secrets_chart_version" {
  description = "external-secrets Helm chart version"
  type        = string
  default     = "2.15.0"
}

variable "enable_monitoring" {
  description = "Deploy kube-prometheus-stack through ArgoCD"
  type        = bool
  default     = true
}

variable "monitoring_chart_version" {
  description = "kube-prometheus-stack chart version"
  type        = string
  default     = "93.4.1"
}
