variable "name" {
  description = "Resource name prefix, e.g. xelta-prod-aps1."
  type        = string
}

variable "region" {
  description = "AWS region of this stack."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block."
  type        = string
}

variable "az_count" {
  description = "Number of availability zones."
  type        = number
}

variable "nat_mode" {
  description = "none, single or per_az."
  type        = string
}

variable "enable_s3_endpoint" {
  description = "Create a free S3 gateway endpoint."
  type        = bool
}

variable "flow_logs" {
  description = "VPC flow log settings."
  type = object({
    enabled        = bool
    traffic_type   = string
    retention_days = number
  })
}

variable "certificate_arn" {
  description = "ACM certificate for the ALB HTTPS listener; null = HTTP only."
  type        = string
  default     = null
}

variable "ssm_parameter_prefix" {
  description = "SSM path for app secrets."
  type        = string
}

variable "ecs_schedule" {
  description = "Off-hours schedule for ECS (AWS cron syntax)."
  type = object({
    enabled         = bool
    timezone        = string
    scale_down_cron = string
    scale_up_cron   = string
  })
}

variable "k3s_schedule" {
  description = "Off-hours schedule for k3s ASGs (Unix cron syntax)."
  type = object({
    enabled         = bool
    timezone        = string
    scale_down_cron = string
    scale_up_cron   = string
  })
}

variable "ecs" {
  description = "Settings shared by every ECS service."
  type = object({
    container_insights      = bool
    log_retention_days      = number
    alb_ingress_cidrs       = list(string)
    alb_idle_timeout        = number
    alb_deletion_protection = bool
    ssl_policy              = string
    acm_domains             = list(string)
    https                   = bool
    edge = object({
      mode            = string
      gateway_service = string
      direct_services = list(string)
    })
    service_discovery_namespace = string
  })
}

variable "ecs_services" {
  description = "Effective (env defaults + region overrides) ECS service settings."
  type = map(object({
    image                     = string
    ecr_repository            = string
    image_tag                 = string
    container_port            = number
    cpu                       = number
    memory                    = number
    cpu_architecture          = string
    command                   = list(string)
    min_count                 = number
    max_count                 = number
    on_demand_base            = number
    on_demand_weight          = number
    spot_weight               = number
    cpu_target                = number
    memory_target             = number
    scale_in_cooldown         = number
    scale_out_cooldown        = number
    health_check_path         = string
    health_check_port         = number
    health_check_matcher      = string
    health_check_grace_period = number
    host_headers              = list(string)
    path_patterns             = list(string)
    listener_priority         = number
    environment               = map(string)
    secrets                   = map(string)
    stop_timeout              = number
    deregistration_delay      = number
    enable_execute_command    = bool
    task_role_policy_arns     = list(string)
    env_file                  = bool
  }))
}

variable "gateway_routes" {
  description = "Kong routes (see live/variables.tf); rendered into the gateway service's config."
  type = map(object({
    hosts           = list(string)
    paths           = list(string)
    upstream        = string
    strip_path      = bool
    read_timeout_ms = number
  }))
  default = {}
}

variable "ecr" {
  description = "ECR repositories to create in this region."
  type = object({
    enabled           = bool
    repositories      = list(string)
    repository_prefix = string
    keep_last_images  = number
  })
}

variable "k3s" {
  description = "Effective k3s settings for this region."
  type        = any # validated at the root (live/variables.tf) and by the k3s module's typed variable
}

variable "tags" {
  description = "Tags applied to every resource in the region."
  type        = map(string)
  default     = {}
}
