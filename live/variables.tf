# =====================================================================
# Everything below is set per environment in envs/<env>/terraform.tfvars.
# Defaults here are sane starting points; override what you need.
# =====================================================================

variable "project" {
  description = "Project name; prefix for every resource name and the Project tag."
  type        = string
  default     = "xelta"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,11}$", var.project))
    error_message = "project: lowercase, 2-12 chars (resource names have length limits)."
  }
}

variable "environment" {
  description = "Environment name: dev, prep or prod."
  type        = string
  validation {
    condition     = contains(["dev", "prep", "prod"], var.environment)
    error_message = "environment must be dev, prep or prod."
  }
}

variable "aws_profile" {
  description = "AWS CLI profile to use (null = default credential chain)."
  type        = string
  default     = null
}

variable "extra_tags" {
  description = "Additional tags applied to every resource via provider default_tags."
  type        = map(string)
  default     = {}
}

variable "ssm_parameter_prefix" {
  description = "SSM path for this env's app secrets. Default: /<project>/<environment>."
  type        = string
  default     = null
}

# ---------------------------------------------------------------- regions
variable "regions" {
  description = <<-EOT
    Per-region settings. Keys: ap-south-1, eu-central-1, eu-west-3, us-east-1, us-east-2.
    Omitted region = disabled. `k3s` and `ecs_services` blocks override the env-wide
    values below for that region only (any field left out inherits the env value).
    EC2 instance types are intentionally NOT overridable per region: every region in an
    env runs the same machines (set them once in var.k3s).
  EOT
  type = map(object({
    enabled         = optional(bool, true)
    vpc_cidr        = string
    az_count        = optional(number, 2)
    nat_mode        = optional(string) # null => var.network.nat_mode
    certificate_arn = optional(string) # ACM cert in that region for the ALB; null => HTTP only

    # null => var.ecs.alb_deletion_protection. Set false on a region before removing it,
    # otherwise the ALB delete is refused.
    alb_deletion_protection = optional(bool)

    k3s = optional(object({
      server_data_volume_gb          = optional(number)
      agent_min                      = optional(number)
      agent_max                      = optional(number)
      agent_on_demand_base           = optional(number)
      agent_on_demand_pct_above_base = optional(number)
    }), {})

    ecs_services = optional(map(object({
      image_tag        = optional(string)
      cpu              = optional(number)
      memory           = optional(number)
      min_count        = optional(number)
      max_count        = optional(number)
      on_demand_base   = optional(number)
      on_demand_weight = optional(number)
      spot_weight      = optional(number)
      cpu_target       = optional(number)
      host_headers     = optional(list(string))
      environment      = optional(map(string)) # merged on top of the env-wide map
    })), {})
  }))

  validation {
    condition     = alltrue([for k in keys(var.regions) : contains(["ap-south-1", "eu-central-1", "eu-west-3", "us-east-1", "us-east-2"], k)])
    error_message = "regions keys must be ap-south-1, eu-central-1, eu-west-3, us-east-1 or us-east-2 (add a provider + module block in live/ to support more)."
  }
}

# ---------------------------------------------------------------- network
variable "network" {
  description = "Network defaults for all regions (NAT mode, S3 gateway endpoint)."
  type = object({
    nat_mode           = optional(string, "none") # none | single | per_az
    enable_s3_endpoint = optional(bool, true)
    flow_logs = optional(object({
      enabled        = optional(bool, true)
      traffic_type   = optional(string, "REJECT") # ACCEPT | REJECT | ALL
      retention_days = optional(number, 14)
    }), {})
  })
  default = {}
}

variable "vpc_peering" {
  description = "Peer ap-south-1 with each other enabled region, and eu-west-3 with us-east-1 (full mesh for the 3 prod regions)."
  type = object({
    enabled = optional(bool, false)
  })
  default = {}
}

