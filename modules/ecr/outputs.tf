output "repository_urls" {
  description = "Map of repository name (apps/x, platform/y) to its URL in the source region."
  value       = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

output "repository_arns" {
  description = "List of repository ARNs in the source region (for push permissions)."
  value       = [for r in aws_ecr_repository.this : r.arn]
}

output "registry_id" {
  description = "AWS account ID that owns the registries."
  value       = data.aws_caller_identity.current.account_id
}
