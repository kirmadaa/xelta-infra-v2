output "bootstrap_bucket_name" {
  description = "Bucket holding the rendered bootstrap manifests."
  value       = aws_s3_bucket.bootstrap.id
}

output "ssm_document_name" {
  description = "SSM Command document that applies the bootstrap; re-run it to re-apply on demand."
  value       = aws_ssm_document.apply.name
}

output "addon_role_arns" {
  description = "Map of add-on name to IRSA role ARN."
  value       = { for k, m in module.addon_role : k => m.role_arn }
}
