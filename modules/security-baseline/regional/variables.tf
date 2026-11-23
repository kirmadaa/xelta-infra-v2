variable "name_prefix" {
  type        = string
  description = "Prefix for resource names (org-env)."
}

variable "region" {
  type        = string
  description = "Region this instance of the module configures."
}

variable "config_role_arn" {
  type        = string
  description = "IAM role AWS Config assumes."
}

variable "config_bucket_name" {
  type        = string
  description = "Bucket that receives AWS Config snapshots and history."
}

variable "config_resource_types" {
  type        = list(string)
  description = "Resource types AWS Config records. A short list keeps Spot churn from inflating cost (PRD s15)."
}

variable "record_global_resources" {
  type        = bool
  description = "Also record IAM resource types in this region. Enable in exactly one region."
  default     = false
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
