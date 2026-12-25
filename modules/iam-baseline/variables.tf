# -----------------------------------------------------------------------------
# modules/iam-baseline/variables.tf
# Input variable definitions for the Xelta IAM baseline module.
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

variable "github_org" {
  description = "GitHub organisation name used as the OIDC subject prefix (e.g. myorg)."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository name used in the OIDC trust condition (e.g. infra-deploy). The trust covers all branches and tags of this repo."
  type        = string
}

variable "state_bucket_arns" {
  description = "List of S3 bucket ARNs that hold Terraform remote state. The CI role is granted GetObject, PutObject, DeleteObject, and ListBucket on these buckets."
  type        = list(string)
}

variable "github_apply_environments" {
  description = "GitHub Actions environment names allowed to assume the Terraform apply role (trust is bound to these environments, so required reviewers gate production applies)."
  type        = list(string)
  default     = ["production"]
}

variable "ecr_repository_arns" {
  description = "ECR repository ARNs the build-and-push role may push to. Empty disables the role's ECR push permissions."
  type        = list(string)
  default     = []
}

variable "ci_github_repos" {
  description = "Application repositories (org/repo) whose pipelines may assume the build and ECS deploy roles from the github_apply_environments. The infra repo is always trusted."
  type        = list(string)
  default     = []
}

variable "ecs_deploy_role_name_patterns" {
  description = "IAM role name patterns the ECS deploy role may pass to ECS (task and execution roles)."
  type        = list(string)
  default     = ["*-ecs-*-execution", "*-ecs-*-task"]
}

variable "create_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set false when the account already has one (only one per account is allowed)."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}

variable "app_deploy_environments" {
  description = "Further environments hosted in this account that the application repositories may deploy to, from the GitHub environment of the same name. They get the image build and ECS deploy roles there, not the Terraform apply role."
  type        = list(string)
  default     = []
}
