# -----------------------------------------------------------------------------
# modules/dr-automation/variables.tf  (PRD s7 "Spot interruption and fallback",
# s20 "Spot shortage fallback")
#
# Scope: automation that runs without a human. PostgreSQL promotion and Valkey
# failover runbooks belong to the data repository.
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

variable "cluster_arn" {
  type        = string
  description = "ARN of the ECS cluster whose services may be switched to on-demand."
}

variable "cluster_name" {
  type        = string
  description = "Name of the ECS cluster."
}

variable "service_names" {
  type        = list(string)
  description = "ECS service names the function is allowed to modify."
}

variable "alerts_topic_arn" {
  type        = string
  description = "SNS topic notified when a service is switched."
}

variable "alerts_kms_key_arn" {
  type        = string
  description = "KMS key of the alert topic; the function needs it to publish."
}

variable "logs_kms_key_arn" {
  type        = string
  description = "KMS key for the function's log group."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary for the function role."
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
