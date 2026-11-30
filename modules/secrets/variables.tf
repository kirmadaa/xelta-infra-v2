# -----------------------------------------------------------------------------
# modules/secrets/variables.tf
# SecureString parameter names only (no Secrets Manager). Values are written by the
# workload that owns them (the k3s server, CI, an operator) so they never enter
# Terraform state.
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

variable "secrets" {
  type = map(object({
    description = string
  }))
  description = "Secret keys (e.g. k3s-join-token). Each maps to the SecureString parameter /platform/secret/<env>/<region>/<key>; the parameter is created by its owner."
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
