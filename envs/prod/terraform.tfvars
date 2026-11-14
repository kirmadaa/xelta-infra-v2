# =====================================================================
# PROD: Mumbai + Paris + N. Virginia
# =====================================================================
project     = "xelta"
environment = "prod"
# aws_profile = "xelta-prod"

# ---------------------------------------------------------------- regions
regions = {
  "ap-south-1" = {
    vpc_cidr = "10.10.0.0/16"
    az_count = 2
    # certificate_arn = "arn:aws:acm:ap-south-1:ACCOUNT_ID:certificate/..."   # null => HTTP-only ALB
  }

  "eu-west-3" = {
    vpc_cidr = "10.40.0.0/16"
  }

  "us-east-1" = {
    vpc_cidr = "10.30.0.0/16"
  }
}

network = {
  nat_mode = "none" # none | single | per_az
  flow_logs = {
    traffic_type   = "ALL"
    retention_days = 30
  }
}

vpc_peering = {
  enabled = true # Mumbai <-> PAR, Mumbai <-> IAD (for your manually-run DB)
}

# ---------------------------------------------------------------- ECR: own repos in EVERY enabled region (no replication)
# Repo names are per account+region; dev/prep reuse these if they share the account.
ecr = {
  enabled          = true
  repositories     = ["app-xelta-frontend", "app-xelta", "xelta-view"] # add k3s service repos here too
  keep_last_images = 50
}

# ---------------------------------------------------------------- ECS: FE + BE
ecs = {
  container_insights      = true
  log_retention_days      = 30
  alb_deletion_protection = true
  alb_idle_timeout        = 120
  # alb_ingress_cidrs     = [ ...Cloudflare IP ranges... ]   # lock ALB to Cloudflare

  # Kong (on k3s) is the single entry point: ALB -> Kong NodePort -> ECS (Cloud Map) / k3s services.
  edge = { mode = "kong" }
}

ecs_services = {
  frontend = {
    ecr_repository    = "app-xelta-frontend"
    image_tag         = "v0.1.0" # TODO: release tag pushed by the service CI
    container_port    = 3000
    cpu               = 1024
    memory            = 2048
    health_check_path = "/"
    host_headers      = ["app.example.com"] # TODO: real hostname
    listener_priority = 200

    # The proven setup: first task On-Demand, rest 20% OD / 80% Spot, min 2 per region.
    min_count        = 2
    max_count        = 20
    on_demand_base   = 1
    on_demand_weight = 1
    spot_weight      = 4
    cpu_target       = 80

    env_file    = true # s3://<name>-env-<account>/frontend.env in each region
    environment = { NODE_ENV = "production" }
    # secrets   = { NEXTAUTH_SECRET = "/xelta/prod/frontend/NEXTAUTH_SECRET" }
  }

  backend = {
    ecr_repository    = "app-xelta"
    image_tag         = "v0.1.0" # TODO: release tag pushed by the service CI
    container_port    = 5000
    cpu               = 2048 # Chromium/Puppeteer inside
    memory            = 4096
    health_check_path = "/health"
    host_headers      = ["api.example.com"] # TODO: real hostname
    listener_priority = 100

    min_count        = 2
    max_count        = 20
    on_demand_base   = 1
    on_demand_weight = 1
    spot_weight      = 4
    cpu_target       = 80
    memory_target    = 80

    env_file    = true # s3://<name>-env-<account>/backend.env in each region
    environment = { NODE_ENV = "production" }
    # secrets   = { MONGODB_URI = "/xelta/prod/backend/MONGODB_URI" }
  }
}

# ---------------------------------------------------------------- k3s: everything else
k3s = {
  arch = "arm64"
  # Identical machines in all 3 regions. r8g = Graviton4, memory-optimised (2 vCPU / 16 GiB).
  # Sized for the current EC2 quota (8 On-Demand Standard vCPUs per region).
  # After a quota increase: move back to r8g.xlarge and raise agent_max.
  server_instance_type  = "r8g.large" # the 1 always-on node per region (control plane + workloads)
  server_data_volume_gb = 100

  agent_instance_types           = ["r8g.large", "r7g.large", "r8gd.large", "r7gd.large"] # all 2 vCPU / 16 GiB
  agent_min                      = 0
  agent_max                      = 6 # 3 On-Demand + 3 Spot at 50%: server 2 + 3x2 = 8 On-Demand vCPUs
  agent_on_demand_base           = 0
  agent_on_demand_pct_above_base = 50 # 50% Spot

  scale_down_unneeded_time     = "10m"
  server_snapshot_retain_count = 14
}

schedule = {
  enabled = false
}
