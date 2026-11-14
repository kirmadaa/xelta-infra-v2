# =====================================================================
# DEV: single region (Mumbai), smallest sizes, mostly Spot, off outside office hours.
# =====================================================================
project     = "xelta"
environment = "dev"
# aws_profile = "xelta-dev"

regions = {
  "ap-south-1" = {
    vpc_cidr = "10.210.0.0/16"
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
    host_headers      = ["dev-app.example.com"]
    listener_priority = 200

    # Dev: 1 task, all Spot (no On-Demand base).
    min_count      = 1
    max_count      = 2
    on_demand_base = 0
    spot_weight    = 4

    env_file = true # s3://<name>-env-<account>/frontend.env in each region
  }

  backend = {
    ecr_repository    = "app-xelta"
    image_tag         = "v0.1.0" # TODO: tag pushed by the service CI (e.g. git SHA)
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

    env_file = true # s3://<name>-env-<account>/backend.env in each region
  }
}

k3s = {
  arch                  = "arm64"
  server_instance_type  = "r8g.medium" # 1 vCPU / 8 GiB
  server_data_volume_gb = 30

  agent_instance_types = ["r8g.medium", "r7g.medium", "r8gd.medium", "r7gd.medium"]
  agent_min            = 0
  agent_max            = 3 # 8 GiB nodes: allow one more than before
}

schedule = {
  enabled  = true
  timezone = "Asia/Kolkata"
}
