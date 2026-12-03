# No secret values are exposed here.

output "aws_region" {
  description = "AWS region"
  value       = var.aws_region
}

output "vpc_id" {
  description = "VPC ID"
  value       = module.vpc.vpc_id
}

output "private_subnet_ids" {
  description = "Private subnet IDs"
  value       = module.vpc.private_subnet_ids
}

output "public_subnet_ids" {
  description = "Public subnet IDs"
  value       = module.vpc.public_subnet_ids
}

output "nat_public_ips" {
  description = "Egress IPs of the cluster"
  value       = module.vpc.nat_public_ips
}

output "cluster_name" {
  description = "EKS cluster name (the platform layer looks the cluster up by this name)"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS API endpoint"
  value       = module.eks.cluster_endpoint
}

output "ecr_repository_urls" {
  description = "ECR repository URLs (empty unless enable_ecr = true)"
  value       = { for k, repo in module.ecr : k => repo.repository_url }
}

output "backup_bucket_name" {
  description = "S3 bucket for PostgreSQL backups"
  value       = aws_s3_bucket.backups.id
}

output "db_credentials_secret_name" {
  description = "Secrets Manager secret holding DB and JWT credentials (referenced by the ExternalSecret)"
  value       = aws_secretsmanager_secret.db_credentials.name
}

output "configure_kubectl_command" {
  description = "Command to configure kubectl"
  value       = "aws eks update-kubeconfig --region ${var.aws_region} --name ${module.eks.cluster_name}"
}
