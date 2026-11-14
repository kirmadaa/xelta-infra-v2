# One full regional stack: VPC + ECS (FE/BE on Fargate) + k3s (everything else).
terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 6.0" }
  }
}

data "aws_caller_identity" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  ecr_registry = "${local.account_id}.dkr.ecr.${var.region}.amazonaws.com"
  tags         = merge(var.tags, { Region = var.region })

  # Resolve images (ECR repo name -> regional URI) and secrets (SSM name -> ARN) per region.
  ecs_services = {
    for name, s in var.ecs_services : name => {
      image = (
        s.image != null ? s.image :
        "${local.ecr_registry}/${var.ecr.repository_prefix}${s.ecr_repository}:${s.image_tag}"
      )
      container_port            = s.container_port
      cpu                       = s.cpu
      memory                    = s.memory
      cpu_architecture          = s.cpu_architecture
      command                   = s.command
      min_count                 = s.min_count
      max_count                 = s.max_count
      on_demand_base            = s.on_demand_base
      on_demand_weight          = s.on_demand_weight
      spot_weight               = s.spot_weight
      cpu_target                = s.cpu_target
      memory_target             = s.memory_target
      scale_in_cooldown         = s.scale_in_cooldown
      scale_out_cooldown        = s.scale_out_cooldown
      health_check_path         = s.health_check_path
      health_check_matcher      = s.health_check_matcher
      health_check_grace_period = s.health_check_grace_period
      host_headers              = s.host_headers
      path_patterns             = s.path_patterns
      listener_priority         = s.listener_priority
      environment               = merge({ AWS_REGION = var.region, DEPLOY_REGION = var.region }, s.environment)
      secret_arns = {
        for env_name, param in s.secrets :
        env_name => "arn:aws:ssm:${var.region}:${local.account_id}:parameter${param}"
      }
      stop_timeout           = s.stop_timeout
      deregistration_delay   = s.deregistration_delay
      enable_execute_command = s.enable_execute_command
      task_role_policy_arns  = s.task_role_policy_arns
      env_file               = s.env_file
    }
  }
}

module "network" {
  source             = "../network"
  name               = var.name
  region             = var.region
  cidr               = var.vpc_cidr
  az_count           = var.az_count
  nat_mode           = var.nat_mode
  enable_s3_endpoint = var.enable_s3_endpoint
  flow_logs          = var.flow_logs
  tags               = local.tags
}

module "ecs" {
  source                  = "../ecs"
  name                    = var.name
  region                  = var.region
  account_id              = local.account_id
  vpc_id                  = module.network.vpc_id
  public_subnet_ids       = module.network.public_subnet_ids
  workload_subnet_ids     = module.network.workload_subnet_ids
  assign_public_ip        = module.network.assign_public_ip
  container_insights      = var.ecs.container_insights
  log_retention_days      = var.ecs.log_retention_days
  alb_ingress_cidrs       = var.ecs.alb_ingress_cidrs
  alb_idle_timeout        = var.ecs.alb_idle_timeout
  alb_deletion_protection = var.ecs.alb_deletion_protection
  ssl_policy              = var.ecs.ssl_policy
  edge                    = var.ecs.edge
  service_discovery_ns    = var.ecs.service_discovery_namespace
  certificate_arn         = var.certificate_arn
  ssm_parameter_prefix    = var.ssm_parameter_prefix
  schedule                = var.ecs_schedule
  services                = local.ecs_services
  tags                    = local.tags
}

module "k3s" {
  source               = "../k3s"
  name                 = var.name
  region               = var.region
  account_id           = local.account_id
  vpc_id               = module.network.vpc_id
  subnet_ids           = module.network.workload_subnet_ids
  server_az            = module.network.azs[0]
  assign_public_ip     = module.network.assign_public_ip
  ssm_parameter_prefix = var.ssm_parameter_prefix
  schedule             = var.k3s_schedule
  config               = var.k3s
  target_group_arns    = module.ecs.kong_target_group_arns
  tags                 = local.tags
}

# ------------------------------------------------------------------ ECS <-> k3s connectivity
# k3s workloads -> FE/BE tasks directly (container ports).
resource "aws_vpc_security_group_ingress_rule" "ecs_from_k3s" {
  for_each                     = toset([for s in local.ecs_services : tostring(s.container_port)])
  security_group_id            = module.ecs.tasks_security_group_id
  referenced_security_group_id = module.k3s.security_group_id
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  ip_protocol                  = "tcp"
  description                  = "from k3s nodes"
}

# FE/BE tasks -> k3s NodePort services.
resource "aws_vpc_security_group_ingress_rule" "k3s_nodeports_from_ecs" {
  security_group_id            = module.k3s.security_group_id
  referenced_security_group_id = module.ecs.tasks_security_group_id
  from_port                    = 30000
  to_port                      = 32767
  ip_protocol                  = "tcp"
  description                  = "NodePorts from ECS tasks"
}

# ALB -> k3s NodePorts (Kong proxy + status in edge mode "kong"; other ALB rules later).
resource "aws_vpc_security_group_ingress_rule" "k3s_nodeports_from_alb" {
  security_group_id            = module.k3s.security_group_id
  referenced_security_group_id = module.ecs.alb_security_group_id
  from_port                    = 30000
  to_port                      = 32767
  ip_protocol                  = "tcp"
  description                  = "NodePorts from ALB"
}
