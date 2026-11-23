# -----------------------------------------------------------------------------
# modules/network/variables.tf
# Input variable definitions for the Xelta network module.
# -----------------------------------------------------------------------------

variable "org" {
  description = "Organisation slug used in all resource names (e.g. xelta)."
  type        = string
}

variable "env" {
  description = "Deployment environment (e.g. prod, staging, dev)."
  type        = string
}

variable "region" {
  description = "AWS region name (e.g. ap-south-1)."
  type        = string
}

variable "region_short" {
  description = "Short region code used in resource names (e.g. aps1, eun1, use2)."
  type        = string
}

variable "vpc_cidr" {
  description = "IPv4 CIDR block for the VPC (e.g. 10.10.0.0/16)."
  type        = string
}

variable "az_count" {
  description = "Number of Availability Zones to spread subnets across."
  type        = number
  default     = 3
}

variable "public_subnet_newbits" {
  description = "Number of additional bits to extend the VPC CIDR prefix for public subnets (/24 when VPC is /16 → newbits=8)."
  type        = number
  default     = 8
}

variable "private_app_newbits" {
  description = "Number of additional bits to extend the VPC CIDR prefix for private-app subnets (/22 when VPC is /16 → newbits=6)."
  type        = number
  default     = 6
}

variable "private_k8s_newbits" {
  description = "Number of additional bits to extend the VPC CIDR prefix for private-k8s subnets (/22 when VPC is /16 → newbits=6)."
  type        = number
  default     = 6
}

variable "private_data_newbits" {
  description = "Number of additional bits to extend the VPC CIDR prefix for private-data subnets (/24 when VPC is /16 → newbits=8)."
  type        = number
  default     = 8
}

variable "k3s_pod_cidr" {
  description = "CIDR block reserved for k3s pod networking (must not overlap with any VPC subnet)."
  type        = string
}

variable "k3s_service_cidr" {
  description = "CIDR block reserved for k3s service networking (must not overlap with any VPC subnet)."
  type        = string
}

variable "enable_flow_logs" {
  description = "Whether to enable VPC Flow Logs to S3."
  type        = bool
  default     = true
}

variable "flow_logs_retention_days" {
  description = "Number of days after which flow-log objects in S3 are deleted by lifecycle rule."
  type        = number
  default     = 30
}

variable "kms_key_arn" {
  description = "KMS key ARN used to server-side encrypt the VPC flow-logs S3 bucket."
  type        = string
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}
