terraform {
  required_version = ">= 1.10.0" # S3 native state locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial backend: values come from backend.hcl (see backend.hcl.example and
  # `terraform -chdir=bootstrap output backend_config`).
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}
