# VPC peering: Mumbai <-> each other enabled region (Frankfurt, Paris, N. Virginia, Ohio), plus
# Paris <-> N. Virginia / Ohio, so the prod regions form a full mesh (peering is not transitive).
# Carries the global Valkey replication + Sentinel traffic, and reaches your (manually
# managed) DBs. Security-group rules on the DB side are yours to add.

locals {
  peer_fra     = var.vpc_peering.enabled && local.enabled["ap-south-1"] && local.enabled["eu-central-1"]
  peer_par     = var.vpc_peering.enabled && local.enabled["ap-south-1"] && local.enabled["eu-west-3"]
  peer_iad     = var.vpc_peering.enabled && local.enabled["ap-south-1"] && local.enabled["us-east-1"]
  peer_par_iad = var.vpc_peering.enabled && local.enabled["eu-west-3"] && local.enabled["us-east-1"]
  peer_cmh     = var.vpc_peering.enabled && local.enabled["ap-south-1"] && local.enabled["us-east-2"]
  peer_par_cmh = var.vpc_peering.enabled && local.enabled["eu-west-3"] && local.enabled["us-east-2"]
}

# ------------------------------------------------------------------ Mumbai <-> Frankfurt
resource "aws_vpc_peering_connection" "aps1_euc1" {
  provider    = aws.ap_south_1
  count       = local.peer_fra ? 1 : 0
  vpc_id      = module.ap_south_1[0].vpc_id
  peer_vpc_id = module.eu_central_1[0].vpc_id
  peer_region = "eu-central-1"
  auto_accept = false
  tags        = { Name = "${var.project}-${var.environment}-aps1-euc1" }
}

resource "aws_vpc_peering_connection_accepter" "aps1_euc1" {
  provider                  = aws.eu_central_1
  count                     = local.peer_fra ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_euc1[0].id
  auto_accept               = true
  tags                      = { Name = "${var.project}-${var.environment}-aps1-euc1" }
}

resource "aws_route" "aps1_to_euc1" {
  provider                  = aws.ap_south_1
  count                     = local.peer_fra ? length(module.ap_south_1[0].route_table_ids) : 0
  route_table_id            = module.ap_south_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.eu_central_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_euc1[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_euc1]
}

resource "aws_route" "euc1_to_aps1" {
  provider                  = aws.eu_central_1
  count                     = local.peer_fra ? length(module.eu_central_1[0].route_table_ids) : 0
  route_table_id            = module.eu_central_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.ap_south_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_euc1[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_euc1]
}

# ------------------------------------------------------------------ Mumbai <-> Paris
resource "aws_vpc_peering_connection" "aps1_euw3" {
  provider    = aws.ap_south_1
  count       = local.peer_par ? 1 : 0
  vpc_id      = module.ap_south_1[0].vpc_id
  peer_vpc_id = module.eu_west_3[0].vpc_id
  peer_region = "eu-west-3"
  auto_accept = false
  tags        = { Name = "${var.project}-${var.environment}-aps1-euw3" }
}

resource "aws_vpc_peering_connection_accepter" "aps1_euw3" {
  provider                  = aws.eu_west_3
  count                     = local.peer_par ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_euw3[0].id
  auto_accept               = true
  tags                      = { Name = "${var.project}-${var.environment}-aps1-euw3" }
}

