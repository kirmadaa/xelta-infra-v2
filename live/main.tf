locals {
  supported_regions = ["ap-south-1", "eu-central-1", "eu-west-3", "us-east-1", "us-east-2"]
  region_short      = { "ap-south-1" = "aps1", "eu-central-1" = "euc1", "eu-west-3" = "euw3", "us-east-1" = "use1", "us-east-2" = "use2" }

  ssm_prefix = coalesce(var.ssm_parameter_prefix, "/${var.project}/${var.environment}")

  enabled = { for r in local.supported_regions : r => try(var.regions[r].enabled, false) }

  ecs_schedule = {
    enabled         = var.schedule.enabled
    timezone        = var.schedule.timezone
    scale_down_cron = var.schedule.ecs_scale_down_cron
    scale_up_cron   = var.schedule.ecs_scale_up_cron
  }
  k3s_schedule = {
    enabled         = var.schedule.enabled
    timezone        = var.schedule.timezone
    scale_down_cron = var.schedule.asg_scale_down_cron
    scale_up_cron   = var.schedule.asg_scale_up_cron
  }

  # Effective per-region config = env-wide values + that region's overrides (nulls ignored).
  cfg = {
    for r in local.supported_regions : r => {
      name     = "${var.project}-${var.environment}-${local.region_short[r]}"
      vpc_cidr = try(var.regions[r].vpc_cidr, "10.0.0.0/16")
      az_count = try(var.regions[r].az_count, 2)
      nat_mode = coalesce(try(var.regions[r].nat_mode, null), var.network.nat_mode)
      cert     = try(var.regions[r].certificate_arn, null)

      ecs = merge(var.ecs, {
        alb_deletion_protection = coalesce(try(var.regions[r].alb_deletion_protection, null), var.ecs.alb_deletion_protection)
      })

      k3s = merge(var.k3s, {
        for k, v in try(var.regions[r].k3s, {}) : k => v if v != null
      })

      ecs_services = {
        for svc, base in var.ecs_services : svc => merge(
          base,
          { for k, v in try(var.regions[r].ecs_services[svc], {}) : k => v if v != null && k != "environment" },
          { environment = merge(base.environment, coalesce(try(var.regions[r].ecs_services[svc].environment, null), {})) },
        )
      }
    }
  }
}

# ------------------------------------------------------------------ Mumbai
module "ap_south_1" {
  source    = "../modules/region"
  count     = local.enabled["ap-south-1"] ? 1 : 0
  providers = { aws = aws.ap_south_1 }

  name                 = local.cfg["ap-south-1"].name
  region               = "ap-south-1"
  vpc_cidr             = local.cfg["ap-south-1"].vpc_cidr
  az_count             = local.cfg["ap-south-1"].az_count
  nat_mode             = local.cfg["ap-south-1"].nat_mode
  enable_s3_endpoint   = var.network.enable_s3_endpoint
  flow_logs            = var.network.flow_logs
  certificate_arn      = local.cfg["ap-south-1"].cert
  ssm_parameter_prefix = local.ssm_prefix
  ecs_schedule         = local.ecs_schedule
  k3s_schedule         = local.k3s_schedule
  ecs                  = local.cfg["ap-south-1"].ecs
  ecr                  = var.ecr
  ecs_services         = local.cfg["ap-south-1"].ecs_services
  k3s                  = local.cfg["ap-south-1"].k3s
  gateway_routes       = var.gateway_routes
}

# ------------------------------------------------------------------ Frankfurt (being retired; kept so its resources can be destroyed)
module "eu_central_1" {
  source    = "../modules/region"
  count     = local.enabled["eu-central-1"] ? 1 : 0
  providers = { aws = aws.eu_central_1 }

