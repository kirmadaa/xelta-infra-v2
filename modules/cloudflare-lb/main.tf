# -----------------------------------------------------------------------------
# modules/cloudflare-lb/main.tf  (PRD s16)
#
# Authenticated Origin Pulls with a zone-specific client certificate is NOT
# managed here: uploading that certificate would put its private key into
# Terraform state. CI uploads it through the Cloudflare API and the ALB
# trust-store verifies it (see live/prod/<region>/ecs). Zone-level settings below
# only require Full (strict) TLS.
# -----------------------------------------------------------------------------

locals {
  name = "${var.org}-${var.env}"
}

resource "cloudflare_load_balancer_monitor" "api_health" {
  account_id       = var.account_id
  description      = "${local.name} API health (/healthz via Kong)"
  type             = "https"
  method           = "GET"
  path             = "/healthz"
  expected_codes   = "200"
  port             = 443
  interval         = var.monitor_interval
  retries          = var.monitor_retries
  timeout          = var.monitor_timeout
  follow_redirects = false
  allow_insecure   = false
  probe_zone       = var.api_hostname

  header {
    header = "Host"
    values = [var.api_hostname]
  }
}

resource "cloudflare_load_balancer_pool" "region" {
  for_each = var.pools

  account_id         = var.account_id
  name               = "${local.name}-pool-${each.key}"
  description        = "Regional ALB ${each.key}"
  monitor            = cloudflare_load_balancer_monitor.api_health.id
  minimum_origins    = 1
  latitude           = each.value.latitude
  longitude          = each.value.longitude
  check_regions      = var.monitor_check_regions
  enabled            = true
  notification_email = null

  origins {
    name    = "alb-${each.key}"
    address = each.value.origin_address
    enabled = true
    weight  = 1

    header {
      header = "Host"
      values = [var.api_hostname]
    }
  }
}

resource "cloudflare_load_balancer" "public" {
  for_each = {
    app = var.app_hostname
    api = var.api_hostname
  }

  zone_id          = var.zone_id
  name             = each.value
  description      = "${local.name} ${each.key} traffic steering"
  proxied          = true
  steering_policy  = var.steering_policy
  session_affinity = "none"

  default_pool_ids = [for k in keys(var.pools) : cloudflare_load_balancer_pool.region[k].id]
  fallback_pool_id = cloudflare_load_balancer_pool.region[var.fallback_pool].id

  dynamic "region_pools" {
    for_each = var.steering_policy == "geo" ? var.region_pools : {}
    content {
      region   = region_pools.key
      pool_ids = [for k in region_pools.value : cloudflare_load_balancer_pool.region[k].id]
    }
  }
}

resource "cloudflare_zone_settings_override" "tls" {
  zone_id = var.zone_id

  settings {
    ssl                      = "strict"
    min_tls_version          = var.min_tls_version
    tls_1_3                  = "on"
    always_use_https         = "on"
    automatic_https_rewrites = "on"
    security_header {
      enabled            = true
      max_age            = 31536000
      include_subdomains = true
      preload            = false
      nosniff            = true
    }
  }
}

# Cloudflare Managed Ruleset (ID is fixed and public).
resource "cloudflare_ruleset" "waf_managed" {
  count = var.enable_managed_waf ? 1 : 0

  zone_id     = var.zone_id
  name        = "${local.name} managed WAF"
  description = "Execute the Cloudflare Managed Ruleset"
  kind        = "zone"
  phase       = "http_request_firewall_managed"

  rules {
    action      = "execute"
    description = "Cloudflare Managed Ruleset"
    expression  = "true"
    enabled     = true

    action_parameters {
      id = "efb7b8c949ac4650a09736fc376e9aee"
    }
  }
}

resource "cloudflare_ruleset" "login_rate_limit" {
  count = length(var.login_rate_limit_paths) > 0 ? 1 : 0

  zone_id     = var.zone_id
  name        = "${local.name} login rate limit"
  description = "Edge rate limit on authentication paths"
  kind        = "zone"
  phase       = "http_ratelimit"

  rules {
    action      = "block"
    description = "Throttle login attempts per client IP"
    enabled     = true
    expression = format(
      "(http.host eq \"%s\" and http.request.uri.path in {%s})",
      var.api_hostname,
      join(" ", [for p in var.login_rate_limit_paths : format("\"%s\"", p)]),
    )

    ratelimit {
      characteristics     = ["cf.colo.id", "ip.src"]
      period              = 60
      requests_per_period = var.login_rate_limit_requests
      mitigation_timeout  = 600
    }
  }
}
