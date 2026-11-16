# =====================================================================
# PROD: Mumbai + Paris + Ohio (N. Virginia being retired)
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

    # TEMP: Paris Fargate vCPU quota is too low for the full setup (rollouts get stuck).
    # 1 Kong + 1 FE (+1 of each during a rollout), BE off. Remove once the quota is raised.
    ecs_services = {
      kong     = { min_count = 1, max_count = 1 }
      frontend = { min_count = 1, max_count = 1 }
      backend  = { min_count = 0, max_count = 0 }
    }
  }

  # Being retired (EC2 vCPU quota too low). Delete this block once Ohio is live.
  "us-east-1" = {
    vpc_cidr = "10.30.0.0/16"
  }

  "us-east-2" = {
    vpc_cidr = "10.50.0.0/16"
  }
}

network = {
  # single: one NAT gateway per region; ECS tasks and k3s nodes run in private subnets
  # without public IPs. per_az = one per AZ (survives an AZ outage, ~2x the NAT cost).
  nat_mode = "single" # none | single | per_az
  flow_logs = {
    traffic_type   = "ALL"
    retention_days = 30
  }
}

vpc_peering = {
  enabled = true # full mesh: Mumbai <-> Paris <-> Ohio (global Valkey replication, your DBs)
}

# One Valkey for all regions (k8s/charts/platform): primary Mumbai, replicas Paris + N. Virginia.
global_valkey = {
  enabled = true
}

# ---------------------------------------------------------------- ECR: own repos in EVERY enabled region (no replication)
# Repo names are per account+region; dev/prep reuse these if they share the account.
ecr = {
  enabled = true
  # ECS (amd64): app-xelta-frontend, app-xelta, kong. k3s (arm64): the rest = k8s/services.tsv names.
  repositories = [
    "app-xelta-frontend", "app-xelta", "kong", "xelta-view",
    "ai-avatar", "graffiti-generation", "reel-app", "virtualtryonsbackend", "xelta-ugc",
    "advanced-ai-avatar", "ai-video-stitcher", "ai-voice-cover", "comic-flow", "dubbing",
    "homedesign", "linkedin-scraping", "mix-board", "payment-xlt", "photo-lab",
    "website-generator", "worker-payment", "xelta-what-next", "xelta-food-partition", "xelta-giant",
    "xlt-face-swapper", "xlt-outfit-switch", "xlt-ai-influencer", "xlt-anime-video",
    "xlt-audio-enhancer", "xlt-cinematic-studio", "xlt-microdrama-editable", "xlt-text-to-song",
    "xlt-virality-predictor", "xlturl-to-add",
  ]
  keep_last_images = 50
}

# ---------------------------------------------------------------- ECS: FE + BE
ecs = {
  container_insights      = true
  log_retention_days      = 30
  alb_deletion_protection = false # teardown
  alb_idle_timeout        = 120

  # Only Cloudflare reaches the ALBs (https://www.cloudflare.com/ips-v4, checked 2026-11-14).
  alb_ingress_cidrs = [
    "173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22",
    "141.101.64.0/18", "108.162.192.0/18", "190.93.240.0/20", "188.114.96.0/20",
    "197.234.240.0/22", "198.41.128.0/17", "162.158.0.0/15", "104.16.0.0/13",
    "104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22",
  ]

  # ALB certificate (ACM, validated by CNAMEs at Cloudflare, "DNS only"; keep them for renewals).
  # https = true: 443 listener + HTTP->HTTPS redirect; Cloudflare SSL mode Full (strict).
  acm_domains = ["test.xelta.ai", "testapi.xelta.ai"]
  https       = true

  # ALB: test.xelta.ai -> FE directly (its host_headers rule); everything else -> Kong,
  # which routes the API (testapi.xelta.ai) to ECS (Cloud Map) / k3s NodePorts.
  edge = { mode = "gateway", gateway_service = "kong", direct_services = ["frontend"] }
}

