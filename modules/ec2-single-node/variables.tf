# -----------------------------------------------------------------------------
# modules/ec2-single-node/variables.tf
# An Auto Scaling group of exactly one instance with a persistent encrypted data
# volume and a fixed private address, both re-acquired by user data when the
# group replaces the instance (PRD s9, s19).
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

variable "component" {
  type        = string
  description = "Component label used in resource names and tags (e.g. k3s-server)."
}

variable "ami_id" {
  type        = string
  description = "AMI ID for the instance. Must match the instance architecture."
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type (e.g. r8g.xlarge)."
}

variable "subnet_id" {
  type        = string
  description = "Subnet in which the instance runs. Its AZ is where the data volume lives."
}

variable "fixed_private_ip" {
  type        = string
  description = "Fixed private IPv4 address inside subnet_id, assigned to the instance's primary network interface."
}

variable "security_group_ids" {
  type        = list(string)
  description = "Security group IDs attached to the instance."
}

variable "permissions_boundary_arn" {
  type        = string
  description = "Permission boundary attached to the instance role."
}

variable "additional_policy_arns" {
  type        = list(string)
  description = "Managed policy ARNs attached to the instance role in addition to SSM Session Manager access."
  default     = []
}

variable "attach_additional_policy" {
  type        = bool
  description = "Attach additional_policy_json. A separate flag because the policy usually references resources created in the same apply, so its value is unknown at plan time and cannot drive count."
  default     = false
}

variable "additional_policy_json" {
  type        = string
  description = "Optional inline policy (JSON) for component-specific permissions."
  default     = null
}

variable "root_volume_size" {
  type        = number
  description = "Size in GiB of the root EBS volume."
  default     = 30
}

variable "data_volume_size" {
  type        = number
  description = "Size in GiB of the persistent data volume."
}

variable "data_volume_iops" {
  type        = number
  description = "Provisioned IOPS of the gp3 data volume."
  default     = 3000
}

variable "data_volume_throughput" {
  type        = number
  description = "Provisioned throughput in MiB/s of the gp3 data volume."
  default     = 125
}

variable "data_mount_path" {
  type        = string
  description = "Directory where the data volume is mounted."
}

variable "kms_key_arn" {
  type        = string
  description = "KMS key ARN that encrypts the root and data volumes."
}

variable "user_data" {
  type        = string
  description = "Shell script run after the data volume is mounted. It receives no secrets; fetch them from Parameter Store (SecureString) at boot."
}

variable "health_check_grace_period" {
  type        = number
  description = "Seconds after launch before ASG health checks can replace the instance."
  default     = 600
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}

variable "spot_instance_types" {
  type        = list(string)
  description = "Run the node on Spot, on any of these types (same architecture as ami_id). Empty runs instance_type on-demand. After an interruption the group launches a replacement that takes the data volume and fixed IP back, so data survives but the node is away for a few minutes."
  default     = []
}

variable "associate_public_ip_address" {
  type        = bool
  description = "Give the node a public address at launch. Only for a node in a public subnet, which needs one to reach the AWS APIs."
  default     = false
}

variable "spot_allocation_strategy" {
  type        = string
  description = "How the group chooses among spot_instance_types. lowest-price is cheapest but is interrupted more often."
  default     = "price-capacity-optimized"
}

variable "replace_on_change" {
  type        = bool
  description = "Replace the running instance when its launch template or type list changes. The node is down for a few minutes; the data volume and fixed IP are kept."
  default     = false
}