  name                 = local.cfg["eu-central-1"].name
  region               = "eu-central-1"
  vpc_cidr             = local.cfg["eu-central-1"].vpc_cidr
  az_count             = local.cfg["eu-central-1"].az_count
  nat_mode             = local.cfg["eu-central-1"].nat_mode
  enable_s3_endpoint   = var.network.enable_s3_endpoint
  flow_logs            = var.network.flow_logs
  certificate_arn      = local.cfg["eu-central-1"].cert
  ssm_parameter_prefix = local.ssm_prefix
  ecs_schedule         = local.ecs_schedule
  k3s_schedule         = local.k3s_schedule
  ecs                  = local.cfg["eu-central-1"].ecs
  ecr                  = var.ecr
  ecs_services         = local.cfg["eu-central-1"].ecs_services
  k3s                  = local.cfg["eu-central-1"].k3s
  gateway_routes       = var.gateway_routes
}

# ------------------------------------------------------------------ Paris
module "eu_west_3" {
  source    = "../modules/region"
  count     = local.enabled["eu-west-3"] ? 1 : 0
  providers = { aws = aws.eu_west_3 }

  name                 = local.cfg["eu-west-3"].name
  region               = "eu-west-3"
  vpc_cidr             = local.cfg["eu-west-3"].vpc_cidr
  az_count             = local.cfg["eu-west-3"].az_count
  nat_mode             = local.cfg["eu-west-3"].nat_mode
  enable_s3_endpoint   = var.network.enable_s3_endpoint
  flow_logs            = var.network.flow_logs
  certificate_arn      = local.cfg["eu-west-3"].cert
  ssm_parameter_prefix = local.ssm_prefix
  ecs_schedule         = local.ecs_schedule
  k3s_schedule         = local.k3s_schedule
  ecs                  = local.cfg["eu-west-3"].ecs
  ecr                  = var.ecr
  ecs_services         = local.cfg["eu-west-3"].ecs_services
  k3s                  = local.cfg["eu-west-3"].k3s
  gateway_routes       = var.gateway_routes
}

# ------------------------------------------------------------------ N. Virginia (being retired; kept so its resources can be destroyed)
module "us_east_1" {
  source    = "../modules/region"
  count     = local.enabled["us-east-1"] ? 1 : 0
  providers = { aws = aws.us_east_1 }

  name                 = local.cfg["us-east-1"].name
  region               = "us-east-1"
  vpc_cidr             = local.cfg["us-east-1"].vpc_cidr
  az_count             = local.cfg["us-east-1"].az_count
  nat_mode             = local.cfg["us-east-1"].nat_mode
  enable_s3_endpoint   = var.network.enable_s3_endpoint
  flow_logs            = var.network.flow_logs
  certificate_arn      = local.cfg["us-east-1"].cert
  ssm_parameter_prefix = local.ssm_prefix
  ecs_schedule         = local.ecs_schedule
  k3s_schedule         = local.k3s_schedule
  ecs                  = local.cfg["us-east-1"].ecs
  ecr                  = var.ecr
  ecs_services         = local.cfg["us-east-1"].ecs_services
  k3s                  = local.cfg["us-east-1"].k3s
  gateway_routes       = var.gateway_routes
}

# ------------------------------------------------------------------ Ohio
module "us_east_2" {
  source    = "../modules/region"
  count     = local.enabled["us-east-2"] ? 1 : 0
  providers = { aws = aws.us_east_2 }

  name                 = local.cfg["us-east-2"].name
  region               = "us-east-2"
  vpc_cidr             = local.cfg["us-east-2"].vpc_cidr
  az_count             = local.cfg["us-east-2"].az_count
  nat_mode             = local.cfg["us-east-2"].nat_mode
  enable_s3_endpoint   = var.network.enable_s3_endpoint
  flow_logs            = var.network.flow_logs
  certificate_arn      = local.cfg["us-east-2"].cert
  ssm_parameter_prefix = local.ssm_prefix
  ecs_schedule         = local.ecs_schedule
  k3s_schedule         = local.k3s_schedule
  ecs                  = local.cfg["us-east-2"].ecs
  ecr                  = var.ecr
  ecs_services         = local.cfg["us-east-2"].ecs_services
  k3s                  = local.cfg["us-east-2"].k3s
  gateway_routes       = var.gateway_routes
}
