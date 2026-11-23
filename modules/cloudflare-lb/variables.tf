# -----------------------------------------------------------------------------
# modules/cloudflare-lb/variables.tf  (PRD s16)
# One proxied load balancer per public hostname (app, api) over three regional
# pools, with origin lock-down settings at the zone.
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Deployment environment (prod only: dev and prep sit behind Cloudflare Access already)."
}

variable "account_id" {
  type        = string
  description = "Cloudflare account ID that owns the pools and monitors."
}

variable "zone_id" {
  type        = string
  description = "Cloudflare zone ID of the public domain."
}

variable "app_hostname" {
  type        = string
  description = "Fully-qualified application hostname (e.g. app.example.com)."
}

variable "api_hostname" {
  type        = string
  description = "Fully-qualified API hostname (e.g. api.example.com). The health monitor probes /healthz here."
}

variable "pools" {
  type = map(object({
    origin_address = string
    latitude       = number
    longitude      = number
  }))
  description = "Regional pools keyed by region short code (aps1, eun1, use2); origin_address is that region's ALB DNS name."
}

variable "fallback_pool" {
  type        = string
  description = "Key of the pool used when every pool is unhealthy (PRD: ap-south-1, the data writer)."
  default     = "aps1"
}

variable "steering_policy" {
  type        = string
  description = "off | geo | proximity | dynamic_latency. PRD s16: proximity, or geo when the plan only offers that."
  default     = "proximity"

  validation {
    condition     = contains(["off", "geo", "proximity", "dynamic_latency"], var.steering_policy)
    error_message = "steering_policy must be off, geo, proximity or dynamic_latency."
  }
}

variable "region_pools" {
  type        = map(list(string))
  description = "Used with steering_policy = geo: Cloudflare region code to ordered pool keys. Defaults follow the PRD s16 table."
  default = {
    WNAM = ["use2", "eun1", "aps1"]
    ENAM = ["use2", "eun1", "aps1"]
    SAM  = ["use2", "eun1", "aps1"]
    WEU  = ["eun1", "use2", "aps1"]
    EEU  = ["eun1", "use2", "aps1"]
    NAF  = ["eun1", "use2", "aps1"]
    SAF  = ["eun1", "use2", "aps1"]
    ME   = ["aps1", "eun1", "use2"]
    SAS  = ["aps1", "eun1", "use2"]
    SEAS = ["aps1", "eun1", "use2"]
    NEAS = ["aps1", "eun1", "use2"]
    OC   = ["aps1", "eun1", "use2"]
  }
}

variable "monitor_interval" {
  type        = number
  description = "Health check interval in seconds. 60 is the shortest on the entry plan tier."
  default     = 60
}

variable "monitor_retries" {
  type        = number
  description = "Consecutive failures before an origin is marked unhealthy."
  default     = 2
}

variable "monitor_timeout" {
  type        = number
  description = "Health check timeout in seconds."
  default     = 5
}

variable "monitor_check_regions" {
  type        = list(string)
  description = "Cloudflare regions that probe the origins."
  default     = ["WNAM", "WEU", "SEAS"]
}

variable "min_tls_version" {
  type        = string
  description = "Minimum TLS version for the zone."
  default     = "1.2"
}

variable "enable_managed_waf" {
  type        = bool
  description = "Deploy the Cloudflare Managed Ruleset in the zone's WAF entrypoint."
  default     = true
}

variable "login_rate_limit_paths" {
  type        = list(string)
  description = "URI paths rate-limited at the edge (PRD s25: login rate-limited at Cloudflare and Kong). Empty disables the rule."
  default     = []
}

variable "login_rate_limit_requests" {
  type        = number
  description = "Requests allowed per 60 seconds per client IP on the listed paths."
  default     = 20
}
