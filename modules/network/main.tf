# -----------------------------------------------------------------------------
# modules/network/main.tf
# Xelta core network module — VPC, subnets, routing, NAT, S3 endpoint,
# VPC flow logs, and SSM parameter publishing.
# -----------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Locals: derive all computed values in one place
# ---------------------------------------------------------------------------
locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"

  # Base tags applied to every resource; callers may add more via var.tags.
  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "network"
      ManagedBy   = "terraform"
    },
    var.tags
  )

  # cidrsubnet offset bases — each tier gets its own slice of the VPC CIDR.
  # We place tiers non-overlappingly by using distinct netnum offsets.
  # With a /16 VPC:
  #   public  newbits=8 → /24  (netnum 0,1,2 → 10.x.0.0/24, 10.x.1.0/24, 10.x.2.0/24)
  #   app     newbits=6 → /22  (netnum 1,2,3 → 10.x.4.0/22, 10.x.8.0/22, 10.x.12.0/22)
  #   k8s     newbits=6 → /22  (netnum 4,5,6 → 10.x.16.0/22, 10.x.20.0/22, 10.x.24.0/22)
  #   data    newbits=8 → /24  (netnum 32,33,34 → 10.x.32.0/24, 10.x.33.0/24, 10.x.34.0/24)
  # Adjust offsets if the VPC CIDR changes.
  public_subnet_cidrs = [
    for i in range(var.az_count) :
    cidrsubnet(var.vpc_cidr, var.public_subnet_newbits, i)
  ]

  private_app_subnet_cidrs = [
    for i in range(var.az_count) :
    cidrsubnet(var.vpc_cidr, var.private_app_newbits, i + 1)
  ]

  private_k8s_subnet_cidrs = [
    for i in range(var.az_count) :
    cidrsubnet(var.vpc_cidr, var.private_k8s_newbits, i + 4)
  ]

  private_data_subnet_cidrs = [
    for i in range(var.az_count) :
    cidrsubnet(var.vpc_cidr, var.private_data_newbits, i + 32)
  ]
}

# ---------------------------------------------------------------------------
# Data sources
# ---------------------------------------------------------------------------

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# VPC
# ---------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-vpc"
  })
}

# ---------------------------------------------------------------------------
# Subnets — public (/24)
# ---------------------------------------------------------------------------

resource "aws_subnet" "public" {
  count = var.az_count

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.public_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false # No auto-public IPs; ALBs get EIPs explicitly

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-subnet-public-${count.index}"
    Tier = "public"
  })
}

# ---------------------------------------------------------------------------
# Subnets — private-app (/22)
# ---------------------------------------------------------------------------

resource "aws_subnet" "private_app" {
  count = var.az_count

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.private_app_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-subnet-private-app-${count.index}"
    Tier = "private-app"
  })
}

# ---------------------------------------------------------------------------
# Subnets — private-k8s (/22)
# ---------------------------------------------------------------------------

resource "aws_subnet" "private_k8s" {
  count = var.az_count

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.private_k8s_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.base_tags, {
    Name                              = "${local.name_prefix}-subnet-private-k8s-${count.index}"
    Tier                              = "private-k8s"
    "kubernetes.io/role/internal-elb" = "1"
  })
}

# ---------------------------------------------------------------------------
# Subnets — private-data (/24)
# ---------------------------------------------------------------------------

resource "aws_subnet" "private_data" {
  count = var.az_count

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.private_data_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-subnet-private-data-${count.index}"
    Tier = "private-data"
  })
}

# ---------------------------------------------------------------------------
# Default security group: no rules (CIS AWS 5.4). Workloads use explicit groups.
# ---------------------------------------------------------------------------

resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-default-sg-locked"
  })
}

# ---------------------------------------------------------------------------
# Internet Gateway
# ---------------------------------------------------------------------------

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-igw"
  })
}

# ---------------------------------------------------------------------------
# NAT Gateway — single instance in AZ-0 (cost-optimised; HA via peering)
# ---------------------------------------------------------------------------

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-eip-nat"
  })

  depends_on = [aws_internet_gateway.this]
}

resource "aws_nat_gateway" "this" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-nat"
  })

  depends_on = [aws_internet_gateway.this]
}

# ---------------------------------------------------------------------------
# Route Tables
# ---------------------------------------------------------------------------

# -- Public route table (shared by all public subnets) ---------------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-rtb-public"
  })
}

resource "aws_route_table_association" "public" {
  count          = var.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# -- Private-app route table (one, shared; NAT in AZ-0) --------------------

resource "aws_route_table" "private_app" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this.id
  }

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-rtb-private-app"
  })

  # connectivity adds the peering routes with aws_route. Without this, every later
  # apply of this layer would delete them.
  lifecycle {
    ignore_changes = [route]
  }
}

resource "aws_route_table_association" "private_app" {
  count          = var.az_count
  subnet_id      = aws_subnet.private_app[count.index].id
  route_table_id = aws_route_table.private_app.id
}

# -- Private-k8s route table -----------------------------------------------

resource "aws_route_table" "private_k8s" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this.id
  }

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-rtb-private-k8s"
  })

  # connectivity adds the peering routes with aws_route. Without this, every later
  # apply of this layer would delete them.
  lifecycle {
    ignore_changes = [route]
  }
}

resource "aws_route_table_association" "private_k8s" {
  count          = var.az_count
  subnet_id      = aws_subnet.private_k8s[count.index].id
  route_table_id = aws_route_table.private_k8s.id
}

# -- Private-data route table ----------------------------------------------

