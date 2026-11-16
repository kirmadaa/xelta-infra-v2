terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 6.0" }
  }
}

locals {
  managed_cert = length(var.acm_domains) > 0
  # Known at plan time (drives counts); the ARN itself comes from local.cert_arn.
  https   = var.certificate_arn != null || (var.managed_https && local.managed_cert)
  gateway = var.edge.mode == "gateway"

  # Services behind the ALB: all of them (mode "alb", one listener rule each), or
  # (mode "gateway") the gateway as the listener's default action, plus the
  # edge.direct_services with their own rules (e.g. the FE). Everything else is
  # reached through Cloud Map.
  direct        = { for k, v in var.services : k => v if contains(var.edge.direct_services, k) }
  alb_services  = local.gateway ? merge({ for k, v in var.services : k => v if k == var.edge.gateway_service }, local.direct) : var.services
  rule_services = local.gateway ? local.direct : var.services

  # ALB -> task ports: traffic port + a separate health-check port if set.
  alb_task_ports = toset(flatten([
    for k, v in local.alb_services : compact([tostring(v.container_port), v.health_check_port == null ? "" : tostring(v.health_check_port)])
  ]))

  env_file_services = { for k, v in var.services : k => v if v.env_file }
  env_bucket_name   = "${var.name}-env-${var.account_id}"
}

# ------------------------------------------------------------------ cluster
resource "aws_ecs_cluster" "this" {
  #checkov:skip=CKV_AWS_65:Container Insights is configurable per environment (on in prod, off in dev/prep for cost)
  name = var.name

  setting {
    name  = "containerInsights"
    value = var.container_insights ? "enabled" : "disabled"
  }

  tags = var.tags
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  # Cluster default (services below set their own strategy explicitly).
  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    base              = 1
    weight            = 1
  }
  default_capacity_provider_strategy {
    capacity_provider = "FARGATE_SPOT"
    weight            = 4
  }
}

resource "aws_cloudwatch_log_group" "service" {
  #checkov:skip=CKV_AWS_158:AWS-managed encryption at rest; a CMK per region is not justified for app logs
  #checkov:skip=CKV_AWS_338:retention is configurable per environment (ecs.log_retention_days)
  for_each          = var.services
  name              = "/ecs/${var.name}/${each.key}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# ------------------------------------------------------------------ IAM
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.name}-ecs-exec"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_ssm" {
  statement {
    sid       = "ReadAppSecrets"
    actions   = ["ssm:GetParameters", "ssm:GetParameter"]
    resources = ["arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.ssm_parameter_prefix}/*"]
  }
}

resource "aws_iam_role_policy" "execution_ssm" {
  name   = "ssm-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_ssm.json
}

data "aws_iam_policy_document" "execution_env_files" {
  count = length(local.env_file_services) > 0 ? 1 : 0
  statement {
    sid       = "ReadEnvFiles"
    actions   = ["s3:GetObject"]
    resources = [for k, _ in local.env_file_services : "${module.env_bucket[0].arn}/${k}.env"]
  }
  statement {
    sid       = "LocateEnvBucket"
    actions   = ["s3:GetBucketLocation"]
    resources = [module.env_bucket[0].arn]
  }
}

resource "aws_iam_role_policy" "execution_env_files" {
  count  = length(local.env_file_services) > 0 ? 1 : 0
  name   = "env-files"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_env_files[0].json
}

# ------------------------------------------------------------------ env files (S3)
# One private bucket per region. Upload <service>.env (KEY=VALUE lines); tasks
# of services with env_file = true load it at start. Values never touch Terraform.
module "env_bucket" {
  source        = "../private-bucket"
  count         = length(local.env_file_services) > 0 ? 1 : 0
  name          = local.env_bucket_name
  force_destroy = true # teardown: delete the bucket with its env files
  tags          = var.tags
}

resource "aws_iam_role" "task" {
  for_each           = var.services
  name               = "${var.name}-${each.key}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "task_extra" {
  for_each = {
    for pair in flatten([
      for svc, cfg in var.services : [
        for arn in cfg.task_role_policy_arns : { key = "${svc}|${arn}", svc = svc, arn = arn }
      ]
    ]) : pair.key => pair
  }
  role       = aws_iam_role.task[each.value.svc].name
  policy_arn = each.value.arn
}