variable "global_valkey" {
  description = <<-EOT
    Network for the global Valkey (k8s/charts/platform, valkey.global): DNS between the
    regions' k3s zones and the Valkey/Sentinel host ports open to the peer VPCs. Needs
    vpc_peering. The ports must match valkey.port / valkey.sentinelPort in the chart.
  EOT
  type = object({
    enabled       = optional(bool, false)
    port          = optional(number, 6380)
    sentinel_port = optional(number, 26379)
  })
  default = {}
}

# ---------------------------------------------------------------- off-hours schedule
variable "schedule" {
  description = "Scale ECS services and k3s nodes to zero outside working hours (dev/prep cost saver)."
  type = object({
    enabled  = optional(bool, false)
    timezone = optional(string, "Asia/Kolkata")
    # k3s ASGs use Unix cron (day-of-week 1 = Monday)...
    asg_scale_down_cron = optional(string, "0 20 * * *")
    asg_scale_up_cron   = optional(string, "0 8 * * 1-5")
    # ...ECS (Application Auto Scaling) uses AWS cron (day-of-week 1 = SUNDAY, use names).
    ecs_scale_down_cron = optional(string, "cron(0 20 * * ? *)")
    ecs_scale_up_cron   = optional(string, "cron(0 8 ? * MON-FRI *)")
  })
  default = {}
}

# ---------------------------------------------------------------- ECR
variable "ecr" {
  description = <<-EOT
    Every enabled region gets its own ECR repositories (no cross-region replication);
    push images to each region's registry. Repo names are per account+region, so if
    several envs share an AWS account either enable ECR in one env only, or give each
    env its own `repository_prefix` (e.g. "prod/" -> prod/app-xelta).
  EOT
  type = object({
    enabled           = optional(bool, false)
    repositories      = optional(list(string), [])
    repository_prefix = optional(string, "")
    keep_last_images  = optional(number, 30)
  })
  default = {}


}

# ---------------------------------------------------------------- ECS (FE + BE)
variable "ecs" {
  description = "Settings shared by every ECS service in the environment (logging, ALB)."
  type = object({
    container_insights      = optional(bool, false)
    log_retention_days      = optional(number, 14)
    alb_ingress_cidrs       = optional(list(string), ["0.0.0.0/0"])
    alb_idle_timeout        = optional(number, 60)
    alb_deletion_protection = optional(bool, false)
    ssl_policy              = optional(string, "ELBSecurityPolicy-TLS13-1-2-2021-06")

    # Public ACM certificate per region for the ALB (DNS-validated; the validation
    # CNAMEs are in the output acm_validation_records, same in every region).
    # Step 1: set acm_domains and apply; add the records at your DNS (Cloudflare,
    # "DNS only"). Step 2: set https = true and apply (adds the 443 listener and an
    # HTTP->HTTPS redirect). A region's certificate_arn, if set, takes precedence.
    acm_domains = optional(list(string), [])
    https       = optional(bool, false)

    # Edge routing. "alb": the ALB routes each ECS service by host/path rule.
    # "gateway": the ALB sends everything to one ECS service (Kong), which routes
    # by var.gateway_routes to ECS services (Cloud Map DNS) and k3s NodePorts.
    edge = optional(object({
      mode            = optional(string, "alb")
      gateway_service = optional(string, "kong") # key in ecs_services
      # gateway mode: services the ALB serves itself (host_headers/path_patterns rule),
      # bypassing the gateway, e.g. the FE. Everything else goes to the gateway.
      direct_services = optional(list(string), [])
    }), {})

    # Private DNS namespace (Cloud Map) every ECS service registers in:
    # <service>.<namespace>, e.g. backend.ecs.internal. Same name in every region.
    service_discovery_namespace = optional(string, "ecs.internal")
  })
  default = {}

  validation {
    condition     = contains(["alb", "gateway"], var.ecs.edge.mode)
    error_message = "ecs.edge.mode must be \"alb\" or \"gateway\"."
  }
}

