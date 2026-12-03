variable "project_name" {
  description = "Project name prefix for naming"
  type        = string
}

variable "environment" {
  description = "Deployment environment"
  type        = string
}

variable "cluster_name" {
  description = "EKS cluster name, used for the kubernetes.io/cluster/* subnet discovery tags"
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC (a /16 is recommended: pods consume VPC IPs)"
  type        = string

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && tonumber(split("/", var.vpc_cidr)[1]) <= 18
    error_message = "vpc_cidr must be a valid CIDR no smaller than a /18 (private subnets are carved out of it)."
  }
}

variable "az_count" {
  description = "Number of Availability Zones to spread subnets over (2 is the minimum for EKS, 3 for higher resilience)"
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3 (ap-southeast-2 has 3 AZs)."
  }
}

variable "single_nat_gateway" {
  description = "true = one shared NAT gateway (~$33/mo, egress SPOF); false = one per AZ (HA, ~$33/mo each)"
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Send VPC flow logs for REJECTed traffic to CloudWatch"
  type        = bool
  default     = true
}

variable "flow_logs_retention_days" {
  description = "CloudWatch retention for flow logs"
  type        = number
  default     = 30
}
