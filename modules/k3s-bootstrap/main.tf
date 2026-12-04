# -----------------------------------------------------------------------------
# modules/k3s-bootstrap/main.tf
# Bootstrap bucket, SSM delivery of the Argo CD install and root Application,
# and the IRSA roles that the platform add-ons assume.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  account_id  = data.aws_caller_identity.current.account_id
  prefix      = "bootstrap/${var.cluster_name}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "k3s-bootstrap"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  argocd_manifest = templatefile("${path.module}/templates/argocd.yaml.tpl", {
    chart_version  = var.argocd_chart_version
    region         = var.region
    image_registry = var.argocd_image_registry
    admin_enabled  = tostring(var.argocd_admin_enabled)
    oidc_issuer    = var.argocd_oidc_issuer
  })

  root_app_manifest = templatefile("${path.module}/templates/root-app.yaml.tpl", {
    cluster_name = var.cluster_name
    region       = var.region
    is_hub       = tostring(var.is_hub)
    git_repo_url = var.git_repo_url
    git_revision = var.git_revision
  })

  apply_script = templatefile("${path.module}/templates/apply.sh.tpl", {
    region         = var.region
    bucket         = aws_s3_bucket.bootstrap.id
    prefix         = local.prefix
    git_secret_arn = var.git_credentials_secret_arn
    join_token_arn = coalesce(var.join_token_secret_arn, "")
    secrets_key    = var.secrets_kms_key_arn
    git_repo_url   = var.git_repo_url

    traefik_host_port = var.enable_traefik_host_port
    valkey_enabled    = var.enable_valkey
    valkey_env_bucket = coalesce(var.valkey_env_bucket, "unused")
  })

  valkey_manifest = var.enable_valkey ? templatefile("${path.module}/templates/valkey.yaml.tpl", {
    image     = var.valkey_image
    maxmemory = var.valkey_maxmemory
  }) : ""

  traefik_manifest = var.enable_traefik_host_port ? templatefile("${path.module}/templates/traefik.yaml.tpl", {
    trusted_cidrs = var.traefik_trusted_cidrs
  }) : ""
}

# ---------------------------------------------------------------------------
# Bootstrap bucket (manifests only; no secrets)
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "bootstrap" {
  bucket        = "${local.name_prefix}-k3s-bootstrap-${local.account_id}"
  force_destroy = false

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-k3s-bootstrap" })
}

