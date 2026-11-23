# -----------------------------------------------------------------------------
# modules/ecr/variables.tf
# Input variables for the ECR module.
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Deployment environment (e.g. prod, staging)."
}

variable "source_region" {
  type        = string
  description = "AWS region that owns the ECR registries. All repositories are created here."
  default     = "us-east-2"
}

variable "destination_regions" {
  type        = list(string)
  description = "Regions to which ECR replication rules push images. Must be exactly ap-south-1 and eu-north-1 (they map to the aps1 and eun1 provider aliases)."
  default     = ["ap-south-1", "eu-north-1"]

  validation {
    condition     = toset(var.destination_regions) == toset(["ap-south-1", "eu-north-1"])
    error_message = "destination_regions must be ap-south-1 and eu-north-1; the module declares one provider alias for each."
  }
}

variable "destination_kms_key_arns" {
  type        = map(string)
  description = "Regional KMS key ARN per destination region, used by the repository creation templates."
}

variable "pull_through_cache_rules" {
  type = map(object({
    upstream_registry_url = string
  }))
  description = "Pull-through cache rules keyed by name; repositories appear as mirror/<name>/... in every region."
  default = {
    ecr-public = { upstream_registry_url = "public.ecr.aws" }
    quay       = { upstream_registry_url = "quay.io" }
    k8s        = { upstream_registry_url = "registry.k8s.io" }
  }
}

variable "repository_names" {
  type        = list(string)
  description = "First-party repository names; created as apps/<name>. No environment in the name: one image is built once and promoted."
}

variable "platform_repositories" {
  type        = list(string)
  description = "Platform component repository names; created as platform/<name> (Kong, Alloy, mirrored third-party images)."
}

variable "lifecycle_keep_count" {
  type        = number
  description = "Number of most-recent tagged images to retain in each repository."
  default     = 30
}

variable "untagged_expiry_days" {
  type        = number
  description = "Days after which untagged images are expired."
  default     = 7
}

variable "kms_key_arn" {
  type        = string
  description = "ARN of the KMS key used to encrypt ECR images at rest."
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
