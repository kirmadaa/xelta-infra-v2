# -----------------------------------------------------------------------------
# modules/secrets/variables.tf
# Secrets Manager containers only. Values are written by the workload that owns
# them (the k3s server, CI, an operator) so they never enter Terraform state.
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
  description = "KMS key ARN that encrypts every secret created by this module."
}

variable "secrets" {
  type = map(object({
    description     = string
    recovery_window = optional(number, 30)
    replica_regions = optional(list(string), [])
  }))
  description = "Secret containers keyed by short name (e.g. k3s-join-token). Created empty; the name becomes /<org>/<env>/<region_short>/<key>."
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
