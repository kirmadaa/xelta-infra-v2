# =====================================================================
# PREP: single region (Mumbai), small server, off outside office hours.
# =====================================================================
project     = "xelta"
environment = "prep"
# aws_profile = "xelta-prep"

regions = {
  "ap-south-1" = {
    vpc_cidr = "10.110.0.0/16"
  }
}

network = {
  nat_mode = "none"
}

vpc_peering = {
  enabled = false
}

# Shares prod's per-region ECR repos if it's the same AWS account.
# Separate account (or want isolation)? enabled = true, repository_prefix = "prep/".
ecr = {
  enabled = false
}

ecs = {
  container_insights = false
  log_retention_days = 7

  # Kong (on k3s) is the single entry point: ALB -> Kong NodePort -> ECS (Cloud Map) / k3s services.
  edge = { mode = "kong" }
}

ecs_services = {
  frontend = {
    ecr_repository    = "app-xelta-frontend"
    image_tag         = "v0.1.0" # TODO: tag pushed by the service CI (e.g. git SHA)
    container_port    = 3000
    cpu               = 512
    memory            = 1024
    health_check_path = "/"
    host_headers      = ["prep-app.example.com"]
    listener_priority = 200

    min_count        = 2
    max_count        = 4
    on_demand_base   = 1
    on_demand_weight = 1
    spot_weight      = 4
    cpu_target       = 80

    env_file = true # s3://<name>-env-<account>/frontend.env in each region
  }

  backend = {
    ecr_repository    = "app-xelta"
    image_tag         = "v0.1.0" # TODO: tag pushed by the service CI (e.g. git SHA)
    container_port    = 5000
    cpu               = 1024
    memory            = 2048
    health_check_path = "/health"
    host_headers      = ["prep-api.example.com"]
    listener_priority = 100

    min_count        = 2
    max_count        = 4
    on_demand_base   = 1
    on_demand_weight = 1
    spot_weight      = 4
    cpu_target       = 80

    env_file = true # s3://<name>-env-<account>/backend.env in each region
  }
}

k3s = {
  arch                  = "arm64"
  server_instance_type  = "r8g.large" # 2 vCPU / 16 GiB (same as prod)
  server_data_volume_gb = 50

  agent_instance_types           = ["r8g.large", "r7g.large", "r8gd.large", "r7gd.large"]
  agent_min                      = 0
  agent_max                      = 3
  agent_on_demand_pct_above_base = 50
}

# Off at night and on weekends (IST).
schedule = {
  enabled  = true
  timezone = "Asia/Kolkata"
}
