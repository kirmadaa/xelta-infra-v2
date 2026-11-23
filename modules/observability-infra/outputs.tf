output "alerts_topic_arn" {
  description = "ARN of the regional alert SNS topic."
  value       = aws_sns_topic.alerts.arn
}

output "alerts_kms_key_arn" {
  description = "ARN of the key that encrypts the alert topic."
  value       = aws_kms_key.alerts.arn
}

output "loki_bucket_name" {
  description = "Bucket for Loki chunks and index."
  value       = aws_s3_bucket.this["loki"].id
}

output "tempo_bucket_name" {
  description = "Bucket for Tempo blocks."
  value       = aws_s3_bucket.this["tempo"].id
}

output "irsa_role_arns" {
  description = "Map of add-on name to IRSA role ARN (loki, tempo, cloudwatch-exporter, prometheus, alertmanager)."
  value       = { for k, m in module.irsa : k => m.role_arn }
}