ecs_services = {
  # API gateway: the ALB's default target. Routes: gateway_routes below.
  kong = {
    ecr_repository    = "kong" # mirror of the official image (build-image -> kong)
    image_tag         = "3.9.4"
    container_port    = 8000
    cpu               = 1024
    memory            = 2048
    health_check_path = "/status/ready"
    health_check_port = 8100
    listener_priority = 1 # unused in gateway mode

    min_count        = 2
    max_count        = 20
    on_demand_base   = 2 # the gateway keeps On-Demand tasks under any Spot reclaim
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
      KONG_TRUSTED_IPS            = "0.0.0.0/0,::/0"   # only Cloudflare -> ALB can reach Kong
      KONG_REAL_IP_HEADER         = "CF-Connecting-IP" # set by Cloudflare (the ALB only accepts Cloudflare)
      KONG_HEADERS                = "off"
      KONG_DNS_ORDER              = "LAST,A,CNAME" # Cloud Map serves A records
    }
  }

  frontend = {
    ecr_repository    = "app-xelta-frontend"
    image_tag         = "b4692fc58afb" # app-xelta-frontend@feat/async-generation (build-image tags = commit SHA)
    container_port    = 3000
    cpu               = 1024
    memory            = 2048
    health_check_path = "/"
    host_headers      = ["test.xelta.ai"] # ALB rule (edge.direct_services): not through Kong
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
    image_tag         = "c7dd3dc87630" # app-xelta@feat/async-generation (build-image tags = commit SHA)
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

# ---------------------------------------------------------------- Kong routes (ALB -> Kong -> upstream)
gateway_routes = {
  # testapi.xelta.ai: Cloudflare Worker -> nearest ALB -> Kong. (test.xelta.ai goes ALB -> FE directly.)
  backend = {
    hosts    = ["testapi.xelta.ai"]
    upstream = "ecs:backend"
  }
  # xelta-view under the API host: testapi.xelta.ai/agent/<path> -> xelta-view /<path>
  "xelta-view" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/agent"]
    strip_path      = true
    upstream        = "k3s:30081" # k8s/apps/xelta-view: service.nodePort
    read_timeout_ms = 300000
  }

  # k3s services: testapi.xelta.ai/<prefix>/<path> -> <service> /<path> (NodePort = k8s/apps/<service>: service.nodePort).
  # The BE serves /api, /api-docs, /docs and /public, so no prefix here may start with those.
  "ai-avatar" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/ai-avatar"]
    strip_path      = true
    upstream        = "k3s:30101"
    read_timeout_ms = 300000
  }
  "graffiti-generation" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/graffiti"]
    strip_path      = true
    upstream        = "k3s:30102"
    read_timeout_ms = 300000
  }
  "reel-app" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/reel"]
    strip_path      = true
    upstream        = "k3s:30103"
    read_timeout_ms = 300000
  }
  "virtualtryonsbackend" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/vto"]
    strip_path      = true
    upstream        = "k3s:30104"
    read_timeout_ms = 300000
  }
  "xelta-ugc" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/ugc"]
    strip_path      = true
    upstream        = "k3s:30105"
    read_timeout_ms = 300000
  }
  "advanced-ai-avatar" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/advanced-avatar"]
    strip_path      = true
    upstream        = "k3s:30106"
    read_timeout_ms = 300000
  }
  "ai-video-stitcher" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/video-stitcher"]
    strip_path      = true
    upstream        = "k3s:30107"
    read_timeout_ms = 300000
  }
  "ai-voice-cover" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/voice-cover"]
    strip_path      = true
    upstream        = "k3s:30108"
    read_timeout_ms = 300000
  }
  "comic-flow" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/comic"]
    strip_path      = true
    upstream        = "k3s:30109"
    read_timeout_ms = 300000
  }
  "dubbing" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/dubbing"]
    strip_path      = true
    upstream        = "k3s:30110"
    read_timeout_ms = 300000
  }
  "homedesign" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/homedesign"]
    strip_path      = true
    upstream        = "k3s:30111"
    read_timeout_ms = 300000
  }
  "linkedin-scraping" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/linkedin"]
    strip_path      = true
    upstream        = "k3s:30112"
    read_timeout_ms = 300000
  }
  "mix-board" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/mix-board"]
    strip_path      = true
    upstream        = "k3s:30113"
    read_timeout_ms = 300000
  }
  "payment-xlt" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/payment"]
    strip_path      = true
    upstream        = "k3s:30114"
    read_timeout_ms = 300000
  }
  "photo-lab" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/photo-lab"]
    strip_path      = true
    upstream        = "k3s:30116"
    read_timeout_ms = 300000
  }
  "website-generator" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/website-generator"]
    strip_path      = true
    upstream        = "k3s:30117"
    read_timeout_ms = 300000
  }
  "xelta-what-next" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/what-next"]
    strip_path      = true
    upstream        = "k3s:30118"
    read_timeout_ms = 300000
  }
  "xelta-food-partition" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/food"]
    strip_path      = true
    upstream        = "k3s:30119"
    read_timeout_ms = 300000
  }
  "xelta-giant" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/giant"]
    strip_path      = true
    upstream        = "k3s:30120"
    read_timeout_ms = 300000
  }
  "xlt-face-swapper" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/face-swap"]
    strip_path      = true
    upstream        = "k3s:30122"
    read_timeout_ms = 300000
  }
  "xlt-outfit-switch" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/outfit"]
    strip_path      = true
    upstream        = "k3s:30123"
    read_timeout_ms = 300000
  }
  "xlt-ai-influencer" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/ai-influencer"]
    strip_path      = true
    upstream        = "k3s:30124"
    read_timeout_ms = 300000
  }
  "xlt-anime-video" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/anime"]
    strip_path      = true
    upstream        = "k3s:30125"
    read_timeout_ms = 300000
  }
  "xlt-audio-enhancer" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/audio-enhancer"]
    strip_path      = true
    upstream        = "k3s:30126"
    read_timeout_ms = 300000
  }
  "xlt-cinematic-studio" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/cinematic"]
    strip_path      = true
    upstream        = "k3s:30127"
    read_timeout_ms = 300000
  }
  "xlt-microdrama-editable" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/microdrama"]
    strip_path      = true
    upstream        = "k3s:30128"
    read_timeout_ms = 300000
  }
  "xlt-virality-predictor" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/virality"]
    strip_path      = true
    upstream        = "k3s:30130"
    read_timeout_ms = 300000
  }
  "xlturl-to-add" = {
    hosts           = ["testapi.xelta.ai"]
    paths           = ["/url-to-ad"]
    strip_path      = true
    upstream        = "k3s:30131"
    read_timeout_ms = 300000
  }
}

# ---------------------------------------------------------------- k3s: everything else
k3s = {
  arch = "arm64"
  # Identical machines in all 3 regions. r8g = Graviton4, memory-optimised (4 vCPU / 32 GiB).
  # EC2 vCPU quotas (2026-11-15): Paris and N. Virginia 8 On-Demand + 8 Spot, Mumbai 32 + 256.
  # Services reserve no CPU and 256Mi memory each, so the server carries most of the load.
  server_instance_type  = "r8g.xlarge" # the 1 always-on node per region (control plane + workloads)
  server_data_volume_gb = 100

  agent_instance_types           = ["r8g.xlarge", "r7g.xlarge", "r8gd.xlarge", "r7gd.xlarge"] # all 4 vCPU / 32 GiB
  agent_min                      = 0
  agent_max                      = 2 # 1 On-Demand + 1 Spot at 50%: server 4 + 4 = 8 On-Demand vCPUs (Paris/Virginia quota)
  agent_on_demand_base           = 0
  agent_on_demand_pct_above_base = 50 # 50% Spot

  scale_down_unneeded_time     = "10m"
  server_snapshot_retain_count = 14
}

schedule = {
  enabled = false
}
