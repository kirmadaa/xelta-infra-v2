variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "workload_subnet_ids" {
  type = list(string)
}

variable "assign_public_ip" {
  type = bool
}

variable "container_insights" {
  type    = bool
  default = false
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "alb_ingress_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "alb_idle_timeout" {
  type    = number
  default = 60
}

variable "alb_deletion_protection" {
  type    = bool
  default = false
}

variable "certificate_arn" {
  description = "ACM cert in this region. null => HTTP-only listener."
  type        = string
  default     = null
}

variable "ssl_policy" {
  type    = string
  default = "ELBSecurityPolicy-TLS13-1-2-2021-06"
}

variable "ssm_parameter_prefix" {
  description = "Execution role may read SSM params under this path (e.g. /xelta/prod)."
  type        = string
}

variable "extra_task_security_group_ids" {
  type    = list(string)
  default = []
}

variable "schedule" {
  type = object({
    enabled         = bool
    timezone        = string
    scale_down_cron = string
    scale_up_cron   = string
  })
}

variable "services" {
  description = "Resolved per-region service map (built by the region module)."
  type = map(object({
    image                     = string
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
    secret_arns               = map(string)
    stop_timeout              = number
    deregistration_delay      = number
    enable_execute_command    = bool
    task_role_policy_arns     = list(string)
  }))
}

variable "tags" {
  type    = map(string)
  default = {}
}