data "aws_iam_policy_document" "task_exec_command" {
  statement {
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "task_exec_command" {
  for_each = { for k, v in var.services : k => v if v.enable_execute_command }
  name     = "ecs-exec"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.task_exec_command.json
}

# ------------------------------------------------------------------ security groups
resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "ALB for ECS services"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-alb" })
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  description       = "HTTP from allowed CIDRs"
  for_each          = toset(var.alb_ingress_cidrs)
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = each.value
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  description       = "HTTPS from allowed CIDRs"
  for_each          = local.https ? toset(var.alb_ingress_cidrs) : toset([])
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = each.value
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "alb_all" {
  description       = "ALB to targets"
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "tasks" {
  name        = "${var.name}-ecs-tasks"
  description = "ECS Fargate tasks"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-ecs-tasks" })
}

resource "aws_vpc_security_group_ingress_rule" "tasks_from_alb" {
  description                  = "Container / health-check port from the ALB"
  for_each                     = local.alb_task_ports
  security_group_id            = aws_security_group.tasks.id
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = tonumber(each.key)
  to_port                      = tonumber(each.key)
  ip_protocol                  = "tcp"
}

# Task -> task (the gateway reaching FE/BE through Cloud Map).
resource "aws_vpc_security_group_ingress_rule" "tasks_from_tasks" {
  description                  = "Container port from other ECS tasks (gateway to services)"
  for_each                     = local.gateway ? toset([for k, v in var.services : tostring(v.container_port) if k != var.edge.gateway_service]) : toset([])
  security_group_id            = aws_security_group.tasks.id
  referenced_security_group_id = aws_security_group.tasks.id
  from_port                    = tonumber(each.key)
  to_port                      = tonumber(each.key)
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "tasks_all" {
  description       = "Tasks to AI APIs, R2, Atlas, ECR (outbound only)"
  security_group_id = aws_security_group.tasks.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ------------------------------------------------------------------ ALB
resource "aws_lb" "this" {
  #checkov:skip=CKV2_AWS_28:Cloudflare WAF sits in front of the ALB (managed outside this repo)
  #checkov:skip=CKV_AWS_91:request logging happens at the Cloudflare edge
  #checkov:skip=CKV_AWS_150:deletion protection is configurable per environment (on in prod)
  name                       = substr(var.name, 0, 32)
  load_balancer_type         = "application"
  internal                   = false
  security_groups            = [aws_security_group.alb.id]
  subnets                    = var.public_subnet_ids
  idle_timeout               = var.alb_idle_timeout
  enable_deletion_protection = var.alb_deletion_protection
  drop_invalid_header_fields = true
  tags                       = var.tags
}

resource "aws_lb_target_group" "service" {
  #checkov:skip=CKV_AWS_378:TLS terminates at the ALB; ALB -> task traffic stays inside the VPC
  for_each             = local.alb_services
  port                 = each.value.container_port
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = var.vpc_id
  deregistration_delay = each.value.deregistration_delay

  health_check {
    port                = each.value.health_check_port == null ? "traffic-port" : tostring(each.value.health_check_port)
    path                = each.value.health_check_path
    matcher             = each.value.health_check_matcher
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = merge(var.tags, { Name = "${var.name}-${each.key}" })

  lifecycle {
    create_before_destroy = true
  }
}

# ------------------------------------------------------------------ TLS certificate (optional, managed)
resource "aws_acm_certificate" "alb" {
  count                     = local.managed_cert ? 1 : 0
  domain_name               = var.acm_domains[0]
  subject_alternative_names = slice(var.acm_domains, 1, length(var.acm_domains))
  validation_method         = "DNS"
  key_algorithm             = "RSA_2048"
  tags                      = merge(var.tags, { Name = "${var.name}-alb" })

  lifecycle {
    create_before_destroy = true
  }
}

# Waits for the DNS validation records (added at Cloudflare) before the listener uses the cert.
resource "aws_acm_certificate_validation" "alb" {
  count           = local.managed_cert && var.managed_https ? 1 : 0
  certificate_arn = aws_acm_certificate.alb[0].arn

  timeouts {
    create = "30m"
  }
}

locals {
  cert_arn = var.certificate_arn != null ? var.certificate_arn : (
    local.managed_cert && var.managed_https ? aws_acm_certificate_validation.alb[0].certificate_arn : null
  )
}

resource "aws_lb_listener" "http" {
  #checkov:skip=CKV_AWS_2:redirects to HTTPS whenever a certificate is configured; HTTP-only only for envs without a cert
  #checkov:skip=CKV_AWS_103:no TLS on this listener; the HTTPS listener enforces a TLS 1.2+ policy
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = local.https ? "redirect" : (local.gateway ? "forward" : "fixed-response")
    target_group_arn = !local.https && local.gateway ? aws_lb_target_group.service[var.edge.gateway_service].arn : null

    dynamic "redirect" {
      for_each = local.https ? [1] : []
      content {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }

    dynamic "fixed_response" {
      for_each = !local.https && !local.gateway ? [1] : []
      content {
        content_type = "text/plain"
        message_body = "not found"
        status_code  = "404"
      }
    }
  }
}

resource "aws_lb_listener" "https" {
  #checkov:skip=CKV_AWS_103:ssl_policy is validated to be a TLS 1.3/1.2 policy (see variables.tf)
  count             = local.https ? 1 : 0
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = var.ssl_policy
  certificate_arn   = local.cert_arn

  default_action {
    type             = local.gateway ? "forward" : "fixed-response"
    target_group_arn = local.gateway ? aws_lb_target_group.service[var.edge.gateway_service].arn : null

    dynamic "fixed_response" {
      for_each = local.gateway ? [] : [1]
      content {
        content_type = "text/plain"
        message_body = "not found"
        status_code  = "404"
      }
    }
  }
}

resource "aws_lb_listener_rule" "service" {
  for_each     = local.rule_services
  listener_arn = local.https ? aws_lb_listener.https[0].arn : aws_lb_listener.http.arn
  priority     = each.value.listener_priority

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.service[each.key].arn
  }

  dynamic "condition" {
    for_each = length(each.value.host_headers) > 0 ? [1] : []
    content {
      host_header {
        values = each.value.host_headers
      }
    }
  }

  dynamic "condition" {
    for_each = length(each.value.path_patterns) > 0 ? [1] : []
    content {
      path_pattern {
        values = each.value.path_patterns
      }
    }
  }
}

# ------------------------------------------------------------------ service discovery (Cloud Map)
# <service>.<namespace> A records with the task IPs; Kong (and anything else in
# the VPC) reaches FE/BE by name, no load balancer in between.
resource "aws_service_discovery_private_dns_namespace" "this" {
  name        = var.service_discovery_ns
  description = "ECS services of ${var.name}"
  vpc         = var.vpc_id
  tags        = var.tags
}

resource "aws_service_discovery_service" "service" {
  for_each = var.services
  name     = each.key

  dns_config {
    namespace_id   = aws_service_discovery_private_dns_namespace.this.id
    routing_policy = "MULTIVALUE"
    dns_records {
      type = "A"
      ttl  = 10
    }
  }

  # No health_check_custom_config: an empty block isn't stored by AWS (perpetual
  # replacement). ECS deregisters stopped tasks itself.

  tags = var.tags
}

# ------------------------------------------------------------------ tasks + services
resource "aws_ecs_task_definition" "service" {
  for_each                 = var.services
  family                   = "${var.name}-${each.key}"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task[each.key].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = each.value.cpu_architecture
  }

  container_definitions = jsonencode([
    merge(
      {
        name         = each.key
        image        = each.value.image
        essential    = true
        stopTimeout  = each.value.stop_timeout
        portMappings = [{ containerPort = each.value.container_port, protocol = "tcp" }]
        environment  = [for k, v in each.value.environment : { name = k, value = v }]
        secrets      = [for k, v in each.value.secret_arns : { name = k, valueFrom = v }]
        environmentFiles = each.value.env_file ? [{
          type  = "s3"
          value = "${module.env_bucket[0].arn}/${each.key}.env"
        }] : []
        logConfiguration = {
          logDriver = "awslogs"
          options = {
            awslogs-group         = aws_cloudwatch_log_group.service[each.key].name
            awslogs-region        = var.region
            awslogs-stream-prefix = each.key
          }
        }
      },
      length(each.value.command) > 0 ? { command = each.value.command } : {}
    )
  ])

  tags = var.tags
}

resource "aws_ecs_service" "service" {
  for_each                           = var.services
  name                               = each.key
  cluster                            = aws_ecs_cluster.this.id
  task_definition                    = aws_ecs_task_definition.service[each.key].arn
  desired_count                      = each.value.min_count
  health_check_grace_period_seconds  = contains(keys(local.alb_services), each.key) ? each.value.health_check_grace_period : null
  enable_execute_command             = each.value.enable_execute_command
  propagate_tags                     = "SERVICE"
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  # First `on_demand_base` tasks always On-Demand, the rest split by weight
  # (default 1:4 => 20% On-Demand / 80% Spot).
  capacity_provider_strategy {
    capacity_provider = "FARGATE"
    base              = each.value.on_demand_base
    weight            = each.value.on_demand_weight
  }
  capacity_provider_strategy {
    capacity_provider = "FARGATE_SPOT"
    base              = 0
    weight            = each.value.spot_weight
  }

  network_configuration {
    subnets          = var.workload_subnet_ids
    security_groups  = concat([aws_security_group.tasks.id], var.extra_task_security_group_ids)
    assign_public_ip = var.assign_public_ip
  }

  dynamic "load_balancer" {
    for_each = contains(keys(local.alb_services), each.key) ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.service[each.key].arn
      container_name   = each.key
      container_port   = each.value.container_port
    }
  }

  service_registries {
    registry_arn = aws_service_discovery_service.service[each.key].arn
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  tags = var.tags

  lifecycle {
    # Autoscaling owns the running count.
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener.http, aws_lb_listener.https, aws_lb_listener_rule.service, aws_ecs_cluster_capacity_providers.this]
}

# ------------------------------------------------------------------ autoscaling
resource "aws_appautoscaling_target" "service" {
  for_each           = var.services
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.this.name}/${aws_ecs_service.service[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = each.value.min_count
  max_capacity       = each.value.max_count
}

resource "aws_appautoscaling_policy" "cpu" {
  for_each           = var.services
  name               = "${each.key}-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.service[each.key].service_namespace
  resource_id        = aws_appautoscaling_target.service[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.service[each.key].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = each.value.cpu_target
    scale_in_cooldown  = each.value.scale_in_cooldown
    scale_out_cooldown = each.value.scale_out_cooldown
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_policy" "memory" {
  for_each           = { for k, v in var.services : k => v if v.memory_target != null }
  name               = "${each.key}-memory"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.service[each.key].service_namespace
  resource_id        = aws_appautoscaling_target.service[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.service[each.key].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = each.value.memory_target
    scale_in_cooldown  = each.value.scale_in_cooldown
    scale_out_cooldown = each.value.scale_out_cooldown
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageMemoryUtilization"
    }
  }
}

# Optional off-hours schedule (dev/prep): scale to 0 at night, back in the morning.
resource "aws_appautoscaling_scheduled_action" "down" {
  for_each           = var.schedule.enabled ? var.services : {}
  name               = "${each.key}-off-hours-down"
  service_namespace  = aws_appautoscaling_target.service[each.key].service_namespace
  resource_id        = aws_appautoscaling_target.service[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.service[each.key].scalable_dimension
  schedule           = var.schedule.scale_down_cron
  timezone           = var.schedule.timezone

  scalable_target_action {
    min_capacity = 0
    max_capacity = 0
  }
}

resource "aws_appautoscaling_scheduled_action" "up" {
  for_each           = var.schedule.enabled ? var.services : {}
  name               = "${each.key}-off-hours-up"
  service_namespace  = aws_appautoscaling_target.service[each.key].service_namespace
  resource_id        = aws_appautoscaling_target.service[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.service[each.key].scalable_dimension
  schedule           = var.schedule.scale_up_cron
  timezone           = var.schedule.timezone

  scalable_target_action {
    min_capacity = each.value.min_count
    max_capacity = each.value.max_count
  }
}
