# -----------------------------------------------------------------------------
# modules/observability-infra/variables.tf  (PRD s18)
# AWS-side pieces of the regional observability stack: object storage for Loki
# and Tempo, IRSA roles, the alert topic and alarms that must keep working even
# when the k3s server hosting Prometheus is down.
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Deployment environment (dev | prep | prod)."
}

variable "region" {
  type        = string
  description = "Full AWS region name (e.g. us-east-2)."
}

variable "region_short" {
  type        = string
  description = "Short region identifier used in resource names (e.g. use2)."
}

variable "kms_key_arn" {
  type        = string
  description = "Regional data KMS key for the Loki and Tempo buckets."
}

variable "oidc_provider_arn" {
  type        = string
  description = "IAM OIDC provider of the k3s cluster."
}

variable "oidc_issuer_url" {
  type        = string
  description = "Issuer URL of the k3s cluster."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary for the IRSA roles."
}

variable "loki_retention_days" {
  type        = number
  description = "Backstop expiry of Loki objects in S3. Loki's compactor enforces 14 days for application logs and 90 for audit; this must be at least the longest (90)."
  default     = 100

  validation {
    condition     = var.loki_retention_days >= 90
    error_message = "loki_retention_days must cover the 90-day audit retention."
  }
}

variable "tempo_retention_days" {
  type        = number
  description = "Backstop expiry of Tempo objects in S3 (PRD: traces 7 days)."
  default     = 14
}

variable "alert_email" {
  type        = string
  description = "Email subscribed to the alert topic. Empty skips the subscription."
  default     = ""
}

variable "pager_https_endpoint" {
  type        = string
  description = "HTTPS endpoint of the paging service subscribed to the alert topic. Empty skips the subscription."
  default     = ""
  sensitive   = true
}

variable "alb_arn_suffix" {
  type        = string
  description = "ARN suffix of the public ALB (app/<name>/<id>) for ALB alarms. Empty disables the ALB alarms."
  default     = ""
}

variable "target_group_arn_suffixes" {
  type        = map(string)
  description = "ARN suffixes of ALB target groups keyed by service (frontend, kong) for unhealthy-host alarms."
  default     = {}
}

variable "nat_gateway_id" {
  type        = string
  description = "NAT gateway ID for port-allocation error alarms. Empty disables the NAT alarm."
  default     = ""
}

variable "k3s_server_asg_name" {
  type        = string
  description = "Name of the k3s server ASG for the host status-check alarm. Empty disables it."
  default     = ""
}

variable "ecs_cluster_name" {
  type        = string
  description = "ECS cluster name for service CPU and memory alarms."
  default     = ""
}

variable "ecs_service_names" {
  type        = list(string)
  description = "ECS service names that receive CPU and memory alarms."
  default     = []
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
