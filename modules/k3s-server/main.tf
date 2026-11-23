# -----------------------------------------------------------------------------
# modules/k3s-server/main.tf  (PRD s9)
# ec2-single-node + etcd snapshot bucket + self-hosted OIDC issuer.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  account_id  = data.aws_caller_identity.current.account_id
  partition   = data.aws_partition.current.partition

  oidc_issuer_url = "https://${aws_cloudfront_distribution.oidc.domain_name}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "k3s-server"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  tls_sans = distinct(concat([var.fixed_private_ip, var.private_dns_name], var.additional_tls_sans))
}

# ---------------------------------------------------------------------------
# etcd snapshot bucket: versioned, SSE-KMS, TLS-only, 7-day lifecycle floor
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "snapshots" {
  bucket        = var.etcd_snapshot_bucket_name
  force_destroy = false

  tags = merge(local.base_tags, { Name = var.etcd_snapshot_bucket_name })
}

resource "aws_s3_bucket_versioning" "snapshots" {
  bucket = aws_s3_bucket.snapshots.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "snapshots" {
  bucket = aws_s3_bucket.snapshots.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "snapshots" {
  bucket = aws_s3_bucket.snapshots.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "snapshots" {
  bucket = aws_s3_bucket.snapshots.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "snapshots" {
  bucket = aws_s3_bucket.snapshots.id

  rule {
    id     = "expire-noncurrent"
    status = "Enabled"

    filter {}

    # k3s prunes by retention; this removes the delete-marker leftovers.
    noncurrent_version_expiration {
      noncurrent_days = 7
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "snapshots_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.snapshots.arn, "${aws_s3_bucket.snapshots.arn}/*"]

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

resource "aws_s3_bucket_policy" "snapshots" {
  bucket = aws_s3_bucket.snapshots.id
  policy = data.aws_iam_policy_document.snapshots_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.snapshots]
}

# ---------------------------------------------------------------------------
# OIDC issuer: private bucket served through CloudFront (origin access control).
# Only public-by-design documents live here: discovery document and JWKS.
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "oidc" {
  bucket        = var.oidc_bucket_name
  force_destroy = false

  tags = merge(local.base_tags, { Name = var.oidc_bucket_name })
}

resource "aws_s3_bucket_versioning" "oidc" {
  bucket = aws_s3_bucket.oidc.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "oidc" {
  bucket = aws_s3_bucket.oidc.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "oidc" {
  bucket = aws_s3_bucket.oidc.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "oidc" {
  bucket = aws_s3_bucket.oidc.id

  # SSE-S3: CloudFront reads these objects, and the content is public by design.
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_cloudfront_origin_access_control" "oidc" {
  name                              = "${local.name_prefix}-k3s-oidc"
  description                       = "Read access to the k3s OIDC bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "oidc" {
  enabled         = true
  comment         = "${local.name_prefix} k3s OIDC issuer"
  price_class     = "PriceClass_100"
  is_ipv6_enabled = true
  http_version    = "http2"

  origin {
    domain_name              = aws_s3_bucket.oidc.bucket_regional_domain_name
    origin_id                = "oidc"
    origin_access_control_id = aws_cloudfront_origin_access_control.oidc.id
  }

  default_cache_behavior {
    target_origin_id       = "oidc"
    viewer_protocol_policy = "https-only"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    # Managed CachingDisabled: JWKS rotation must be visible immediately.
    cache_policy_id = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-k3s-oidc" })
}

data "aws_iam_policy_document" "oidc_bucket" {
  statement {
    sid       = "AllowCloudFrontRead"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.oidc.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.oidc.arn]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.oidc.arn, "${aws_s3_bucket.oidc.arn}/*"]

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

resource "aws_s3_bucket_policy" "oidc" {
  bucket = aws_s3_bucket.oidc.id
  policy = data.aws_iam_policy_document.oidc_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.oidc]
}

resource "aws_s3_object" "discovery" {
  bucket       = aws_s3_bucket.oidc.id
  key          = ".well-known/openid-configuration"
  content_type = "application/json"

  content = jsonencode({
    issuer                                = local.oidc_issuer_url
    jwks_uri                              = "${local.oidc_issuer_url}/keys.json"
    authorization_endpoint                = "urn:kubernetes:programmatic_authorization"
    response_types_supported              = ["id_token"]
    subject_types_supported               = ["public"]
    id_token_signing_alg_values_supported = ["RS256"]
    claims_supported                      = ["sub", "iss"]
  })
}

resource "aws_iam_openid_connect_provider" "cluster" {
  url            = local.oidc_issuer_url
  client_id_list = ["sts.amazonaws.com"]

  # IAM fetches the discovery document when the provider is created, so the
  # distribution must be deployed and the document readable first.
  depends_on = [
    aws_cloudfront_distribution.oidc,
    aws_s3_bucket_policy.oidc,
    aws_s3_object.discovery,
  ]

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-k3s-oidc" })
}

# ---------------------------------------------------------------------------
# Server instance
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "server" {
  statement {
    sid    = "EtcdSnapshots"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:DeleteObject",
      "s3:ListBucket",
      "s3:GetBucketLocation",
    ]
    resources = [aws_s3_bucket.snapshots.arn, "${aws_s3_bucket.snapshots.arn}/*"]
  }

  statement {
    sid       = "SnapshotKey"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt", "kms:DescribeKey"]
    resources = [var.kms_key_arn]
  }

  statement {
    sid       = "JoinTokenKey"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt", "kms:DescribeKey"]
    resources = [var.secrets_kms_key_arn]
  }

  statement {
    sid       = "JoinToken"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue", "secretsmanager:DescribeSecret"]
    resources = [var.join_token_secret_arn]
  }

  statement {
    sid       = "PublishJwks"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.oidc.arn}/keys.json"]
  }

  statement {
    sid       = "PullImages"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PullFromRegionalRegistry"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchImportUpstreamImage",
      "ecr:CreateRepository",
    ]
    resources = ["arn:${local.partition}:ecr:${var.region}:${local.account_id}:repository/*"]
  }
}

module "node" {
  source = "../ec2-single-node"

  org          = var.org
  env          = var.env
  region       = var.region
  region_short = var.region_short
  component    = "k3s-server"

  ami_id             = var.ami_id
  instance_type      = var.instance_type
  subnet_id          = var.subnet_id
  fixed_private_ip   = var.fixed_private_ip
  security_group_ids = var.security_group_ids

  permissions_boundary_arn = var.permissions_boundary_arn
  attach_additional_policy = true
  additional_policy_json   = data.aws_iam_policy_document.server.json

  root_volume_size = 30
  data_volume_size = var.data_volume_size
  data_mount_path  = "/var/lib/rancher"
  kms_key_arn      = var.kms_key_arn

  user_data = templatefile("${path.module}/templates/server.sh.tpl", {
    region                      = var.region
    fixed_ip                    = var.fixed_private_ip
    join_token_secret_arn       = var.join_token_secret_arn
    psa_namespaces              = join(", ", [for n in var.psa_exempt_namespaces : "\"${n}\""])
    tls_sans                    = join(", ", [for s in local.tls_sans : "\"${s}\""])
    pod_cidr                    = var.pod_cidr
    service_cidr                = var.service_cidr
    oidc_issuer_url             = local.oidc_issuer_url
    oidc_bucket                 = aws_s3_bucket.oidc.id
    snapshot_bucket             = aws_s3_bucket.snapshots.id
    snapshot_retention          = var.etcd_snapshot_retention
    cluster_name                = var.cluster_name
    k3s_version                 = var.k3s_version
    ecr_credential_provider_url = var.ecr_credential_provider_url == null ? "" : var.ecr_credential_provider_url
  })

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# Publish for downstream layers (k3s-agents, k3s-bootstrap, ecs, observability)
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "published" {
  for_each = {
    server_ip                = var.fixed_private_ip
    server_role_name         = module.node.instance_role_name
    server_asg_name          = module.node.asg_name
    oidc_issuer_url          = local.oidc_issuer_url
    oidc_provider_arn        = aws_iam_openid_connect_provider.cluster.arn
    etcd_snapshot_bucket     = aws_s3_bucket.snapshots.id
    join_token_secret_arn    = var.join_token_secret_arn
    cluster_name             = var.cluster_name
    server_availability_zone = module.node.availability_zone
  }

  name        = "/platform/tf/${var.env}/${var.region}/k3s/${each.key}"
  type        = "String"
  value       = each.value
  description = "k3s ${each.key} for ${local.name_prefix}"
  tags        = local.base_tags
}
