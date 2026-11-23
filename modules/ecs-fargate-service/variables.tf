# -----------------------------------------------------------------------------
# modules/ecs-fargate-service/variables.tf
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Deployment environment (dev | prep | prod)."
}

variable "region" {
  type        = string
  description = "Full AWS region name (e.g. us-east-2)."
}

variable "region_short" {
  type        = string
  description = "Short region identifier used in resource names (e.g. use2)."
}

variable "service_name" {
  type        = string
  description = "Logical service name (frontend, backend, kong). Used in resource names and the S3 env-file prefix."
}

variable "cluster_name" {
  type        = string
  description = "Name of the ECS cluster (used for autoscaling resource IDs)."
}

variable "cluster_arn" {
  type        = string
  description = "ARN of the ECS cluster the service runs in."
}

# --- Task sizing ------------------------------------------------------------

variable "task_cpu" {
  type        = number
  description = "Task-level CPU units (256, 512, 1024, 2048, 4096)."
}

variable "task_memory" {
  type        = number
  description = "Task-level memory in MiB."
}

variable "cpu_architecture" {
  type        = string
  description = "Task CPU architecture. PRD A5: Fargate tasks run x86_64 images until a service is multi-arch."
  default     = "X86_64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.cpu_architecture)
    error_message = "cpu_architecture must be X86_64 or ARM64."
  }
}

# --- Main container ---------------------------------------------------------

variable "container_image" {
  type        = string
  description = "Image reference pinned by digest (<registry>/apps/<name>@sha256:...). Mutable tags are rejected."

  validation {
    condition     = can(regex("@sha256:[a-f0-9]{64}$", var.container_image))
    error_message = "container_image must be pinned by digest (…@sha256:<64 hex>)."
  }
}

variable "container_port" {
  type        = number
  description = "Port the application container listens on."
}

variable "extra_ports" {
  type = list(object({
    name = string
    port = number
  }))
  description = "Additional container ports to expose to the task ENI (e.g. a status port)."
  default     = []
}

variable "container_command" {
  type        = list(string)
  description = "Optional command override for the main container."
  default     = null
}

variable "container_environment" {
  type = list(object({
    name  = string
    value = string
  }))
  description = "Plain-text, non-secret environment variables for the main container."
  default     = []
}

variable "container_secrets" {
  type = list(object({
    name      = string
    valueFrom = string
  }))
  description = "Secrets injected as environment variables; valueFrom is a Secrets Manager or SSM SecureString ARN."
  default     = []
}

variable "env_file_object_keys" {
  type        = list(string)
  description = "Object keys, relative to services/<service_name>/ in the env bucket, loaded as environmentFiles."
  default     = []
}

variable "env_bucket_arn" {
  type        = string
  description = "ARN of the regional ECS env-file bucket (from ecs-cluster)."
  default     = null
}

variable "health_check_command" {
  type        = list(string)
  description = "Container health check command. Default probes /healthz on the container port with wget."
  default     = null
}

variable "health_check_path" {
  type        = string
  description = "HTTP path probed by the default container health check."
  default     = "/healthz"
}

variable "stop_timeout" {
  type        = number
  description = "Seconds ECS waits for graceful shutdown after SIGTERM (Spot gives two minutes of notice)."
  default     = 60
}

variable "read_only_root_filesystem" {
  type        = bool
  description = "Mount the container root filesystem read-only. Enable once the image is verified not to write outside tmpfs/volumes."
  default     = false
}

# --- Sidecars and volumes (used by the kong module) -------------------------

variable "extra_container_definitions" {
  type        = any
  description = "Additional container definition objects (list of maps) placed before the main container, e.g. init containers."
  default     = []
}

variable "main_depends_on" {
  type = list(object({
    containerName = string
    condition     = string
  }))
  description = "Container dependencies of the main container."
  default     = []
}

variable "ephemeral_volumes" {
  type        = list(string)
  description = "Names of ephemeral task volumes."
  default     = []
}

