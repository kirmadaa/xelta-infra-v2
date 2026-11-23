variable "kms_key_arn" {
  type        = string
  description = "ARN of the regional KMS key used to encrypt repositories created by replication or pull-through cache."
}

variable "lifecycle_policy_json" {
  type        = string
  description = "ECR lifecycle policy applied by the creation templates."
}

variable "pull_through_cache_rules" {
  type = map(object({
    upstream_registry_url = string
  }))
  description = "Pull-through cache rules keyed by repository prefix. Only upstreams that need no credentials are supported here."
  default     = {}
}

variable "scan_filters" {
  type        = list(string)
  description = "Repository name prefixes that receive continuous enhanced scanning."
  default     = ["apps/", "platform/"]
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
