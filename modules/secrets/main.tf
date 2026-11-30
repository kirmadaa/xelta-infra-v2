# -----------------------------------------------------------------------------
# modules/secrets/main.tf  (PRD s15 "Secrets", s19 "Secrets")
# Secret values live in Parameter Store as SecureString (Standard tier: no charge),
# never in Secrets Manager. Terraform creates NO parameter: the owning workload (the
# k3s server, CI, an operator) creates it with `aws ssm put-parameter --type
# SecureString`, so values stay out of state and the plan role never needs to
# decrypt them. This module fixes the names and ARNs that IAM policies and scripts
# use, and publishes the ARNs under /platform/tf/<env>/<region>/secrets/<key>.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  names = { for k, _ in var.secrets : k => "/platform/secret/${var.env}/${var.region}/${k}" }
  arns = {
    for k, n in local.names : k => "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${n}"
  }

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "secrets"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

resource "aws_ssm_parameter" "arns" {
  for_each = local.arns

  name        = "/platform/tf/${var.env}/${var.region}/secrets/${each.key}"
  type        = "String"
  value       = each.value
  description = "ARN of the SecureString parameter ${local.names[each.key]} (created by its owner, not by Terraform)"
  tags        = local.base_tags
}
