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

  # Kong (ECS service "kong") is the single entry point: ALB -> Kong -> ECS (Cloud Map) / k3s NodePorts.
  edge = { mode = "gateway", gateway_service = "kong" }
}

ecs_services = {
  # API gateway: the ALB's default target. Routes: gateway_routes below.
  kong = {
    ecr_repository    = "kong" # mirror of the official image (build-image -> kong)
    image_tag         = "3.9.4"
    container_port    = 8000
    cpu               = 256
    memory            = 512
    health_check_path = "/status/ready"
    health_check_port = 8100
    listener_priority = 1 # unused in gateway mode

    min_count        = 1
    max_count        = 20
    on_demand_base   = 0 # the gateway keeps On-Demand tasks under any Spot reclaim
    on_demand_weight = 1
    spot_weight      = 4
    cpu_target       = 70

    environment = {
      KONG_DATABASE               = "off"
      KONG_PROXY_LISTEN           = "0.0.0.0:8000"
      KONG_STATUS_LISTEN          = "0.0.0.0:8100"
      KONG_ADMIN_LISTEN           = "off"
      KONG_PROXY_ACCESS_LOG       = "/dev/stdout"
      KONG_PROXY_ERROR_LOG        = "/dev/stderr"
      KONG_NGINX_WORKER_PROCESSES = "auto"
      KONG_TRUSTED_IPS            = "0.0.0.0/0,::/0" # ALB (behind Cloudflare) sets X-Forwarded-For
      KONG_REAL_IP_HEADER         = "X-Forwarded-For"
      KONG_REAL_IP_RECURSIVE      = "on"
      KONG_HEADERS                = "off"
      KONG_DNS_ORDER              = "LAST,A,CNAME" # Cloud Map serves A records
    }
  }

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

# ---------------------------------------------------------------- Kong routes (ALB -> Kong -> upstream)
gateway_routes = {
  frontend = {
    hosts    = ["app.example.com"] # TODO: real hostname
    upstream = "ecs:frontend"
  }
  backend = {
    hosts    = ["api.example.com"] # TODO: real hostname
    upstream = "ecs:backend"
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
