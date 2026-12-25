variable "org" {
  description = "Organisation slug."
  type        = string
}

variable "env" {
  description = "Environment name."
  type        = string
}

variable "region" {
  description = "AWS region of the host."
  type        = string
}

variable "region_short" {
  description = "Short region code used in names."
  type        = string
}

variable "vpc_id" {
  description = "VPC that holds the jump host."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR of that VPC (a /16). The last /28 becomes the jump host subnet."
  type        = string
}

variable "peer_vpcs" {
  description = "Peered VPCs the host must reach, by any key. The peering connections must exist, requested by vpc_id."
  type        = map(object({ vpc_id = string, cidr = string }))
}

variable "database_regions" {
  description = "Regions whose database passwords the host may read."
  type        = list(string)
}

variable "secret_prefix" {
  description = "Parameter Store prefix of the passwords (<prefix>/<region>/postgres-password and valkey-password)."
  type        = string
}

variable "ami_id" {
  description = "Amazon Linux 2023 arm64 AMI."
  type        = string
}

variable "kms_key_arn" {
  description = "Key for the host's volumes."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Permission boundary for the instance role."
  type        = string
}

variable "ssh_public_key" {
  description = "OpenSSH public key for ec2-user (GitHub variable JUMP_SSH_PUBLIC_KEY). Empty: Session Manager only. A new key takes effect when the instance is replaced."
  type        = string
  default     = ""

  validation {
    condition     = var.ssh_public_key == "" || can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp[0-9]+) [A-Za-z0-9+/=]+( [A-Za-z0-9@._-]+)?$", var.ssh_public_key))
    error_message = "ssh_public_key must be one OpenSSH public key line, for example the content of ~/.ssh/id_ed25519.pub. Never a private key."
  }
}

variable "ssh_allowed_cidrs" {
  description = "Comma-separated public addresses or CIDRs that may use SSH (GitHub variable JUMP_ALLOWED_CIDRS), for example 203.0.113.7."
  type        = string
  default     = ""

  validation {
    condition = alltrue([
      for c in compact([for c in split(",", var.ssh_allowed_cidrs) : trimspace(c)]) :
      can(cidrhost(strcontains(c, "/") ? c : "${c}/32", 0)) && (strcontains(c, "/") ? tonumber(split("/", c)[1]) >= 16 : true)
    ])
    error_message = "Each entry must be an IPv4 address or a CIDR of /16 or smaller. SSH is never opened to the whole internet."
  }
}

variable "instance_types" {
  description = "arm64 Spot instance types the host may run on. The cheapest available one is used; the larger ones are fallbacks for when a zone has no Spot capacity."
  type        = list(string)
  default     = ["t4g.micro", "t4g.small", "t4g.medium", "c6g.medium"]
}

variable "az_index" {
  description = "Which ap-south-1 zone holds the host. ap-south-1a (0) had no t4g.small Spot capacity."
  type        = number
  default     = 1
}

variable "disk_gb" {
  description = "Size in GiB of the volume for dump files, mounted at /data. It can grow in place but not shrink."
  type        = number
  default     = 10
}

variable "tags" {
  description = "Extra tags."
  type        = map(string)
  default     = {}
}