resource "aws_s3_bucket_versioning" "bootstrap" {
  bucket = aws_s3_bucket.bootstrap.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "bootstrap" {
  bucket = aws_s3_bucket.bootstrap.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "bootstrap" {
  bucket = aws_s3_bucket.bootstrap.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "bootstrap" {
  bucket = aws_s3_bucket.bootstrap.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

data "aws_iam_policy_document" "bootstrap_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.bootstrap.arn, "${aws_s3_bucket.bootstrap.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "bootstrap" {
  bucket = aws_s3_bucket.bootstrap.id
  policy = data.aws_iam_policy_document.bootstrap_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.bootstrap]
}

resource "aws_s3_object" "argocd" {
  bucket                 = aws_s3_bucket.bootstrap.id
  key                    = "${local.prefix}/argocd.yaml"
  content                = local.argocd_manifest
  content_type           = "application/x-yaml"
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
}

resource "aws_s3_object" "root_app" {
  bucket                 = aws_s3_bucket.bootstrap.id
  key                    = "${local.prefix}/root-app.yaml"
  content                = local.root_app_manifest
  content_type           = "application/x-yaml"
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
}

resource "aws_s3_object" "valkey" {
  count = var.enable_valkey ? 1 : 0

  bucket                 = aws_s3_bucket.bootstrap.id
  key                    = "${local.prefix}/valkey.yaml"
  content                = local.valkey_manifest
  content_type           = "application/x-yaml"
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
}

resource "aws_s3_object" "traefik" {
  count = var.enable_traefik_host_port ? 1 : 0

  bucket                 = aws_s3_bucket.bootstrap.id
  key                    = "${local.prefix}/traefik.yaml"
  content                = local.traefik_manifest
  content_type           = "application/x-yaml"
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn
}

# ---------------------------------------------------------------------------
# Server permissions to read the bootstrap objects and the Git credential
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "server_bootstrap" {
  statement {
    sid       = "ReadBootstrapManifests"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.bootstrap.arn}/${local.prefix}/*"]
  }

  statement {
    sid       = "DecryptBootstrapAndSecret"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn, var.secrets_kms_key_arn]
  }

  statement {
    sid       = "ReadGitCredential"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [var.git_credentials_secret_arn]
  }

  # Publishing the server's join token to Parameter Store (SecureString, secrets key).
  dynamic "statement" {
    for_each = var.join_token_secret_arn != "" ? [1] : []
    content {
      sid       = "PublishJoinToken"
      effect    = "Allow"
      actions   = ["ssm:PutParameter"]
      resources = [var.join_token_secret_arn]
    }
  }

  dynamic "statement" {
    for_each = var.join_token_secret_arn != "" ? [1] : []
    content {
      sid       = "EncryptJoinToken"
      effect    = "Allow"
      actions   = ["kms:Encrypt", "kms:GenerateDataKey"]
      resources = [var.secrets_kms_key_arn]
    }
  }

  dynamic "statement" {
    for_each = var.enable_valkey ? [1] : []
    content {
      sid       = "ValkeyPasswordObject"
      effect    = "Allow"
      actions   = ["s3:GetObject", "s3:PutObject"]
      resources = ["arn:aws:s3:::${var.valkey_env_bucket}/services/valkey/*"]
    }
  }

  dynamic "statement" {
    for_each = var.enable_valkey ? [1] : []
    content {
      sid       = "ValkeyPasswordKey"
      effect    = "Allow"
      actions   = ["kms:GenerateDataKey"]
      resources = [var.kms_key_arn]
    }
  }
}

resource "aws_iam_role_policy" "server_bootstrap" {
  name   = "k3s-bootstrap"
  role   = var.server_role_name
  policy = data.aws_iam_policy_document.server_bootstrap.json
}

# ---------------------------------------------------------------------------
# SSM Run Command association: applies the bootstrap on the server
# ---------------------------------------------------------------------------

resource "aws_ssm_document" "apply" {
  name            = "${local.name_prefix}-k3s-bootstrap-apply"
  document_type   = "Command"
  document_format = "YAML"

  content = yamlencode({
    schemaVersion = "2.2"
    description   = "Apply the Argo CD bootstrap manifests on the k3s server"
    parameters = {
      ManifestsHash = { type = "String", default = "", description = "Changes when a manifest changes, so the association runs again." }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "apply"
      inputs = {
        timeoutSeconds = "900"
        runCommand     = split("\n", local.apply_script)
      }
    }]
  })

  tags = local.base_tags
}

resource "aws_ssm_association" "apply" {
  name                        = aws_ssm_document.apply.name
  association_name            = "${local.name_prefix}-k3s-bootstrap"
  apply_only_at_cron_interval = false

  # NodeGroup is set by the node module and not overridable by callers; the shared
  # Component tag is ("k3s" in the k3s root), so it must not be used to target.
  targets {
    key    = "tag:NodeGroup"
    values = ["${local.name_prefix}-k3s-server"]
  }

  # Re-apply when the server is replaced or the manifests change.
  parameters = {
    ManifestsHash = sha256(join("", [local.argocd_manifest, local.root_app_manifest, local.valkey_manifest, local.traefik_manifest, local.apply_script]))
  }

  depends_on = [
    aws_s3_object.argocd,
    aws_s3_object.root_app,
    aws_s3_object.valkey,
    aws_s3_object.traefik,
    aws_iam_role_policy.server_bootstrap,
  ]
}

# ---------------------------------------------------------------------------
# IRSA roles for platform add-ons
# ---------------------------------------------------------------------------

module "addon_role" {
  source   = "../iam-service-account-role"
  for_each = var.addon_roles

  org          = var.org
  env          = var.env
  region_short = var.region_short

  service_name = each.value.service_account
  namespace    = each.value.namespace

  oidc_issuer_url          = var.oidc_issuer_url
  oidc_provider_arn        = var.oidc_provider_arn
  permissions_boundary_arn = var.permissions_boundary_arn
  attach_inline_policy     = true
  inline_policy_json       = each.value.policy_json

  tags = local.base_tags
}

resource "aws_ssm_parameter" "addon_roles" {
  for_each = module.addon_role

  name        = "/platform/tf/${var.env}/${var.region}/k3s-bootstrap/addon_role_arn/${each.key}"
  type        = "String"
  value       = each.value.role_arn
  description = "IRSA role ARN for ${each.key}; referenced by the add-on's ServiceAccount in the GitOps repository"
  tags        = local.base_tags
}
