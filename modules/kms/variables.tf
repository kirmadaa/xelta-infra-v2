# -----------------------------------------------------------------------------
# modules/kms/variables.tf
# Input variable definitions for the Xelta KMS module.
# -----------------------------------------------------------------------------

variable "org" {
  description = "Organisation slug used in all resource names (e.g. xelta)."
  type        = string
}

variable "env" {
  description = "Deployment environment (e.g. prod, staging, dev)."
  type        = string
}

variable "region" {
  description = "AWS region name (e.g. ap-south-1). Used when publishing SSM parameters."
  type        = string
}

variable "region_short" {
  description = "Short region code used in KMS alias names and SSM paths (e.g. aps1, eun1, use2)."
  type        = string
}

variable "deletion_window_in_days" {
  description = "Number of days between scheduling a KMS key for deletion and actual deletion. Must be between 7 and 30."
  type        = number
  default     = 30

  validation {
    condition     = var.deletion_window_in_days >= 7 && var.deletion_window_in_days <= 30
    error_message = "deletion_window_in_days must be between 7 and 30 (inclusive)."
  }
}

variable "enable_key_rotation" {
  description = "Whether to enable automatic annual key rotation for every CMK."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}

variable "manage_ebs_account_defaults" {
  description = "Set the account-wide EBS encryption default and its key in this region. Exactly one environment per account and region may own it: set false for an environment that shares an account (preprod inside dev's), otherwise it overwrites the owner's setting and switches encryption off when destroyed."
  type        = bool
  default     = true
}
