# -----------------------------------------------------------------------------
# modules/k3s-server/variables.tf  (PRD s9)
# One k3s server per region: control plane and workloads on one r8g.xlarge in a
# single-instance ASG, embedded etcd started with cluster-init.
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

variable "ami_id" {
  type        = string
  description = "arm64 AMI for the server (the monthly node image, or Amazon Linux 2023 arm64 while bootstrapping)."
}

variable "instance_type" {
  type        = string
  description = "Server instance type; must be arm64 (PRD: r8g.xlarge)."
  default     = "r8g.xlarge"

  validation {
    condition     = can(regex("g[a-z]?\\.", var.instance_type))
    error_message = "instance_type must be a Graviton (arm64) type such as r8g.xlarge."
  }
}

variable "subnet_id" {
  type        = string
  description = "Private Kubernetes subnet for the server; fixes the AZ of the node and its data volume."
}

variable "fixed_private_ip" {
  type        = string
  description = "Fixed private IP of the server inside subnet_id. Kong, agents and the hub address it."
}

variable "security_group_ids" {
  type        = list(string)
  description = "Security group IDs attached to the server (k3s-server group)."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary for the server role."
}

variable "secrets_kms_key_arn" {
  type        = string
  description = "KMS key that encrypts the join-token secret (the regional secrets key)."
}

variable "kms_key_arn" {
  type        = string
  description = "Regional data KMS key (EBS volumes, etcd snapshot bucket)."
}

variable "data_volume_size" {
  type        = number
  description = "Size in GiB of the persistent volume mounted at /var/lib/rancher (etcd, images, local state)."
  default     = 100
}

variable "k3s_version" {
  type        = string
  description = "Pinned k3s release (e.g. v1.31.4+k3s1). Upgrades roll dev, prep, then one production region at a time."
}

variable "cluster_name" {
  type        = string
  description = "Cluster name; used for tags and the cluster-autoscaler discovery tag."
}

variable "pod_cidr" {
  type        = string
  description = "Pod CIDR (--cluster-cidr), unique per region (PRD s6)."
}

variable "service_cidr" {
  type        = string
  description = "Service CIDR (--service-cidr), unique per region (PRD s6)."
}

variable "private_dns_name" {
  type        = string
  description = "Private DNS name of the server (k3s.<region>.platform.internal); added to the API certificate SANs."
}

variable "additional_tls_sans" {
  type        = list(string)
  description = "Extra SANs for the API server certificate."
  default     = []
}

variable "join_token_secret_arn" {
  type        = string
  description = "ARN of the SecureString parameter holding the cluster join token. The server generates the value on first boot; Terraform never sees it."
}

variable "etcd_snapshot_bucket_name" {
  type        = string
  description = "Name of the versioned, encrypted S3 bucket created for hourly etcd snapshots."
}

variable "etcd_snapshot_retention" {
  type        = number
  description = "Snapshots kept. Hourly snapshots for 7 days is 168 (PRD s9)."
  default     = 168
}

variable "oidc_bucket_name" {
  type        = string
  description = "Name of the S3 bucket that holds the OIDC discovery document and JWKS behind CloudFront."
}

variable "psa_exempt_namespaces" {
  type        = list(string)
  description = "Namespaces exempt from the default 'restricted' Pod Security Admission level (platform add-ons that need privileges)."
  default = [
    "kube-system",
    "argocd",
    "cert-manager",
    "external-secrets",
    "keda",
    "observability",
    "autoscaler",
  ]
}

variable "ecr_credential_provider_url" {
  type        = string
  description = "Download URL of the arm64 ecr-credential-provider binary, for AMIs that do not bake it. Null when the AMI already has /usr/local/bin/ecr-credential-provider."
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
