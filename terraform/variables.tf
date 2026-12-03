# -----------------------------------------------------------------------------
# Core
# -----------------------------------------------------------------------------
variable "aws_region" {
  description = "AWS region (Sydney)"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "Project name prefix used for resource naming and tagging"
  type        = string
  default     = "taskflow"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "prod"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging or prod."
  }
}

variable "owner" {
  description = "Owner tag"
  type        = string
  default     = "Sidharth"
}

variable "github_repo" {
  description = "GitHub repository (owner/repo), used for tagging"
  type        = string
  default     = "sidharthhhh/taskflow-devops"
}

# -----------------------------------------------------------------------------
# Network
# -----------------------------------------------------------------------------
variable "vpc_cidr" {
  description = "VPC CIDR (subnets are derived automatically)"
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of AZs (2 or 3)"
  type        = number
  default     = 2
}

variable "single_nat_gateway" {
  description = "One shared NAT (cheap) vs one per AZ (HA). Set false for production resilience."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "VPC flow logs (REJECT traffic) to CloudWatch"
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# EKS
# -----------------------------------------------------------------------------
variable "cluster_version" {
  description = "Kubernetes version. Must be in STANDARD support (1.31-1.34 are already in 6x-priced extended support)."
  type        = string
  default     = "1.36"
}

variable "endpoint_public_access" {
  description = "Expose the Kubernetes API publicly (limited to admin_cidrs). false = private only (needs VPN/bastion)."
  type        = bool
  default     = true
}

variable "admin_cidrs" {
  description = "CIDRs allowed to reach the public API endpoint, e.g. [\"203.0.113.7/32\"]. Required when endpoint_public_access = true."
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "admin_cidrs must not contain 0.0.0.0/0. Use your own /32."
  }
}

variable "admin_principal_arns" {
  description = "Additional IAM roles/users granted cluster-admin (the applying identity is admin automatically)"
  type        = list(string)
  default     = []
}

variable "node_instance_types" {
  description = "Instance types (t3.medium = 17 pods/node; t3.micro caps at 4 and cannot fit this stack)"
  type        = list(string)
  default     = ["t3.medium"]
}

variable "node_capacity_type" {
  description = "ON_DEMAND or SPOT"
  type        = string
  default     = "ON_DEMAND"
}

variable "node_desired_size" {
  description = "Initial node count"
  type        = number
  default     = 3
}

variable "node_min_size" {
  description = "Minimum node count"
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum node count"
  type        = number
  default     = 6
}

# -----------------------------------------------------------------------------
# ECR (optional: images are on Docker Hub today)
# -----------------------------------------------------------------------------
variable "enable_ecr" {
  description = "Create ECR repositories"
  type        = bool
  default     = false
}

variable "ecr_repositories" {
  description = "ECR repositories to create when enable_ecr = true"
  type        = list(string)
  default = [
    "taskflow-app",
    "taskflow-auth-service",
    "taskflow-analytics-service",
    "taskflow-scheduler-service",
    "taskflow-notification-service",
    "taskflow-audit-service",
    "taskflow-frontend"
  ]
}

variable "ecr_image_tag_mutability" {
  description = "MUTABLE or IMMUTABLE"
  type        = string
  default     = "IMMUTABLE"
}

# -----------------------------------------------------------------------------
# Budget
# -----------------------------------------------------------------------------
variable "enable_budget" {
  description = "Create an AWS Budget with email alerts"
  type        = bool
  default     = true
}

variable "monthly_budget_limit" {
  description = "Monthly budget in USD. The default stack (EKS + 3x t3.medium + NAT) runs about 240/month."
  type        = string
  default     = "250"
}

variable "budget_alert_email" {
  description = "Email for budget alerts (set a REAL address in terraform.tfvars)"
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_alert_email)) && !endswith(var.budget_alert_email, "@example.com")
    error_message = "budget_alert_email must be a real email address (not @example.com)."
  }
}

# -----------------------------------------------------------------------------
# Secrets / External Secrets Operator
# -----------------------------------------------------------------------------
variable "secret_recovery_window_days" {
  description = "Days Secrets Manager keeps a deleted secret (7-30). 0 = immediate, unrecoverable."
  type        = number
  default     = 7
}
