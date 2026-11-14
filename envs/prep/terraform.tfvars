# =====================================================================
# PREP: Mumbai only by default. Flip `enabled = true` on FRA/IAD for a
# multi-region drill, then flip back.
# =====================================================================
project     = "xelta"
environment = "prep"
# aws_profile = "xelta-prep"

regions = {
  "ap-south-1" = {
    vpc_cidr = "10.110.0.0/16"
  }
  "eu-central-1" = {
    enabled  = false
    vpc_cidr = "10.120.0.0/16"
  }
  "us-east-1" = {
    enabled  = false
    vpc_cidr = "10.130.0.0/16"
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
}

ecs_services = {
  frontend = {
    ecr_repository    = "app-xelta-frontend"
    image_tag         = "prep"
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
  }

  backend = {
    ecr_repository    = "app-xelta"
    image_tag         = "prep"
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
  }
}

k3s = {
  arch                  = "arm64"
  server_instance_type  = "r8g.xlarge" # 4 vCPU / 32 GiB, same in every region
  server_data_volume_gb = 50

  agent_instance_types           = ["r8g.xlarge", "r7g.xlarge", "r8gd.xlarge", "r7gd.xlarge"]
  agent_min                      = 0
  agent_max                      = 3
  agent_on_demand_pct_above_base = 50
}

# Off at night and on weekends (IST).
schedule = {
  enabled  = true
  timezone = "Asia/Kolkata"
}
