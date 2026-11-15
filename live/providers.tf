locals {
  default_tags = merge({
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }, var.extra_tags)
}

# Terraform can't create providers dynamically, so the supported regions are
# declared statically. Turn a region on/off per environment with regions.<r>.enabled.

provider "aws" {
  alias   = "ap_south_1"
  region  = "ap-south-1" # Mumbai (VPC peering hub)
  profile = var.aws_profile
  default_tags {
    tags = local.default_tags
  }
}

provider "aws" {
  alias   = "eu_central_1"
  region  = "eu-central-1" # Frankfurt
  profile = var.aws_profile
  default_tags {
    tags = local.default_tags
  }
}

provider "aws" {
  alias   = "eu_west_3"
  region  = "eu-west-3" # Paris
  profile = var.aws_profile
  default_tags {
    tags = local.default_tags
  }
}

provider "aws" {
  alias   = "us_east_1"
  region  = "us-east-1" # N. Virginia (being retired; kept so its resources can be destroyed)
  profile = var.aws_profile
  default_tags {
    tags = local.default_tags
  }
}

provider "aws" {
  alias   = "us_east_2"
  region  = "us-east-2" # Ohio
  profile = var.aws_profile
  default_tags {
    tags = local.default_tags
  }
}