variable "main_mount_points" {
  type = list(object({
    sourceVolume  = string
    containerPath = string
    readOnly      = bool
  }))
  description = "Volume mounts for the main container."
  default     = []
}

# --- IAM --------------------------------------------------------------------

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary attached to the roles this module creates."
}

variable "execution_secret_arns" {
  type        = list(string)
  description = "Secrets Manager / SSM parameter ARNs the execution role may read to inject container_secrets."
  default     = []
}

variable "create_task_role_policy" {
  type        = bool
  description = "Attach task_role_policy_json to the task role. A flag because the policy may be unknown at plan time."
  default     = false
}

variable "task_role_policy_json" {
  type        = string
  description = "Optional least-privilege inline policy (JSON) for the task role."
  default     = null
}

variable "kms_key_arn" {
  type        = string
  description = "KMS key ARN used for the env bucket and secrets (execution role decrypt) and for the service log groups."
}

variable "logs_kms_key_arn" {
  type        = string
  description = "KMS key ARN that encrypts the CloudWatch log groups."
}

# --- Networking and load balancing -------------------------------------------

variable "subnet_ids" {
  type        = list(string)
  description = "Private app subnet IDs for task ENIs, spread across AZs."
}

variable "security_group_ids" {
  type        = list(string)
  description = "Security group IDs attached to task ENIs."
}

variable "load_balancers" {
  type = list(object({
    target_group_arn = string
    container_port   = number
  }))
  description = "ALB target groups the main container registers with. Empty for services reached only through Cloud Map."
  default     = []
}

variable "health_check_grace_period_seconds" {
  type        = number
  description = "Grace period before ALB health checks can fail a new task. Ignored without load balancers."
  default     = 60
}

variable "private_namespace_id" {
  type        = string
  description = "Cloud Map private DNS namespace ID."
}

variable "enable_service_discovery" {
  type        = bool
  description = "Register the service in Cloud Map as <service_name>.<namespace>."
  default     = true
}

# --- Capacity and scaling ----------------------------------------------------

variable "capacity_provider_strategy" {
  type = list(object({
    capacity_provider = string
    base              = number
    weight            = number
  }))
  description = "Capacity provider strategy. Default: one on-demand task, then 20% on-demand and 80% Spot (PRD s7)."
  default = [
    { capacity_provider = "FARGATE", base = 1, weight = 1 },
    { capacity_provider = "FARGATE_SPOT", base = 0, weight = 4 },
  ]
}

variable "desired_count" {
  type        = number
  description = "Initial desired task count; afterwards owned by autoscaling."
  default     = 2
}

variable "min_capacity" {
  type        = number
  description = "Autoscaling minimum. Two tasks in different AZs is the PRD minimum for production."
  default     = 2
}

variable "max_capacity" {
  type        = number
  description = "Autoscaling maximum."
  default     = 10
}

variable "cpu_target" {
  type        = number
  description = "Target average CPU utilisation (percent) for target-tracking scaling."
  default     = 70
}

variable "enable_alb_request_count_scaling" {
  type        = bool
  description = "Add the ALB request-count target-tracking policy (needs alb_request_count_resource_label). A flag because the label comes from a target group created in the same apply."
  default     = false
}

variable "alb_request_count_resource_label" {
  type        = string
  description = "ALBRequestCountPerTarget resource label (app/<alb>/<id>/targetgroup/<tg>/<id>). When set, a requests-per-target policy is added."
  default     = null
}

variable "requests_per_target" {
  type        = number
  description = "Target requests per target per minute when alb_request_count_resource_label is set."
  default     = 1000
}

# --- Logging -----------------------------------------------------------------

variable "log_retention_days" {
  type        = number
  description = "Retention in days of the service's CloudWatch log group (stdout/stderr of the app container). Must be a value CloudWatch accepts, e.g. 14, 30, 90."
  default     = 14
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
