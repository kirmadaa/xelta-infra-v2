# -----------------------------------------------------------------------------
# modules/vpc-peering/variables.tf
# Input variable definitions for the Xelta vpc-peering module.
# -----------------------------------------------------------------------------

variable "org" {
  description = "Organisation slug used in resource names and tags (e.g. xelta)."
  type        = string
}

variable "env" {
  description = "Deployment environment (e.g. prod, staging, dev)."
  type        = string
}

variable "requester_vpc_id" {
  description = "VPC ID of the peering requester (the side that initiates the connection)."
  type        = string
}

variable "accepter_vpc_id" {
  description = "VPC ID of the peering accepter."
  type        = string
}

variable "requester_region" {
  description = "AWS region of the requester VPC (e.g. ap-south-1)."
  type        = string
}

variable "accepter_region" {
  description = "AWS region of the accepter VPC (e.g. eu-north-1)."
  type        = string
}

variable "requester_region_short" {
  description = "Short code for the requester region used in resource names (e.g. aps1)."
  type        = string
}

variable "accepter_region_short" {
  description = "Short code for the accepter region used in resource names (e.g. eun1)."
  type        = string
}

variable "requester_route_table_ids" {
  description = "List of route table IDs in the requester VPC that need a route to the accepter CIDR."
  type        = list(string)
}

variable "accepter_route_table_ids" {
  description = "List of route table IDs in the accepter VPC that need a route to the requester CIDR."
  type        = list(string)
}

variable "requester_vpc_cidr" {
  description = "IPv4 CIDR block of the requester VPC. Installed as a route in accepter route tables."
  type        = string
}

variable "accepter_vpc_cidr" {
  description = "IPv4 CIDR block of the accepter VPC. Installed as a route in requester route tables."
  type        = string
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}
