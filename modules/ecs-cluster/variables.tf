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

variable "vpc_id" {
  type        = string
  description = "VPC that hosts the Cloud Map private DNS namespace."
}

variable "enable_container_insights" {
  type        = bool
  description = "Enable CloudWatch Container Insights on the cluster. Bills per metric, so it is off by default (PRD s18)."
  default     = false
}

variable "kms_key_arn" {
  type        = string
  description = "ARN of the KMS key that encrypts the environment-file bucket and ECS Exec logs."
}

variable "logs_kms_key_arn" {
  type        = string
  description = "ARN of the KMS key that encrypts CloudWatch log groups."
}

variable "namespace_name" {
  type        = string
  description = "Cloud Map private DNS namespace. Defaults to ecs.<region>.platform.internal, a child of the region's private zone so the two never collide."
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}

variable "force_destroy" {
  type        = bool
  description = "Let terraform destroy delete the bucket with its contents. Only for throwaway environments (preprod)."
  default     = false
}
