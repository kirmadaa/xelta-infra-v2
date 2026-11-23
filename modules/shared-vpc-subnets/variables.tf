# -----------------------------------------------------------------------------
# modules/shared-vpc-subnets/variables.tf  (PRD s6, s21)
# Prep lives in the production account and VPC: it gets its own private subnets
# and route tables but shares the production NAT gateway (and ALB).
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Environment that owns the subnets (prep)."
}

variable "region" {
  type        = string
  description = "AWS region of the shared VPC."
}

variable "region_short" {
  type        = string
  description = "Short region identifier used in resource names (e.g. aps1)."
}

variable "vpc_id" {
  type        = string
  description = "ID of the existing (production) VPC."
}

variable "nat_gateway_id" {
  type        = string
  description = "ID of the production NAT gateway that default routes point to."
}

variable "app_subnet_cidrs" {
  type        = list(string)
  description = "CIDRs of the private app subnets, one per AZ used. Must lie inside the VPC CIDR and not overlap production subnets."
}

variable "k8s_subnet_cidrs" {
  type        = list(string)
  description = "CIDRs of the private Kubernetes subnets, one per AZ used."
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
