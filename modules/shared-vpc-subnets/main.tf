data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "shared-vpc-subnets"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

resource "aws_subnet" "app" {
  count = length(var.app_subnet_cidrs)

  vpc_id                  = var.vpc_id
  cidr_block              = var.app_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-subnet-private-app-${count.index}"
    Tier = "private-app"
  })
}

resource "aws_subnet" "k8s" {
  count = length(var.k8s_subnet_cidrs)

  vpc_id                  = var.vpc_id
  cidr_block              = var.k8s_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.base_tags, {
    Name = "${local.name_prefix}-subnet-private-k8s-${count.index}"
    Tier = "private-k8s"
  })
}

resource "aws_route_table" "private" {
  vpc_id = var.vpc_id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = var.nat_gateway_id
  }

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-rtb-private" })
}

resource "aws_route_table_association" "app" {
  count = length(aws_subnet.app)

  subnet_id      = aws_subnet.app[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "k8s" {
  count = length(aws_subnet.k8s)

  subnet_id      = aws_subnet.k8s[count.index].id
  route_table_id = aws_route_table.private.id
}

# Image layers and etcd snapshots reach S3 over the gateway endpoint, not NAT.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = var.vpc_id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-vpce-s3" })
}
