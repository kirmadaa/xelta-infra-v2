# -----------------------------------------------------------------------------
# modules/private-dns/variables.tf
# Input variable definitions for the Xelta private-dns module.
# -----------------------------------------------------------------------------

variable "org" {
  description = "Organisation slug used in resource names and tags (e.g. xelta)."
  type        = string
}

variable "env" {
  description = "Deployment environment (e.g. prod, staging, dev)."
  type        = string
}

variable "region" {
  description = "AWS region name. Becomes the first label of the hosted-zone name (e.g. ap-south-1.platform.internal)."
  type        = string
}

variable "region_short" {
  description = "Short region code used in resource names and tags (e.g. aps1)."
  type        = string
}

variable "vpc_id" {
  description = "ID of the primary (local) VPC that hosts this Route 53 private zone."
  type        = string
}

variable "associated_vpcs" {
  description = "VPCs in the other regions that also resolve this private zone. Each entry needs the VPC ID and the region it lives in."
  type = list(object({
    vpc_id = string
    region = string
  }))
  default = []
}

variable "records" {
  description = "DNS records created in the zone, keyed by record name relative to the zone (e.g. k3s)."
  type = map(object({
    type    = string
    ttl     = optional(number, 60)
    records = list(string)
  }))
  default = {}
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}
