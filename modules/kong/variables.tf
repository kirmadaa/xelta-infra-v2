# -----------------------------------------------------------------------------
# modules/kong/variables.tf
# Kong OSS 3.9.x, DB-less, on Fargate (PRD s8). Composes ecs-fargate-service.
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Deployment environment (dev | prep | preprod | prod)."

  validation {
    condition     = contains(["dev", "prep", "preprod", "prod"], var.env)
    error_message = "env must be one of: dev, prep, preprod, prod."
  }
}

variable "region" {
  type        = string
  description = "AWS region (e.g. ap-south-1)."
}

variable "region_short" {
  type        = string
  description = "Short region identifier used in resource names (e.g. aps1)."
}

variable "cluster_name" {
  type        = string
  description = "ECS cluster name."
}

variable "cluster_arn" {
  type        = string
  description = "ECS cluster ARN."
}

variable "kong_image" {
  type        = string
  description = "Kong OSS 3.9.x image built by the platform pipeline, pinned by digest (<acct>.dkr.ecr.<region>.amazonaws.com/platform/kong@sha256:...)."
}

variable "config_fetcher_image" {
  type        = string
  description = "AWS CLI image that downloads kong.yml at task start, from the regional ECR mirror (mirror/ecr-public/aws-cli/aws-cli:<tag>)."
}

variable "subnet_ids" {
  type        = list(string)
  description = "Private app subnet IDs for Kong tasks."
}

variable "security_group_ids" {
  type        = list(string)
  description = "Security group IDs attached to Kong tasks."
}

variable "alb_target_group_arn" {
  type        = string
  description = "ALB target group that receives proxy traffic on port 8000."
}

variable "private_namespace_id" {
  type        = string
  description = "Cloud Map private DNS namespace ID."
}

variable "vpc_cidr" {
  type        = string
  description = "VPC CIDR; the only range trusted to set X-Forwarded-For (the ALB)."
}

variable "traefik_host" {
  type        = string
  description = "Private DNS name of the k3s server's Traefik (e.g. k3s.ap-south-1.platform.internal). Routes added by developers target https://<this host>:443 with a Host header."
}

variable "config_s3_key" {
  type        = string
  description = "S3 object key of the declarative configuration."
  default     = "kong.yml"
}

variable "kms_key_arn" {
  type        = string
  description = "Regional data KMS key (config bucket, secrets)."
}

variable "logs_kms_key_arn" {
  type        = string
  description = "KMS key for CloudWatch log groups."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary for the roles created for Kong."
}

variable "task_cpu" {
  type        = number
  description = "Task CPU units. PRD s7 starting size: 512."
  default     = 512
}

variable "task_memory" {
  type        = number
  description = "Task memory in MiB. PRD s7 starting size: 1024."
  default     = 1024
}

variable "desired_count" {
  type        = number
  description = "Initial task count."
  default     = 2
}

variable "min_capacity" {
  type        = number
  description = "Autoscaling minimum."
  default     = 2
}

variable "max_capacity" {
  type        = number
  description = "Autoscaling maximum."
  default     = 6
}

variable "capacity_provider_strategy" {
  type = list(object({
    capacity_provider = string
    base              = number
    weight            = number
  }))
  description = "Capacity provider strategy; default is one on-demand base task then 20/80 on-demand/Spot."
  default = [
    { capacity_provider = "FARGATE", base = 1, weight = 1 },
    { capacity_provider = "FARGATE_SPOT", base = 0, weight = 4 },
  ]
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}

variable "image_renders_config" {
  type        = bool
  description = "true when kong_image is the xlt-kong image: it carries the xelta-session plugin and renders its own config from the container environment at start (docker/entrypoint.sh). The S3 kong.yml init container, its volume and the KONG_PLUGINS / KONG_DECLARATIVE_CONFIG overrides are then omitted. false keeps the stock-image flow."
  default     = false
}

variable "env_bucket_arn" {
  type        = string
  description = "ARN of the regional ECS env-file bucket. With env_file_object_keys, Kong loads its environment from services/kong/<key> in this bucket."
  default     = null
}

variable "env_file_object_keys" {
  type        = list(string)
  description = "Object keys, relative to services/kong/ in the env bucket, loaded as environmentFiles."
  default     = []
}

variable "force_destroy" {
  type        = bool
  description = "Let terraform destroy delete the bucket with its contents. Only for throwaway environments (preprod)."
  default     = false
}

variable "trusted_peer_cidrs" {
  type        = list(string)
  description = "Further ranges trusted to set X-Forwarded-For: the other regions' VPCs, when their Kong forwards requests here."
  default     = []
}
