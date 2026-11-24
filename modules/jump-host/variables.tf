variable "org" {
  description = "Organisation prefix used in resource names."
  type        = string
}

variable "env" {
  description = "Environment name (prod, prep, dev)."
  type        = string
}

variable "region" {
  description = "AWS region name."
  type        = string
}

variable "region_short" {
  description = "Short region code used in names (aps1, eun1, use2)."
  type        = string
}

variable "subnet_id" {
  description = "Private subnet that hosts the jump host. It needs a route to a NAT gateway so the SSM agent can reach Systems Manager."
  type        = string
}

variable "ami_id" {
  description = "arm64 Amazon Linux 2023 AMI (it ships the SSM agent)."
  type        = string
}

variable "instance_type" {
  description = "Instance type. The host only forwards traffic, so the smallest Graviton size is enough."
  type        = string
  default     = "t4g.nano"
}

variable "kms_key_arn" {
  description = "KMS key that encrypts the root volume."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Permission boundary attached to the instance role."
  type        = string
}

variable "tags" {
  description = "Additional tags merged onto every resource."
  type        = map(string)
  default     = {}
}
