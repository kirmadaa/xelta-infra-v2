terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Per-environment settings live in envs/<env>/backend.hcl:
  #   terraform init -backend-config=../envs/prod/backend.hcl
  backend "s3" {}
}
