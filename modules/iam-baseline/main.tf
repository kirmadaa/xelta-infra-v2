# -----------------------------------------------------------------------------
# modules/iam-baseline/main.tf
# CI identity for the account (PRD s15 IAM, s19 CI/CD, s24 Credentials):
#   - GitHub OIDC provider; no IAM users, no long-lived keys
#   - permission boundary for everything Terraform creates
#   - tf-plan   : read-only + state access, trusted from pull requests
#   - tf-apply  : write, trusted only from named GitHub environments
#   - ci-build  : push images to ECR
#   - ecs-deploy: register task definitions and update services
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  account_id  = data.aws_caller_identity.current.account_id
  partition   = data.aws_partition.current.partition
  repo_slug   = "${var.github_org}/${var.github_repo}"

  # Application repositories (org/repo) whose deploy pipelines run in one of the
  # approved GitHub environments and may assume the build and ECS deploy roles.
  ci_repo_environment_subjects = [
    for pair in setproduct(var.ci_github_repos, var.github_apply_environments) :
    "repo:${pair[0]}:environment:${pair[1]}"
  ]
  app_deploy_subjects = [
    for pair in setproduct(var.ci_github_repos, var.app_deploy_environments) :
    "repo:${pair[0]}:environment:${pair[1]}"
  ]
  # Environments whose config and env-file buckets the ECS deploy role may use.
  ecs_deploy_envs = concat([var.env], var.app_deploy_environments)

  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : "arn:${local.partition}:iam::${local.account_id}:oidc-provider/token.actions.githubusercontent.com"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Component   = "iam-baseline"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  state_object_arns = [for a in var.state_bucket_arns : "${a}/*"]
}

# ---------------------------------------------------------------------------
# GitHub OIDC
# ---------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-github-oidc" })
}

# ---------------------------------------------------------------------------
# Permission boundary
# Caps every role Terraform creates. Roles may use any service API, but can
# never mint users or keys, change the boundary, or switch off audit controls.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "boundary" {
  statement {
    sid       = "AllowServiceActions"
    effect    = "Allow"
    actions   = ["*"]
    resources = ["*"]
  }

  statement {
    sid    = "DenyIdentityEscalation"
    effect = "Deny"
    actions = [
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
      "iam:CreateOpenIDConnectProvider",
      "iam:CreateSAMLProvider",
      "iam:DeleteRolePermissionsBoundary",
      "iam:PutRolePermissionsBoundary",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:CreatePolicyVersion",
      "iam:SetDefaultPolicyVersion",
      "organizations:*",
      "account:*",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "DenyAuditTampering"
    effect = "Deny"
    actions = [
      "cloudtrail:StopLogging",
      "cloudtrail:DeleteTrail",
      "cloudtrail:UpdateTrail",
      "cloudtrail:PutEventSelectors",
      "guardduty:DeleteDetector",
      "guardduty:DisassociateFromMasterAccount",
      "guardduty:UpdateDetector",
      "securityhub:DisableSecurityHub",
      "securityhub:BatchDisableStandards",
      "config:StopConfigurationRecorder",
      "config:DeleteConfigurationRecorder",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "boundary" {
  name        = "${local.name_prefix}-permission-boundary"
  description = "Permission boundary attached to every IAM role created by Terraform"
  policy      = data.aws_iam_policy_document.boundary.json

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# Trust policies
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "trust_plan" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "repo:${local.repo_slug}:pull_request",
        "repo:${local.repo_slug}:ref:refs/heads/main",
      ]
    }
  }
}

data "aws_iam_policy_document" "trust_apply" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = concat(
        [for e in var.github_apply_environments : "repo:${local.repo_slug}:environment:${e}"],
        local.ci_repo_environment_subjects,
      )
    }
  }
}

# The ECS deploy role: as trust_apply, plus the application repositories in
# app_deploy_environments.
data "aws_iam_policy_document" "trust_ecs_deploy" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = concat(
        [for e in var.github_apply_environments : "repo:${local.repo_slug}:environment:${e}"],
        local.ci_repo_environment_subjects,
        local.app_deploy_subjects,
      )
    }
  }
}

# Build and deploy run from main only.
data "aws_iam_policy_document" "trust_main" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = concat([
        "repo:${local.repo_slug}:ref:refs/heads/main",
        "repo:${local.repo_slug}:environment:*",
      ], local.ci_repo_environment_subjects, local.app_deploy_subjects)
    }
  }
}

# ---------------------------------------------------------------------------
# tf-plan: read-only
# ---------------------------------------------------------------------------

resource "aws_iam_role" "plan" {
  name                 = "${local.name_prefix}-iam-tf-plan"
  description          = "Terraform plan (read-only) assumed by GitHub Actions on pull requests"
  assume_role_policy   = data.aws_iam_policy_document.trust_plan.json
  max_session_duration = 3600

  tags = local.base_tags
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ReadState"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = local.state_object_arns
  }

  statement {
    sid       = "ListState"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = var.state_bucket_arns
  }

  # S3-native locking writes a .tflock object next to the state file.
  statement {
    sid       = "LockState"
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = [for a in var.state_bucket_arns : "${a}/*.tflock"]
  }

  statement {
    sid       = "DecryptState"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = ["*"]

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["s3.*.amazonaws.com"]
    }
  }

  # Plans never read secret values. Layers still discover each other through the
  # plain /platform/tf/* parameters; SecureStrings live under /platform/secret/*.
  statement {
    sid       = "DenySecretValues"
    effect    = "Deny"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = ["arn:${local.partition}:ssm:*:${local.account_id}:parameter/platform/secret/*"]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "terraform-state"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_state.json
}