resource "aws_route" "aps1_to_euw3" {
  provider                  = aws.ap_south_1
  count                     = local.peer_par ? length(module.ap_south_1[0].route_table_ids) : 0
  route_table_id            = module.ap_south_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.eu_west_3[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_euw3[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_euw3]
}

resource "aws_route" "euw3_to_aps1" {
  provider                  = aws.eu_west_3
  count                     = local.peer_par ? length(module.eu_west_3[0].route_table_ids) : 0
  route_table_id            = module.eu_west_3[0].route_table_ids[count.index]
  destination_cidr_block    = module.ap_south_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_euw3[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_euw3]
}

# ------------------------------------------------------------------ Mumbai <-> N. Virginia
resource "aws_vpc_peering_connection" "aps1_use1" {
  provider    = aws.ap_south_1
  count       = local.peer_iad ? 1 : 0
  vpc_id      = module.ap_south_1[0].vpc_id
  peer_vpc_id = module.us_east_1[0].vpc_id
  peer_region = "us-east-1"
  auto_accept = false
  tags        = { Name = "${var.project}-${var.environment}-aps1-use1" }
}

resource "aws_vpc_peering_connection_accepter" "aps1_use1" {
  provider                  = aws.us_east_1
  count                     = local.peer_iad ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_use1[0].id
  auto_accept               = true
  tags                      = { Name = "${var.project}-${var.environment}-aps1-use1" }
}

resource "aws_route" "aps1_to_use1" {
  provider                  = aws.ap_south_1
  count                     = local.peer_iad ? length(module.ap_south_1[0].route_table_ids) : 0
  route_table_id            = module.ap_south_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.us_east_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_use1[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_use1]
}

resource "aws_route" "use1_to_aps1" {
  provider                  = aws.us_east_1
  count                     = local.peer_iad ? length(module.us_east_1[0].route_table_ids) : 0
  route_table_id            = module.us_east_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.ap_south_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_use1[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_use1]
}

# ------------------------------------------------------------------ Paris <-> N. Virginia
resource "aws_vpc_peering_connection" "euw3_use1" {
  provider    = aws.eu_west_3
  count       = local.peer_par_iad ? 1 : 0
  vpc_id      = module.eu_west_3[0].vpc_id
  peer_vpc_id = module.us_east_1[0].vpc_id
  peer_region = "us-east-1"
  auto_accept = false
  tags        = { Name = "${var.project}-${var.environment}-euw3-use1" }
}

resource "aws_vpc_peering_connection_accepter" "euw3_use1" {
  provider                  = aws.us_east_1
  count                     = local.peer_par_iad ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.euw3_use1[0].id
  auto_accept               = true
  tags                      = { Name = "${var.project}-${var.environment}-euw3-use1" }
}

resource "aws_route" "euw3_to_use1" {
  provider                  = aws.eu_west_3
  count                     = local.peer_par_iad ? length(module.eu_west_3[0].route_table_ids) : 0
  route_table_id            = module.eu_west_3[0].route_table_ids[count.index]
  destination_cidr_block    = module.us_east_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.euw3_use1[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.euw3_use1]
}

resource "aws_route" "use1_to_euw3" {
  provider                  = aws.us_east_1
  count                     = local.peer_par_iad ? length(module.us_east_1[0].route_table_ids) : 0
  route_table_id            = module.us_east_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.eu_west_3[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.euw3_use1[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.euw3_use1]
}

# ------------------------------------------------------------------ Mumbai <-> Ohio
resource "aws_vpc_peering_connection" "aps1_use2" {
  provider    = aws.ap_south_1
  count       = local.peer_cmh ? 1 : 0
  vpc_id      = module.ap_south_1[0].vpc_id
  peer_vpc_id = module.us_east_2[0].vpc_id
  peer_region = "us-east-2"
  auto_accept = false
  tags        = { Name = "${var.project}-${var.environment}-aps1-use2" }
}

resource "aws_vpc_peering_connection_accepter" "aps1_use2" {
  provider                  = aws.us_east_2
  count                     = local.peer_cmh ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_use2[0].id
  auto_accept               = true
  tags                      = { Name = "${var.project}-${var.environment}-aps1-use2" }
}

resource "aws_route" "aps1_to_use2" {
  provider                  = aws.ap_south_1
  count                     = local.peer_cmh ? length(module.ap_south_1[0].route_table_ids) : 0
  route_table_id            = module.ap_south_1[0].route_table_ids[count.index]
  destination_cidr_block    = module.us_east_2[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_use2[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_use2]
}

resource "aws_route" "use2_to_aps1" {
  provider                  = aws.us_east_2
  count                     = local.peer_cmh ? length(module.us_east_2[0].route_table_ids) : 0
  route_table_id            = module.us_east_2[0].route_table_ids[count.index]
  destination_cidr_block    = module.ap_south_1[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.aps1_use2[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.aps1_use2]
}

# ------------------------------------------------------------------ Paris <-> Ohio
resource "aws_vpc_peering_connection" "euw3_use2" {
  provider    = aws.eu_west_3
  count       = local.peer_par_cmh ? 1 : 0
  vpc_id      = module.eu_west_3[0].vpc_id
  peer_vpc_id = module.us_east_2[0].vpc_id
  peer_region = "us-east-2"
  auto_accept = false
  tags        = { Name = "${var.project}-${var.environment}-euw3-use2" }
}

resource "aws_vpc_peering_connection_accepter" "euw3_use2" {
  provider                  = aws.us_east_2
  count                     = local.peer_par_cmh ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.euw3_use2[0].id
  auto_accept               = true
  tags                      = { Name = "${var.project}-${var.environment}-euw3-use2" }
}

resource "aws_route" "euw3_to_use2" {
  provider                  = aws.eu_west_3
  count                     = local.peer_par_cmh ? length(module.eu_west_3[0].route_table_ids) : 0
  route_table_id            = module.eu_west_3[0].route_table_ids[count.index]
  destination_cidr_block    = module.us_east_2[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.euw3_use2[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.euw3_use2]
}

resource "aws_route" "use2_to_euw3" {
  provider                  = aws.us_east_2
  count                     = local.peer_par_cmh ? length(module.us_east_2[0].route_table_ids) : 0
  route_table_id            = module.us_east_2[0].route_table_ids[count.index]
  destination_cidr_block    = module.eu_west_3[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.euw3_use2[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.euw3_use2]
}
