terraform {
  required_version = "~> 1.10.5"
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = "~> 5.82"
      configuration_aliases = [aws.aps1, aws.eun1, aws.use2]
    }
  }
}
