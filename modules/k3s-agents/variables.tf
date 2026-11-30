# -----------------------------------------------------------------------------
# modules/k3s-agents/variables.tf  (PRD s9, s10)
# Spot-only agent ASG from zero, termination queue and the scale-out hook.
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

variable "cluster_name" {
  type        = string
  description = "k3s cluster name; used in the cluster-autoscaler discovery tags."
}

variable "server_private_ip" {
  type        = string
  description = "Fixed private IP of the k3s server that agents join on port 6443."
}

variable "join_token_secret_arn" {
  type        = string
  description = "ARN of the SecureString parameter that holds the cluster join token."
}

variable "subnet_ids" {
  type        = list(string)
  description = "Private Kubernetes subnet IDs across which agents are spread."
}

variable "security_group_ids" {
  type        = list(string)
  description = "Security group IDs attached to agents (k3s-agent group)."
}

variable "ami_id" {
  type        = string
  description = "arm64 AMI for agents."
}

variable "instance_types" {
  type        = list(string)
  description = "Arm64 instance types of the same shape offered to the Spot allocator (PRD: r8g, r7g, r6g at xlarge)."
  default     = ["r8g.xlarge", "r7g.xlarge", "r6g.xlarge"]
}

variable "k3s_version" {
  type        = string
  description = "k3s release installed on agents; must match the server."
}

variable "kms_key_arn" {
  type        = string
  description = "Regional data KMS key (agent EBS volumes, join-token secret)."
}

variable "secrets_kms_key_arn" {
  type        = string
  description = "KMS key that encrypts the join-token secret (the regional secrets key)."
}

variable "logs_kms_key_arn" {
  type        = string
  description = "Regional logs KMS key for the Lambda log group."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary for the agent role and Lambda role."
}

variable "min_size" {
  type        = number
  description = "Minimum agents. Zero at idle (PRD AC-6)."
  default     = 0
}

variable "max_size" {
  type        = number
  description = "Maximum agents (PRD: 3)."
  default     = 3
}

variable "root_volume_size" {
  type        = number
  description = "Size in GiB of the agent root volume (images, ephemeral pod storage)."
  default     = 80
}

variable "ecr_credential_provider_url" {
  type        = string
  description = "Download URL of the arm64 ecr-credential-provider for AMIs that do not bake it. Null when the AMI has /usr/local/bin/ecr-credential-provider."
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
