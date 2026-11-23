output "data_key_arn" {
  description = "ARN of the data-at-rest CMK (EBS, S3 data buckets, ECR)."
  value       = aws_kms_key.data.arn
}

output "data_key_id" {
  description = "Key ID of the data-at-rest CMK."
  value       = aws_kms_key.data.key_id
}

output "logs_key_arn" {
  description = "ARN of the logs CMK (CloudWatch Logs, flow logs, access logs)."
  value       = aws_kms_key.logs.arn
}

output "secrets_key_arn" {
  description = "ARN of the CMK that encrypts Secrets Manager secrets and SSM SecureStrings."
  value       = aws_kms_key.secrets.arn
}

output "state_key_arn" {
  description = "ARN of the CMK that encrypts Terraform state buckets."
  value       = aws_kms_key.state.arn
}

output "key_arns" {
  description = "Map of key purpose to CMK ARN."
  value = {
    data    = aws_kms_key.data.arn
    logs    = aws_kms_key.logs.arn
    secrets = aws_kms_key.secrets.arn
    state   = aws_kms_key.state.arn
  }
}
