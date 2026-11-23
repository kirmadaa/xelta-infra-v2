# -----------------------------------------------------------------------------
# modules/ecs-fargate-service/main.tf  (PRD s7)
# One Fargate service: task definition logging to CloudWatch Logs, per-service
# execution and task roles, capacity strategy, autoscaling and Cloud Map.
#
# The image digest and task definition are rolled by the release pipeline
# (PRD s24), so the service ignores task_definition drift. The capacity
# provider strategy is deliberately NOT ignored: if the Spot-fallback automation
# flips a service to on-demand, the next plan shows the drift and an apply
# restores the Spot mix.
# -----------------------------------------------------------------------------

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  name        = "${local.name_prefix}-ecs-${var.service_name}"
  partition   = data.aws_partition.current.partition

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "ecs-${var.service_name}"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  health_check_command = coalesce(
    var.health_check_command,
    ["CMD-SHELL", "wget -qO- http://127.0.0.1:${var.container_port}${var.health_check_path} >/dev/null || exit 1"],
  )

  env_files = var.env_bucket_arn == null ? [] : [
    for k in var.env_file_object_keys : {
      type  = "s3"
      value = "${var.env_bucket_arn}/services/${var.service_name}/${k}"
    }
  ]

  port_mappings = concat(
    [{ containerPort = var.container_port, hostPort = var.container_port, protocol = "tcp", name = "app" }],
    [for p in var.extra_ports : { containerPort = p.port, hostPort = p.port, protocol = "tcp", name = p.name }],
  )

  main_container = merge(
    {
      name                   = var.service_name
      image                  = var.container_image
      essential              = true
      stopTimeout            = var.stop_timeout
      readonlyRootFilesystem = var.read_only_root_filesystem
      portMappings           = local.port_mappings
      environment            = var.container_environment
      secrets                = var.container_secrets
      environmentFiles       = local.env_files
      mountPoints            = var.main_mount_points

      linuxParameters = { initProcessEnabled = true }

      dependsOn = var.main_depends_on

      healthCheck = {
        command     = local.health_check_command
        interval    = 10
        timeout     = 5
        retries     = 3
        startPeriod = 30
      }

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.app.name
          "awslogs-region"        = var.region
          "awslogs-stream-prefix" = var.service_name
          "mode"                  = "non-blocking"
          "max-buffer-size"       = "25m"
        }
      }
    },
    var.container_command == null ? {} : { command = var.container_command },
  )
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/${local.name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.logs_kms_key_arn

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# IAM: one execution role and one task role per service (PRD s15)
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ecs_tasks_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "execution" {
  name                 = "${local.name}-execution"
  assume_role_policy   = data.aws_iam_policy_document.ecs_tasks_trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = merge(local.base_tags, { Name = "${local.name}-execution" })
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution" {
  statement {
    sid       = "DecryptRegionalKey"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:DescribeKey"]
    resources = [var.kms_key_arn]
  }

  dynamic "statement" {
    for_each = length(var.execution_secret_arns) > 0 ? [1] : []
    content {
      sid       = "ReadInjectedSecrets"
      effect    = "Allow"
      actions   = ["secretsmanager:GetSecretValue", "ssm:GetParameters", "ssm:GetParameter"]
      resources = var.execution_secret_arns
    }
  }

  dynamic "statement" {
    for_each = var.env_bucket_arn == null ? [] : [1]
    content {
      sid       = "ReadOwnEnvFiles"
      effect    = "Allow"
      actions   = ["s3:GetObject", "s3:GetObjectVersion"]
      resources = ["${var.env_bucket_arn}/services/${var.service_name}/*"]
    }
  }

  dynamic "statement" {
    for_each = var.env_bucket_arn == null ? [] : [1]
    content {
      sid       = "LocateEnvBucket"
      effect    = "Allow"
      actions   = ["s3:GetBucketLocation"]
      resources = [var.env_bucket_arn]
    }
  }
}

resource "aws_iam_role_policy" "execution" {
  name   = "service-scoped"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution.json
}

resource "aws_iam_role" "task" {
  name                 = "${local.name}-task"
  assume_role_policy   = data.aws_iam_policy_document.ecs_tasks_trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = merge(local.base_tags, { Name = "${local.name}-task" })
}

resource "aws_iam_role_policy" "task" {
  count = var.task_role_policy_json == null ? 0 : 1

  name   = "service"
  role   = aws_iam_role.task.id
  policy = var.task_role_policy_json
}

# ---------------------------------------------------------------------------
# Task definition
# ---------------------------------------------------------------------------

resource "aws_ecs_task_definition" "this" {
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }

  dynamic "volume" {
    for_each = toset(var.ephemeral_volumes)
    content {
      name = volume.value
    }
  }

  container_definitions = jsonencode(concat(
    var.extra_container_definitions,
    [local.main_container],
  ))

  tags = merge(local.base_tags, { Name = local.name })
}

# ---------------------------------------------------------------------------
# Service discovery
# ---------------------------------------------------------------------------

resource "aws_service_discovery_service" "this" {
  count = var.enable_service_discovery ? 1 : 0

  name = var.service_name

  dns_config {
    namespace_id   = var.private_namespace_id
    routing_policy = "MULTIVALUE"

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {
    failure_threshold = 1
  }

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# Service
# ---------------------------------------------------------------------------

resource "aws_ecs_service" "this" {
  name            = local.name
  cluster         = var.cluster_arn
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = length(var.load_balancers) > 0 ? var.health_check_grace_period_seconds : null

  enable_execute_command  = false
  enable_ecs_managed_tags = true
  propagate_tags          = "SERVICE"
  platform_version        = "LATEST"

  dynamic "capacity_provider_strategy" {
    for_each = var.capacity_provider_strategy
    content {
      capacity_provider = capacity_provider_strategy.value.capacity_provider
      base              = capacity_provider_strategy.value.base
      weight            = capacity_provider_strategy.value.weight
    }
  }

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = var.security_group_ids
    assign_public_ip = false
  }

  dynamic "load_balancer" {
    for_each = var.load_balancers
    content {
      target_group_arn = load_balancer.value.target_group_arn
      container_name   = var.service_name
      container_port   = load_balancer.value.container_port
    }
  }

  dynamic "service_registries" {
    for_each = aws_service_discovery_service.this
    content {
      registry_arn = service_registries.value.arn
    }
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  lifecycle {
    ignore_changes = [task_definition, desired_count]
  }

  tags = merge(local.base_tags, { Name = local.name })
}

# ---------------------------------------------------------------------------
# Autoscaling: CPU target tracking, optional requests per target
# ---------------------------------------------------------------------------

resource "aws_appautoscaling_target" "this" {
  max_capacity       = var.max_capacity
  min_capacity       = var.min_capacity
  resource_id        = "service/${var.cluster_name}/${aws_ecs_service.this.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "cpu" {
  name               = "${local.name}-cpu"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.this.resource_id
  scalable_dimension = aws_appautoscaling_target.this.scalable_dimension
  service_namespace  = aws_appautoscaling_target.this.service_namespace

  target_tracking_scaling_policy_configuration {
    target_value       = var.cpu_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_policy" "requests" {
  count = var.alb_request_count_resource_label == null ? 0 : 1

  name               = "${local.name}-requests"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.this.resource_id
  scalable_dimension = aws_appautoscaling_target.this.scalable_dimension
  service_namespace  = aws_appautoscaling_target.this.service_namespace

  target_tracking_scaling_policy_configuration {
    target_value       = var.requests_per_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = var.alb_request_count_resource_label
    }
  }
}