# ---------------------------------------------------------------------------
# tf-apply: power user, with IAM writes held inside the permission boundary
# ---------------------------------------------------------------------------

resource "aws_iam_role" "apply" {
  name                 = "${local.name_prefix}-iam-tf-apply"
  description          = "Terraform apply assumed by GitHub Actions from approved environments only"
  assume_role_policy   = data.aws_iam_policy_document.trust_apply.json
  max_session_duration = 3600

  tags = local.base_tags
}

resource "aws_iam_role_policy_attachment" "apply_poweruser" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "apply_iam" {
  statement {
    sid    = "ManageRolesInsideBoundary"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:PutRolePermissionsBoundary",
    ]
    resources = ["arn:${local.partition}:iam::${local.account_id}:role/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.boundary.arn]
    }
  }

  statement {
    sid    = "ManageIamObjects"
    effect = "Allow"
    actions = [
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:PutRolePolicy",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:CreatePolicy",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:SetDefaultPolicyVersion",
      "iam:TagPolicy",
      "iam:UntagPolicy",
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:CreateServiceLinkedRole",
      "iam:CreateOpenIDConnectProvider",
      "iam:DeleteOpenIDConnectProvider",
      "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:TagOpenIDConnectProvider",
      "iam:PassRole",
      "iam:Get*",
      "iam:List*",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "NeverDropBoundary"
    effect = "Deny"
    actions = [
      "iam:DeleteRolePermissionsBoundary",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "NeverMintUsers"
    effect = "Deny"
    actions = [
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "apply_iam" {
  name   = "iam-within-boundary"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_iam.json
}

data "aws_iam_policy_document" "apply_state" {
  statement {
    sid       = "State"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = local.state_object_arns
  }

  statement {
    sid       = "StateBuckets"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = var.state_bucket_arns
  }

  statement {
    sid       = "StateKms"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = ["*"]

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["s3.*.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "apply_state" {
  name   = "terraform-state"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_state.json
}

# ---------------------------------------------------------------------------
# ci-build: push images to ECR
# ---------------------------------------------------------------------------

resource "aws_iam_role" "build" {
  name                 = "${local.name_prefix}-iam-ci-build"
  description          = "Image build and push from GitHub Actions"
  assume_role_policy   = data.aws_iam_policy_document.trust_main.json
  max_session_duration = 3600

  tags = local.base_tags
}

data "aws_iam_policy_document" "build" {
  statement {
    sid       = "EcrLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  dynamic "statement" {
    for_each = length(var.ecr_repository_arns) > 0 ? [1] : []
    content {
      sid    = "EcrPush"
      effect = "Allow"
      actions = [
        "ecr:BatchCheckLayerAvailability",
        "ecr:BatchGetImage",
        "ecr:CompleteLayerUpload",
        "ecr:CreateRepository",
        "ecr:TagResource",
        "ecr:DescribeImages",
        "ecr:DescribeRepositories",
        "ecr:PutLifecyclePolicy",
        "ecr:GetLifecyclePolicy",
        "ecr:DescribeImageScanFindings",
        "ecr:GetDownloadUrlForLayer",
        "ecr:InitiateLayerUpload",
        "ecr:PutImage",
        "ecr:StartImageScan",
        "ecr:UploadLayerPart",
      ]
      resources = var.ecr_repository_arns
    }
  }
}

resource "aws_iam_role_policy" "build" {
  name   = "ecr-push"
  role   = aws_iam_role.build.id
  policy = data.aws_iam_policy_document.build.json
}

# ---------------------------------------------------------------------------
# ecs-deploy: render and roll task definitions for frontend, backend, Kong
# ---------------------------------------------------------------------------

resource "aws_iam_role" "ecs_deploy" {
  name                 = "${local.name_prefix}-iam-ecs-deploy"
  description          = "ECS service deployments from the release pipeline"
  assume_role_policy   = data.aws_iam_policy_document.trust_ecs_deploy.json
  max_session_duration = 3600

  tags = local.base_tags
}

data "aws_iam_policy_document" "ecs_deploy" {
  statement {
    sid    = "EcsDeploy"
    effect = "Allow"
    actions = [
      "ecs:DescribeServices",
      "ecs:DescribeTaskDefinition",
      "ecs:DescribeTasks",
      "ecs:ListTasks",
      "ecs:RegisterTaskDefinition",
      "ecs:TagResource",
      "ecs:UpdateService",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "PassTaskRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [for p in var.ecs_deploy_role_name_patterns : "arn:${local.partition}:iam::${local.account_id}:role/${p}"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid       = "KongAndEnvConfigObjects"
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:ListBucket"]
    resources = flatten([for e in local.ecs_deploy_envs : ["arn:${local.partition}:s3:::${var.org}-${e}-*-config*", "arn:${local.partition}:s3:::${var.org}-${e}-*-config*/*"]])
  }

  statement {
    sid       = "ReadEnvFiles"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:ListBucket"]
    resources = flatten([for e in local.ecs_deploy_envs : ["arn:${local.partition}:s3:::${var.org}-${e}-*-ecs-env-*", "arn:${local.partition}:s3:::${var.org}-${e}-*-ecs-env-*/*"]])
  }

  statement {
    sid       = "ConfigObjectKms"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = ["*"]

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["s3.*.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "ecs_deploy" {
  name   = "ecs-deploy"
  role   = aws_iam_role.ecs_deploy.id
  policy = data.aws_iam_policy_document.ecs_deploy.json
}
