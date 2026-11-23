# -----------------------------------------------------------------------------
# modules/vpc-peering/main.tf
# One inter-region VPC peering connection with routes on both sides.
# Callers pass two provider configurations: aws.requester and aws.accepter.
# -----------------------------------------------------------------------------

locals {
  name = "${var.org}-${var.env}-${var.requester_region_short}-to-${var.accepter_region_short}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Component   = "vpc-peering"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

resource "aws_vpc_peering_connection" "this" {
  provider = aws.requester

  vpc_id      = var.requester_vpc_id
  peer_vpc_id = var.accepter_vpc_id
  peer_region = var.accepter_region
  auto_accept = false

  tags = merge(local.base_tags, {
    Name   = "${local.name}-peering"
    Region = var.requester_region
    Side   = "requester"
  })
}

resource "aws_vpc_peering_connection_accepter" "this" {
  provider = aws.accepter

  vpc_peering_connection_id = aws_vpc_peering_connection.this.id
  auto_accept               = true

  tags = merge(local.base_tags, {
    Name   = "${local.name}-peering"
    Region = var.accepter_region
    Side   = "accepter"
  })
}

# Private DNS names resolve across the peering link (needed for the
# <region>.platform.internal records used by Kong and the data repository).
resource "aws_vpc_peering_connection_options" "requester" {
  provider = aws.requester

  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.this.id

  requester {
    allow_remote_vpc_dns_resolution = true
  }
}

resource "aws_vpc_peering_connection_options" "accepter" {
  provider = aws.accepter

  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.this.id

  accepter {
    allow_remote_vpc_dns_resolution = true
  }
}

resource "aws_route" "requester_to_accepter" {
  provider = aws.requester
  for_each = toset(var.requester_route_table_ids)

  route_table_id            = each.value
  destination_cidr_block    = var.accepter_vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.this.id

  depends_on = [aws_vpc_peering_connection_accepter.this]
}

resource "aws_route" "accepter_to_requester" {
  provider = aws.accepter
  for_each = toset(var.accepter_route_table_ids)

  route_table_id            = each.value
  destination_cidr_block    = var.requester_vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.this.id

  depends_on = [aws_vpc_peering_connection_accepter.this]
}
