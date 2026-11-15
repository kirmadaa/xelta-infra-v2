variable "name" {
  description = "Resource name prefix, e.g. xelta-prod-aps1."
  type        = string
}

variable "region" {
  description = "AWS region of this stack."
  type        = string
}

variable "account_id" {
  description = "AWS account ID (used to build ARNs)."
  type        = string
}

variable "vpc_id" {
  description = "VPC to deploy into."
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnets for the ALB."
  type        = list(string)
}

variable "workload_subnet_ids" {
  description = "Subnets for ECS tasks."
  type        = list(string)
}

variable "assign_public_ip" {
  description = "Give tasks a public IP (required when there is no NAT gateway)."
  type        = bool
}

variable "container_insights" {
  description = "Enable CloudWatch Container Insights on the cluster."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "CloudWatch log retention for service logs, in days."
  type        = number
  default     = 14
}

variable "alb_ingress_cidrs" {
  description = "CIDRs allowed to reach the ALB on 80/443."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "alb_idle_timeout" {
  description = "ALB idle timeout in seconds."
  type        = number
  default     = 60
}

variable "alb_deletion_protection" {
  description = "Protect the ALB from deletion."
  type        = bool
  default     = false
}

variable "certificate_arn" {
  description = "ACM cert in this region. null => HTTP-only listener."
  type        = string
  default     = null
}

variable "acm_domains" {
  description = "Domains for a module-managed, DNS-validated ACM certificate ([] = none)."
  type        = list(string)
  default     = []
}

variable "managed_https" {
  description = "Use the managed certificate (acm_domains) for the HTTPS listener. Set once it's validated."
  type        = bool
  default     = false
  validation {
    condition     = !var.managed_https || length(var.acm_domains) > 0
    error_message = "managed_https needs acm_domains."
  }
}

variable "ssl_policy" {
  description = "TLS policy for the HTTPS listener."
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  validation {
    condition     = startswith(var.ssl_policy, "ELBSecurityPolicy-TLS13-")
    error_message = "ssl_policy must be a TLS 1.3 / 1.2 policy (ELBSecurityPolicy-TLS13-*)."
  }
}

variable "edge" {
  description = "Edge routing: mode \"alb\" (per-service ALB rules) or \"gateway\" (ALB default -> gateway_service, e.g. Kong)."
  type = object({
    mode            = string
    gateway_service = string
    direct_services = optional(list(string), []) # gateway mode: served by the ALB itself (host/path rule)
  })
  default = { mode = "alb", gateway_service = "kong", direct_services = [] }

  validation {
    condition     = contains(["alb", "gateway"], var.edge.mode)
    error_message = "edge.mode must be \"alb\" or \"gateway\"."
  }
}

variable "service_discovery_ns" {
  description = "Cloud Map private DNS namespace for ECS services (<service>.<namespace>)."
  type        = string
  default     = "ecs.internal"
}

variable "ssm_parameter_prefix" {
  description = "Execution role may read SSM params under this path (e.g. /xelta/prod)."
  type        = string
}

variable "extra_task_security_group_ids" {
  description = "Additional security groups attached to every task."
  type        = list(string)
  default     = []
}

variable "schedule" {
  description = "Optional off-hours scale-to-zero schedule (AWS cron syntax)."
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
    health_check_port         = number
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
    env_file                  = bool
  }))
}

variable "tags" {
  description = "Tags applied to resources in this module."
  type        = map(string)
  default     = {}
}
