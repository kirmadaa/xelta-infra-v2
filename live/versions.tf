terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.73"
    }
    # Used only by modules/k3s; pinned here so the root controls the version.
    # tflint-ignore: terraform_unused_required_providers
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }

  # Per-environment settings live in envs/<env>/backend.hcl; the bucket name
  # (xelta-tfstate-<account_id>) is passed at init by CI / the Makefile.
  backend "s3" {}
}
