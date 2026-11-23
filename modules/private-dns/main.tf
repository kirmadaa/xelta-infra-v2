# -----------------------------------------------------------------------------
# modules/private-dns/main.tf
# One private hosted zone per region, <region>.platform.internal, resolvable
# from every VPC that is listed in associated_vpcs (PRD s15 "Private DNS").
# -----------------------------------------------------------------------------

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  zone_name   = "${var.region}.platform.internal"
  ssm_prefix  = "/platform/tf/${var.env}/${var.region}/private-dns"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "private-dns"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

resource "aws_route53_zone" "this" {
  name    = local.zone_name
  comment = "Private zone for ${local.name_prefix}"

  vpc {
    vpc_id     = var.vpc_id
    vpc_region = var.region
  }

  # Additional associations are managed by aws_route53_zone_association below.
  lifecycle {
    ignore_changes = [vpc]
  }

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-private-zone" })
}

resource "aws_route53_zone_association" "remote" {
  for_each = { for v in var.associated_vpcs : v.vpc_id => v }

  zone_id    = aws_route53_zone.this.zone_id
  vpc_id     = each.value.vpc_id
  vpc_region = each.value.region
}

resource "aws_route53_record" "this" {
  for_each = var.records

  zone_id = aws_route53_zone.this.zone_id
  name    = "${each.key}.${local.zone_name}"
  type    = each.value.type
  ttl     = each.value.ttl
  records = each.value.records
}

resource "aws_ssm_parameter" "zone_id" {
  name        = "${local.ssm_prefix}/zone_id"
  type        = "String"
  value       = aws_route53_zone.this.zone_id
  description = "Private hosted zone ID for ${local.zone_name}"
  tags        = local.base_tags
}
