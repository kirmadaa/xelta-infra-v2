# -----------------------------------------------------------------------------
# modules/iam-service-account-role/main.tf
# IAM role assumable by exactly one Kubernetes service account through the
# cluster's self-hosted OIDC issuer (PRD s9 "Security hardening").
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  name_prefix  = "${var.org}-${var.env}-${var.region_short}"
  issuer_host  = replace(var.oidc_issuer_url, "https://", "")
  provider_arn = var.oidc_provider_arn
  role_name    = "${local.name_prefix}-irsa-${var.namespace}-${var.service_name}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Component   = "iam-service-account-role"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

data "aws_iam_policy_document" "trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.issuer_host}:sub"
      values   = ["system:serviceaccount:${var.namespace}:${var.service_name}"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.issuer_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name                 = local.role_name
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary_arn
  max_session_duration = 3600

  tags = merge(local.base_tags, { Name = local.role_name })
}

resource "aws_iam_role_policy_attachment" "this" {
  for_each = toset(var.policy_arns)

  role       = aws_iam_role.this.name
  policy_arn = each.value
}

resource "aws_iam_role_policy" "inline" {
  count = var.inline_policy_json == null ? 0 : 1

  name   = "inline"
  role   = aws_iam_role.this.id
  policy = var.inline_policy_json
}
