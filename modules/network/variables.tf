variable "name" {
  description = "Resource name prefix, e.g. xelta-prod-aps1."
  type        = string
}

variable "region" {
  description = "AWS region (used for endpoint service names)."
  type        = string
}

variable "cidr" {
  description = "VPC CIDR block (a /16 is expected)."
  type        = string
}

variable "az_count" {
  description = "Number of availability zones to span (zones a, b, c are allowlisted)."
  type        = number
  default     = 2
  validation {
    condition     = var.az_count >= 1 && var.az_count <= 3
    error_message = "az_count must be 1-3."
  }
}

variable "nat_mode" {
  description = "none = workloads in public subnets with public IPs and zero inbound SG rules (no NAT cost); single = one NAT GW; per_az = one NAT GW per AZ."
  type        = string
  default     = "none"
  validation {
    condition     = contains(["none", "single", "per_az"], var.nat_mode)
    error_message = "nat_mode must be one of: none, single, per_az."
  }
}

variable "enable_s3_endpoint" {
  description = "Create a free S3 gateway endpoint."
  type        = bool
  default     = true
}

variable "flow_logs" {
  description = "VPC flow logs to CloudWatch Logs."
  type = object({
    enabled        = bool
    traffic_type   = string
    retention_days = number
  })
  default = { enabled = true, traffic_type = "REJECT", retention_days = 14 }
  validation {
    condition     = contains(["ACCEPT", "REJECT", "ALL"], var.flow_logs.traffic_type)
    error_message = "flow_logs.traffic_type must be ACCEPT, REJECT or ALL."
  }
}

variable "tags" {
  description = "Tags applied to resources in this module."
  type        = map(string)
  default     = {}
}
