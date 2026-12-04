# -----------------------------------------------------------------------------
# modules/k3s-bootstrap/variables.tf  (PRD s13, s19: "Argo CD install and root
# Application only")
#
# The GitHub-hosted runners cannot reach the private API server, so bootstrap is
# delivered through Systems Manager: manifests go to S3, an SSM association runs
# on the server, and k3s' built-in manifest controller applies them. Terraform
# holds no kubeconfig and no cluster credentials.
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

variable "cluster_name" {
  type        = string
  description = "k3s cluster name; also the Argo CD cluster name."
}

variable "server_role_name" {
  type        = string
  description = "Name of the k3s server instance role; receives read access to the bootstrap bucket and Git credential secret."
}

variable "oidc_provider_arn" {
  type        = string
  description = "ARN of the cluster's IAM OIDC provider (from k3s-server)."
}

variable "oidc_issuer_url" {
  type        = string
  description = "Issuer URL of the cluster's service-account tokens (from k3s-server)."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary for the add-on roles."
}

variable "kms_key_arn" {
  type        = string
  description = "Regional data KMS key (bootstrap bucket)."
}

variable "secrets_kms_key_arn" {
  type        = string
  description = "KMS key that encrypts SecureString parameters; add-on roles that read secrets may decrypt with it."
}

variable "git_repo_url" {
  type        = string
  description = "HTTPS URL of the GitOps repository Argo CD reconciles."
}

variable "git_revision" {
  type        = string
  description = "Branch or tag the root Application tracks."
  default     = "main"
}

variable "git_credentials_secret_arn" {
  type        = string
  description = "ARN of the SecureString parameter with a read-only GitHub token or deploy key (JSON: {\"username\":..., \"password\":...} or {\"sshPrivateKey\":...}). The parameter may be absent for public repositories."
}

variable "argocd_chart_version" {
  type        = string
  description = "Pinned argo-cd Helm chart version."
}

variable "argocd_image_registry" {
  type        = string
  description = "Regional ECR mirror host that serves the Argo CD images through pull-through cache (e.g. <acct>.dkr.ecr.<region>.amazonaws.com/mirror/quay). Empty uses upstream defaults."
  default     = ""
}

variable "argocd_admin_enabled" {
  type        = bool
  description = "Keep the local admin account. Set false once OIDC single sign-on works (PRD s13)."
  default     = true
}

variable "argocd_oidc_issuer" {
  type        = string
  description = "OIDC issuer URL of the identity provider for Argo CD single sign-on. Empty leaves SSO unconfigured."
  default     = ""
}

variable "is_hub" {
  type        = bool
  description = "True for the ap-south-1 hub. Adds the hub label that its ApplicationSet selects on."
  default     = false
}

variable "addon_roles" {
  type = map(object({
    namespace       = string
    service_account = string
    policy_json     = string
  }))
  description = "IRSA roles for cluster add-ons, keyed by add-on name (cloud-controller-manager, ebs-csi, cluster-autoscaler, node-termination-handler, external-secrets, ...). Policies are supplied by the caller so each stays least-privilege."
  default     = {}
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}

variable "enable_valkey" {
  type        = bool
  description = "Run a single Valkey (Redis-compatible) instance on the k3s server (dev and prep). The apply script reads or generates the password in the env bucket and creates the in-cluster Secret."
  default     = false
}

variable "valkey_env_bucket" {
  type        = string
  description = "Name of the regional ECS env-file bucket. The Valkey password lives in services/valkey/.env there (REDIS_PASSWORD=...); the server generates it on first bootstrap if the object is missing. Required when enable_valkey is true."
  default     = null
}

variable "valkey_image" {
  type        = string
  description = "Valkey image pinned by digest (multi-arch: the k3s server is arm64)."
  default     = "public.ecr.aws/valkey/valkey@sha256:9971099af41c36e887aabdfe22b80c0fe45df949163dfc9cb434febc57cfc3fc" # 8-alpine
}

variable "valkey_maxmemory" {
  type        = string
  description = "Valkey maxmemory (eviction is off; writes fail at the limit rather than dropping sessions or queue jobs)."
  default     = "1gb"
}

variable "join_token_secret_arn" {
  type        = string
  description = "ARN of the join-token SecureString parameter. When set, the bootstrap script publishes the server's current token there if the parameter does not exist yet (migration and recovery)."
  default     = null
}

variable "enable_traefik_host_port" {
  type        = bool
  description = "Make the bundled Traefik listen on port 443 of the k3s server node. Needed because servicelb is disabled and Kong reaches k3s services on the server IP."
  default     = false
}

variable "traefik_trusted_cidrs" {
  type        = list(string)
  description = "CIDRs whose X-Forwarded-* headers Traefik keeps (the VPC range Kong calls from). Empty keeps Traefik's default of trusting none."
  default     = []

  validation {
    condition     = alltrue([for c in var.traefik_trusted_cidrs : can(cidrhost(c, 0)) && !endswith(c, "/0")])
    error_message = "traefik_trusted_cidrs must be valid CIDRs and must not trust every address."
  }
}
