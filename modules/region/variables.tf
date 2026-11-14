variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "az_count" {
  type = number
}

variable "nat_mode" {
  type = string
}

variable "enable_s3_endpoint" {
  type = bool
}

variable "certificate_arn" {
  type    = string
  default = null
}

variable "ssm_parameter_prefix" {
  type = string
}

variable "ecs_schedule" {
  type = object({
    enabled         = bool
    timezone        = string
    scale_down_cron = string
    scale_up_cron   = string
  })
}

variable "k3s_schedule" {
  type = object({
    enabled         = bool
    timezone        = string
    scale_down_cron = string
    scale_up_cron   = string
  })
}

variable "ecs" {
  type = object({
    container_insights      = bool
    log_retention_days      = number
    alb_ingress_cidrs       = list(string)
    alb_idle_timeout        = number
    alb_deletion_protection = bool
    ssl_policy              = string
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
  }))
}

variable "ecr" {
  type = object({
    enabled              = bool
    repositories         = list(string)
    repository_prefix    = string
    image_tag_mutability = string
    scan_on_push         = bool
    keep_last_images     = number
  })
}

variable "k3s" {
  type = any # validated at the root (live/variables.tf) and by the k3s module's typed variable
}

variable "tags" {
  type    = map(string)
  default = {}
}
