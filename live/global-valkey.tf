# Global Valkey (k8s/charts/platform): one node per region on the k3s server
# (hostNetwork), primary in Mumbai, replicas in Paris and Ohio, a Sentinel
# per region for automatic failover. Needs, between the regions:
#   - VPC peering (peering.tf, full mesh)
#   - each region resolving the others' server.<name>.k3s.internal
#   - the k3s security groups open on the Valkey + Sentinel ports to the peer VPCs

locals {
  gv_ports = { valkey = var.global_valkey.port, sentinel = var.global_valkey.sentinel_port }

  gv_mods = {
    "ap-south-1" = try(module.ap_south_1[0], null)
    "eu-west-3"  = try(module.eu_west_3[0], null)
    "us-east-1"  = try(module.us_east_1[0], null)
    "us-east-2"  = try(module.us_east_2[0], null)
  }
  # Static (tfvars) so for_each keys are known at plan time; the module outputs are values only.
  gv_regions = [for r in keys(local.gv_mods) : r if local.enabled[r]]
  gv_on      = var.global_valkey.enabled && var.vpc_peering.enabled && length(local.gv_regions) > 1

  # zone of region a <-> VPC of region b, for every a != b
  gv_zone_assoc = local.gv_on ? {
    for p in setproduct(local.gv_regions, local.gv_regions) : "${p[0]}>${p[1]}" => {
      zone_id    = local.gv_mods[p[0]].k3s_zone_id
      vpc_id     = local.gv_mods[p[1]].vpc_id
      vpc_region = p[1]
    } if p[0] != p[1]
  } : {}

  # (region, other region, port): the other regions' VPC CIDRs x {valkey, sentinel}.
  # Flat, with static keys; each region's resource filters its own entries.
  gv_ingress = {
    for p in setproduct(local.gv_regions, local.gv_regions, keys(local.gv_ports)) : "${p[0]}<${p[1]}-${p[2]}" => {
      region = p[0]
      cidr   = local.gv_mods[p[1]].vpc_cidr
      port   = local.gv_ports[p[2]]
      what   = p[2]
      from   = p[1]
    } if local.gv_on && p[0] != p[1]
  }
}

resource "aws_route53_zone_association" "global_valkey" {
  provider   = aws.ap_south_1 # Route 53 is global; same account, so no authorization needed
  for_each   = local.gv_zone_assoc
  zone_id    = each.value.zone_id
  vpc_id     = each.value.vpc_id
  vpc_region = each.value.vpc_region
}

resource "aws_vpc_security_group_ingress_rule" "global_valkey_aps1" {
  provider          = aws.ap_south_1
  for_each          = { for k, v in local.gv_ingress : k => v if v.region == "ap-south-1" }
  security_group_id = module.ap_south_1[0].k3s_security_group_id
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
  description       = "global Valkey ${each.value.what} from ${each.value.from}"
}

resource "aws_vpc_security_group_ingress_rule" "global_valkey_euw3" {
  provider          = aws.eu_west_3
  for_each          = { for k, v in local.gv_ingress : k => v if v.region == "eu-west-3" }
  security_group_id = module.eu_west_3[0].k3s_security_group_id
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
  description       = "global Valkey ${each.value.what} from ${each.value.from}"
}

resource "aws_vpc_security_group_ingress_rule" "global_valkey_use1" {
  provider          = aws.us_east_1
  for_each          = { for k, v in local.gv_ingress : k => v if v.region == "us-east-1" }
  security_group_id = module.us_east_1[0].k3s_security_group_id
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
  description       = "global Valkey ${each.value.what} from ${each.value.from}"
}

resource "aws_vpc_security_group_ingress_rule" "global_valkey_use2" {
  provider          = aws.us_east_2
  for_each          = { for k, v in local.gv_ingress : k => v if v.region == "us-east-2" }
  security_group_id = module.us_east_2[0].k3s_security_group_id
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
  description       = "global Valkey ${each.value.what} from ${each.value.from}"
}
