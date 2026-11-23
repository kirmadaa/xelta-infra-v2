# -----------------------------------------------------------------------------
# modules/iam-service-account-role/variables.tf
# Input variable definitions for the Xelta IRSA IAM role module.
# -----------------------------------------------------------------------------

variable "org" {
  description = "Organisation slug used in IAM resource names (e.g. xelta)."
  type        = string
}

variable "env" {
  description = "Deployment environment (e.g. prod, staging, dev)."
  type        = string
}

variable "region_short" {
  description = "Short region code used in resource names (e.g. aps1)."
  type        = string
}

variable "service_name" {
  description = "Name of the Kubernetes service account that will assume this role. Used in the OIDC trust condition."
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace of the service account. Used in the OIDC trust condition as system:serviceaccount:{namespace}:{service_name}."
  type        = string
}

variable "oidc_issuer_url" {
  description = "OIDC issuer URL of the k3s / EKS cluster (without trailing slash). For k3s this is the public S3 or CloudFront URL that hosts the discovery document."
  type        = string
}

variable "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider registered for the cluster's issuer (created by the k3s-server module)."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Permission boundary attached to the role (from iam-baseline)."
  type        = string
}

variable "attach_inline_policy" {
  type        = bool
  description = "Attach inline_policy_json. A flag because the policy may be unknown at plan time."
  default     = false
}

variable "inline_policy_json" {
  description = "Optional inline policy document (JSON) granting least-privilege access for this service account."
  type        = string
  default     = null
}

variable "policy_arns" {
  description = "List of IAM policy ARNs to attach to the service-account role."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}
