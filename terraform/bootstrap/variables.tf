variable "aws_region" {
  description = "AWS region for the Terraform state infrastructure (Sydney)"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "Project name used for naming resources"
  type        = string
  default     = "taskflow"
}

variable "environment" {
  description = "Target deployment environment"
  type        = string
  default     = "prod"
}
