# =============================================================================
#  Layer 1: infra  (VPC + EKS + secrets + backups + budget)
#  Layer 0 = ./bootstrap (state bucket)      Layer 2 = ./platform (ArgoCD, ESO)
#  Splitting layers keeps the kubernetes/helm providers out of this state, so
#  `terraform destroy` here never needs a reachable cluster.
# =============================================================================

locals {
  cluster_name = "${var.project_name}-${var.environment}-cluster"
}

module "vpc" {
  source = "./modules/vpc"

  project_name       = var.project_name
  environment        = var.environment
  cluster_name       = local.cluster_name
  vpc_cidr           = var.vpc_cidr
  az_count           = var.az_count
  single_nat_gateway = var.single_nat_gateway
  enable_flow_logs   = var.enable_flow_logs
}

# Optional: images are currently pulled from Docker Hub.
module "ecr" {
  source   = "./modules/ecr"
  for_each = var.enable_ecr ? toset(var.ecr_repositories) : toset([])

  repository_name      = each.value
  image_tag_mutability = var.ecr_image_tag_mutability
  project_name         = var.project_name
  environment          = var.environment
}

module "eks" {
  source = "./modules/eks"

  project_name           = var.project_name
  environment            = var.environment
  cluster_name           = local.cluster_name
  cluster_version        = var.cluster_version
  private_subnet_ids     = module.vpc.private_subnet_ids
  endpoint_public_access = var.endpoint_public_access
  public_access_cidrs    = var.admin_cidrs
  admin_principal_arns   = var.admin_principal_arns
  node_instance_types    = var.node_instance_types
  node_capacity_type     = var.node_capacity_type
  node_desired_size      = var.node_desired_size
  node_min_size          = var.node_min_size
  node_max_size          = var.node_max_size
}
