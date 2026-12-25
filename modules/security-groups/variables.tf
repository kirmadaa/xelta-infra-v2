# -----------------------------------------------------------------------------
# modules/security-groups/variables.tf
# Input variable definitions for the Xelta security-groups module.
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

variable "vpc_id" {
  description = "ID of the VPC in which all security groups will be created."
  type        = string
}

variable "vpc_cidr" {
  description = "IPv4 CIDR block of the local VPC. Used for intra-VPC rules."
  type        = string
}

variable "cloudflare_ipv4_cidrs" {
  description = "Initial Cloudflare edge IPv4 ranges for the managed prefix list. The list is refreshed out-of-band by scripts/update-cloudflare-ips.sh, so Terraform ignores later changes to its entries."
  type        = list(string)
  default = [
    "173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22",
    "141.101.64.0/18", "108.162.192.0/18", "190.93.240.0/20", "188.114.96.0/20",
    "197.234.240.0/22", "198.41.128.0/17", "162.158.0.0/15", "104.16.0.0/13",
    "104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22",
  ]
}

variable "cloudflare_prefix_list_max_entries" {
  description = "Maximum entries of the Cloudflare prefix list. Fixed at creation; leave headroom above the published range count."
  type        = number
  default     = 60
}

variable "shared_alb_security_group_id" {
  description = "ID of an existing ALB security group to reuse (prep shares the production ALB). When set, no ALB group or Cloudflare prefix list is created and ingress/egress rules attach to this group."
  type        = string
  default     = null
}

variable "frontend_port" {
  description = "Port the frontend container listens on."
  type        = number
  default     = 3000
}

variable "backend_port" {
  description = "Port the backend container listens on."
  type        = number
  default     = 5000
}

variable "kong_proxy_port" {
  description = "Kong proxy listener port (ALB target)."
  type        = number
  default     = 8000
}

variable "kong_status_port" {
  description = "Kong status listener port, used by ALB health checks only."
  type        = number
  default     = 8100
}

variable "remote_vpc_cidrs" {
  description = "List of CIDRs for the other two Xelta VPCs (cross-region peering). Used for database replication and k3s API-server cross-region access."
  type        = list(string)
}

variable "k3s_pod_cidr" {
  description = "CIDR block reserved for k3s pod networking. Required so pods can reach cluster-internal endpoints directly."
  type        = string
}

variable "tags" {
  description = "Additional tags merged onto every resource created by this module."
  type        = map(string)
  default     = {}
}

variable "kong_peer_cidrs" {
  description = "CIDRs of the other regions' VPCs whose Kong may call this region's Kong proxy port (regional cells forwarding a request to a user's home region)."
  type        = list(string)
  default     = []
}
