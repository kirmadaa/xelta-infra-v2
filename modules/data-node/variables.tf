# -----------------------------------------------------------------------------
# modules/data-node/variables.tf
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Deployment environment. For throwaway environments only (preprod)."
}

variable "region" {
  type        = string
  description = "Full AWS region name (e.g. us-east-2)."
}

variable "region_short" {
  type        = string
  description = "Short region identifier used in resource names (e.g. use2)."
}

variable "valkey_primary_region" {
  type        = string
  description = "Region whose node is the Valkey primary. Nodes in other regions replicate from it, and redis-rw resolves to it everywhere."
}

variable "vpc_id" {
  type        = string
  description = "VPC of the node."
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR of the node's VPC; the only range PostgreSQL accepts logins from."
}

variable "remote_vpc_cidrs" {
  type        = list(string)
  description = "CIDRs of the peered VPCs. The Valkey primary accepts 6379 from them (writes and replication)."
}

variable "subnet_id" {
  type        = string
  description = "Private data subnet that holds the node."
}

variable "fixed_private_ip" {
  type        = string
  description = "Fixed private IPv4 address inside subnet_id, kept across Spot replacements."
}

variable "ami_id" {
  type        = string
  description = "Amazon Linux 2023 arm64 AMI ID."
}

variable "instance_type" {
  type        = string
  description = "arm64 instance type. t4g.small (2 GiB) fits both services at test load."
  default     = "t4g.small"
}

variable "data_volume_size" {
  type        = number
  description = "Size in GiB of the volume that holds both data directories."
  default     = 10
}

variable "postgres_major" {
  type        = number
  description = "PostgreSQL major version from the Amazon Linux 2023 repository. Set it to the version production will run."
  default     = 17

  validation {
    condition     = contains([15, 16, 17, 18], var.postgres_major)
    error_message = "postgres_major must be 15, 16, 17 or 18."
  }
}

variable "backend_security_group_id" {
  type        = string
  description = "Security group of the backend tasks (PostgreSQL and Valkey clients)."
}

variable "kong_security_group_id" {
  type        = string
  description = "Security group of the Kong tasks (Valkey clients)."
}

variable "zone_id" {
  type        = string
  description = "Private hosted zone <region>.platform.internal that receives the records."
}

variable "kms_key_arn" {
  type        = string
  description = "Regional data KMS key (volumes)."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary attached to the instance role."
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
