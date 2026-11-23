# -----------------------------------------------------------------------------
# modules/security-baseline/variables.tf  (PRD s15 "Controls", s25 audit trail)
# Account-level audit and detective controls: multi-region CloudTrail into a
# locked archive bucket, GuardDuty and Security Hub in all three regions with
# findings aggregated in ap-south-1, a cost-limited AWS Config, and the account
# guardrails (S3 public access block, password policy).
# -----------------------------------------------------------------------------

variable "org" {
  type        = string
  description = "Organisation short-name (e.g. xelta)."
}

variable "env" {
  type        = string
  description = "Environment whose account is baselined (prod, dev). Prep shares the prod account."
}

variable "audit_retention_years" {
  type        = number
  description = "Years audit logs are retained under Object Lock (PRD s25: 6 years)."
  default     = 6
}

variable "object_lock_mode" {
  type        = string
  description = "GOVERNANCE (privileged users can shorten) or COMPLIANCE (nobody can, irreversible). Use COMPLIANCE in production once retention is signed off."
  default     = "GOVERNANCE"

  validation {
    condition     = contains(["GOVERNANCE", "COMPLIANCE"], var.object_lock_mode)
    error_message = "object_lock_mode must be GOVERNANCE or COMPLIANCE."
  }
}

variable "config_resource_types" {
  type        = list(string)
  description = "Resource types AWS Config records."
  default = [
    "AWS::EC2::SecurityGroup",
    "AWS::EC2::VPC",
    "AWS::EC2::Subnet",
    "AWS::EC2::RouteTable",
    "AWS::EC2::NetworkAcl",
    "AWS::EC2::VPCPeeringConnection",
    "AWS::S3::Bucket",
    "AWS::KMS::Key",
    "AWS::ECS::Cluster",
  ]
}

variable "password_minimum_length" {
  type        = number
  description = "Minimum IAM password length for any console users (SSO is the norm; this is the guardrail)."
  default     = 16
}

variable "tags" {
  type        = map(string)
  description = "Additional tags merged onto every resource."
  default     = {}
}
