terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.33" # 3.x changes provider syntax; upgrade deliberately
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.16" # 3.x changes provider syntax; upgrade deliberately
    }
  }

  # terraform init -backend-config=backend.hcl   (see backend.hcl.example)
  backend "s3" {}
}
