# =====================================================================
# DEV: Mumbai only, smallest sizes, mostly Spot, off outside office hours.
# =====================================================================
project     = "xelta"
environment = "dev"
# aws_profile = "xelta-dev"

regions = {
  "ap-south-1" = {
    vpc_cidr = "10.210.0.0/16"
  }
  "eu-central-1" = {
    enabled  = false
    vpc_cidr = "10.220.0.0/16"
  }
  "us-east-1" = {
    enabled  = false
    vpc_cidr = "10.230.0.0/16"
  }
}

network = {
  nat_mode = "none"
}

ecr = {
  enabled = false
}

ecs = {
  log_retention_days = 3
}

ecs_services = {
  frontend = {
    ecr_repository    = "app-xelta-frontend"
    image_tag         = "dev"
    container_port    = 3000
    cpu               = 512
    memory            = 1024
    health_check_path = "/"
    host_headers      = ["dev-app.example.com"]
    listener_priority = 200

    # Dev: 1 task, all Spot (no On-Demand base).
    min_count      = 1
    max_count      = 2
    on_demand_base = 0
    spot_weight    = 4
  }

  backend = {
    ecr_repository    = "app-xelta"
    image_tag         = "dev"
    container_port    = 5000
    cpu               = 1024
    memory            = 2048
    health_check_path = "/health"
    host_headers      = ["dev-api.example.com"]
    listener_priority = 100

    min_count      = 1
    max_count      = 2
    on_demand_base = 0
    spot_weight    = 4
  }
}

k3s = {
  arch                  = "arm64"
  server_instance_type  = "r8g.large" # 2 vCPU / 16 GiB
  server_data_volume_gb = 30

  agent_instance_types = ["r8g.large", "r7g.large", "r8gd.large", "r7gd.large"]
  agent_min            = 0
  agent_max            = 2
}

schedule = {
  enabled  = true
  timezone = "Asia/Kolkata"
}