# ---------------------------------------------------------------- gateway (Kong) routes
variable "gateway_routes" {
  description = <<-EOT
    Kong routes (ecs.edge.mode = "gateway"), rendered into Kong's DB-less config per region.
    upstream: "ecs:<service>"   -> http://<service>.<cloud map namespace>:<container_port>
              "k3s:<nodeport>"  -> http://server.<name>.k3s.internal:<nodeport>
  EOT
  type = map(object({
    hosts           = list(string)
    paths           = optional(list(string), ["/"])
    upstream        = string
    strip_path      = optional(bool, false)
    read_timeout_ms = optional(number, 120000)
  }))
  default = {}

  validation {
    condition     = alltrue([for r in var.gateway_routes : can(regex("^(ecs:[a-z0-9-]+|k3s:3[0-2][0-9]{3})$", r.upstream))])
    error_message = "gateway_routes[*].upstream must be \"ecs:<service>\" or \"k3s:<nodeport 30000-32767>\"."
  }
  validation {
    condition     = alltrue([for r in var.gateway_routes : length(r.hosts) > 0])
    error_message = "Each gateway route needs at least one host."
  }
  validation {
    condition     = alltrue([for r in var.gateway_routes : !startswith(r.upstream, "ecs:") || contains(keys(var.ecs_services), trimprefix(r.upstream, "ecs:"))])
    error_message = "gateway_routes: \"ecs:<service>\" must name a key of ecs_services."
  }
}

variable "ecs_services" {
  description = "Fargate services (FE/BE). Defaults = first task On-Demand, then 20% On-Demand / 80% Spot, min 2 tasks, scale at 80% CPU."
  type = map(object({
    # Image: either `image` (full URI incl. tag) or `ecr_repository` + `image_tag`
    # (resolved to the env's ECR in each region, incl. ecr.repository_prefix).
    image          = optional(string)
    ecr_repository = optional(string)
    image_tag      = optional(string) # unique, immutable tag (release or git SHA); "latest" is rejected

    container_port   = number
    cpu              = optional(number, 512)
    memory           = optional(number, 1024)
    cpu_architecture = optional(string, "X86_64") # Fargate Spot does NOT support ARM64
    command          = optional(list(string), [])

    min_count        = optional(number, 2)
    max_count        = optional(number, 10)
    on_demand_base   = optional(number, 1)
    on_demand_weight = optional(number, 1)
    spot_weight      = optional(number, 4)

    cpu_target         = optional(number, 80)
    memory_target      = optional(number) # null = no memory policy
    scale_in_cooldown  = optional(number, 300)
    scale_out_cooldown = optional(number, 60)

    health_check_path         = optional(string, "/")
    health_check_port         = optional(number) # null = the container port
    health_check_matcher      = optional(string, "200-399")
    health_check_grace_period = optional(number, 60)

    host_headers      = optional(list(string), [])
    path_patterns     = optional(list(string), [])
    listener_priority = number

    environment            = optional(map(string), {})
    secrets                = optional(map(string), {}) # ENV_NAME => SSM parameter name (must exist in every enabled region)
    env_file               = optional(bool, false)     # load s3://<name>-env-<account>/<service>.env (per-region bucket)
    stop_timeout           = optional(number, 120)
    deregistration_delay   = optional(number, 30)
    enable_execute_command = optional(bool, true)
    task_role_policy_arns  = optional(list(string), [])
  }))
  default = {}

  validation {
    condition     = alltrue([for s in var.ecs_services : s.image != null || (s.ecr_repository != null && s.image_tag != null)])
    error_message = "Each ECS service needs `image`, or `ecr_repository` + `image_tag`."
  }
  validation {
    condition     = alltrue([for s in var.ecs_services : s.image_tag != "latest" && (s.image == null || !endswith(coalesce(s.image, "x"), ":latest"))])
    error_message = "Do not deploy \"latest\": use a unique release tag or git SHA (ECR tags are immutable)."
  }
  validation {
    condition     = var.ecs.edge.mode != "gateway" || contains(keys(var.ecs_services), var.ecs.edge.gateway_service)
    error_message = "ecs.edge.gateway_service must be a key of ecs_services."
  }
  validation {
    condition     = var.ecs.edge.mode == "gateway" || alltrue([for s in var.ecs_services : length(s.host_headers) + length(s.path_patterns) > 0])
    error_message = "With ecs.edge.mode = \"alb\", each ECS service needs at least one of host_headers / path_patterns for its ALB rule."
  }
  validation {
    condition     = alltrue([for s in var.ecs_services : s.spot_weight == 0 || s.cpu_architecture == "X86_64"])
    error_message = "Fargate Spot only supports X86_64. Use cpu_architecture = \"X86_64\" or spot_weight = 0."
  }
  validation {
    condition     = alltrue([for s in var.ecs_services : s.stop_timeout <= 120])
    error_message = "stop_timeout max is 120 seconds on Fargate."
  }
  validation {
    condition     = length(distinct([for s in var.ecs_services : s.listener_priority])) == length(var.ecs_services)
    error_message = "listener_priority must be unique per service."
  }
}