resource "aws_route_table" "private_data" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this.id
  }

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-rtb-private-data"
  })

  # connectivity adds the peering routes with aws_route. Without this, every later
  # apply of this layer would delete them.
  lifecycle {
    ignore_changes = [route]
  }
}

resource "aws_route_table_association" "private_data" {
  count          = var.az_count
  subnet_id      = aws_subnet.private_data[count.index].id
  route_table_id = aws_route_table.private_data.id
}

# ---------------------------------------------------------------------------
# S3 Gateway VPC Endpoint (free; prevents S3 traffic from hitting NAT)
# ---------------------------------------------------------------------------

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"

  route_table_ids = [
    aws_route_table.private_app.id,
    aws_route_table.private_k8s.id,
    aws_route_table.private_data.id,
  ]

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-vpce-s3"
  })
}

# ---------------------------------------------------------------------------
# VPC Flow Logs → dedicated S3 bucket
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  bucket        = "${local.name_prefix}-network-flow-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = false

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-flow-logs"
  })
}

resource "aws_s3_bucket_versioning" "flow_logs" {
  count  = var.enable_flow_logs ? 1 : 0
  bucket = aws_s3_bucket.flow_logs[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "flow_logs" {
  count  = var.enable_flow_logs ? 1 : 0
  bucket = aws_s3_bucket.flow_logs[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "flow_logs" {
  count  = var.enable_flow_logs ? 1 : 0
  bucket = aws_s3_bucket.flow_logs[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "flow_logs" {
  count  = var.enable_flow_logs ? 1 : 0
  bucket = aws_s3_bucket.flow_logs[0].id

  rule {
    id     = "expire-flow-logs"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }

    expiration {
      days = var.flow_logs_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = var.flow_logs_retention_days
    }
  }
}

resource "aws_s3_bucket_policy" "flow_logs" {
  count  = var.enable_flow_logs ? 1 : 0
  bucket = aws_s3_bucket.flow_logs[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AWSLogDeliveryWrite"
        Effect = "Allow"
        Principal = {
          Service = "delivery.logs.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.flow_logs[0].arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl"      = "bucket-owner-full-control"
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      },
      {
        Sid    = "AWSLogDeliveryAclCheck"
        Effect = "Allow"
        Principal = {
          Service = "delivery.logs.amazonaws.com"
        }
        Action   = "s3:GetBucketAcl"
        Resource = aws_s3_bucket.flow_logs[0].arn
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      },
      {
        Sid    = "DenyNonTLS"
        Effect = "Deny"
        Principal = {
          AWS = "*"
        }
        Action = "s3:*"
        Resource = [
          aws_s3_bucket.flow_logs[0].arn,
          "${aws_s3_bucket.flow_logs[0].arn}/*",
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
    ]
  })
}

resource "aws_flow_log" "this" {
  count = var.enable_flow_logs ? 1 : 0

  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = aws_s3_bucket.flow_logs[0].arn

  destination_options {
    file_format                = "parquet"
    hive_compatible_partitions = true
    per_hour_partition         = true
  }

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-network-flow-log"
  })
}

# ---------------------------------------------------------------------------
# SSM Parameter Store — publish outputs so other layers can discover them
# ---------------------------------------------------------------------------

locals {
  ssm_prefix = "/platform/tf/${var.env}/${var.region}/network"
}

resource "aws_ssm_parameter" "vpc_id" {
  name        = "${local.ssm_prefix}/vpc_id"
  type        = "String"
  value       = aws_vpc.this.id
  description = "VPC ID for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "public_subnet_ids" {
  name        = "${local.ssm_prefix}/public_subnet_ids"
  type        = "StringList"
  value       = join(",", aws_subnet.public[*].id)
  description = "Public subnet IDs for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "private_app_subnet_ids" {
  name        = "${local.ssm_prefix}/private_app_subnet_ids"
  type        = "StringList"
  value       = join(",", aws_subnet.private_app[*].id)
  description = "Private-app subnet IDs for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "private_k8s_subnet_ids" {
  name        = "${local.ssm_prefix}/private_k8s_subnet_ids"
  type        = "StringList"
  value       = join(",", aws_subnet.private_k8s[*].id)
  description = "Private-k8s subnet IDs for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "private_data_subnet_ids" {
  name        = "${local.ssm_prefix}/private_data_subnet_ids"
  type        = "StringList"
  value       = join(",", aws_subnet.private_data[*].id)
  description = "Private-data subnet IDs for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "nat_gateway_id" {
  name        = "${local.ssm_prefix}/nat_gateway_id"
  type        = "String"
  value       = aws_nat_gateway.this.id
  description = "NAT Gateway ID for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "vpc_cidr" {
  name        = "${local.ssm_prefix}/vpc_cidr"
  type        = "String"
  value       = aws_vpc.this.cidr_block
  description = "VPC CIDR block for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "private_app_route_table_id" {
  name        = "${local.ssm_prefix}/private_app_route_table_id"
  type        = "String"
  value       = aws_route_table.private_app.id
  description = "Private-app route table ID for ${local.name_prefix} (used by vpc-peering module)"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "private_k8s_route_table_id" {
  name        = "${local.ssm_prefix}/private_k8s_route_table_id"
  type        = "String"
  value       = aws_route_table.private_k8s.id
  description = "Private-k8s route table ID for ${local.name_prefix} (used by vpc-peering module)"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "private_data_route_table_id" {
  name        = "${local.ssm_prefix}/private_data_route_table_id"
  type        = "String"
  value       = aws_route_table.private_data.id
  description = "Private-data route table ID for ${local.name_prefix} (used by vpc-peering module)"
  tags        = local.base_tags
}
