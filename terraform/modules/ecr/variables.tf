variable "repository_name" {
  description = "Name of the ECR repository"
  type        = string
  default     = "taskflow-app"
}

variable "image_tag_mutability" {
  description = "IMMUTABLE prevents a pushed tag from being overwritten (supply-chain safety)"
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.image_tag_mutability)
    error_message = "image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "kms_key_arn" {
  description = "Optional CMK ARN for repository encryption (null = AWS-managed aws/ecr key)"
  type        = string
  default     = null
}

variable "keep_image_count" {
  description = "How many recent images to retain"
  type        = number
  default     = 30
}

variable "project_name" {
  description = "Project name prefix for tags"
  type        = string
}

variable "environment" {
  description = "Deployment environment"
  type        = string
}