# ---------------------------------------------------------------- k3s (everything else)
variable "k3s" {
  description = "One k3s server per region (On-Demand, self-healing) + an agent ASG (50% Spot) scaled by cluster-autoscaler."
  type = object({
    version = optional(string, "v1.37.2+k3s1")
    arch    = optional(string, "arm64") # arm64 (Graviton) | x86_64 - must match the instance types
    ami_id  = optional(string)          # null = latest Amazon Linux 2023 for `arch`

    # Memory-optimised Graviton4 (8 GiB per vCPU). Same type in every region of an env.
    server_instance_type         = optional(string, "r8g.large")
    server_root_volume_gb        = optional(number, 30)
    server_data_volume_gb        = optional(number, 50) # persistent: datastore, certs, images
    server_snapshot_retain_count = optional(number, 7)  # daily EBS snapshots kept

    # Same vCPU/memory shape across the list (cluster-autoscaler sizes nodes from it);
    # several families only to widen the Spot capacity pools. Fastest CPUs first.
    agent_instance_types           = optional(list(string), ["r8g.large", "r7g.large", "r8gd.large", "r7gd.large"])
    agent_min                      = optional(number, 0)
    agent_max                      = optional(number, 5)
    agent_on_demand_base           = optional(number, 0)  # server node is already your always-on On-Demand node
    agent_on_demand_pct_above_base = optional(number, 50) # 50% Spot
    agent_spot_allocation_strategy = optional(string, "price-capacity-optimized")
    agent_root_volume_gb           = optional(number, 50)

    disable_components = optional(list(string), []) # e.g. ["traefik"] if you bring your own ingress
    extra_server_args  = optional(list(string), [])
    extra_agent_args   = optional(list(string), [])
    api_ingress_cidrs  = optional(list(string), []) # direct 6443 access; prefer SSM port-forwarding

    # Optional external datastore (e.g. your manually-run Postgres). SSM SecureString holding
    # e.g. postgres://user:pass@host:5432/k3s. null = embedded SQLite on the persistent volume.
    datastore_endpoint_ssm_param = optional(string)

    autoscaler_chart_version         = optional(string, "9.60.0") # cluster-autoscaler 1.37
    scale_down_utilization_threshold = optional(number, 0.5)
    scale_down_unneeded_time         = optional(string, "5m")
    install_node_termination_handler = optional(bool, true)
    nth_chart_version                = optional(string, "0.21.0")
    ecr_credential_provider_version  = optional(string, "v1.37.0")
    stale_node_gc_minutes            = optional(number, 15)
  })
  default = {}

  validation {
    condition     = contains(["arm64", "x86_64"], var.k3s.arch)
    error_message = "k3s.arch must be arm64 or x86_64."
  }
  validation {
    condition     = var.k3s.agent_on_demand_pct_above_base >= 0 && var.k3s.agent_on_demand_pct_above_base <= 100
    error_message = "agent_on_demand_pct_above_base must be 0-100."
  }
  validation {
    condition     = var.k3s.agent_min <= var.k3s.agent_max
    error_message = "agent_min must be <= agent_max."
  }
}
