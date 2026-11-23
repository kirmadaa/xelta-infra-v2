output "service_name" {
  description = "Kong ECS service name."
  value       = module.service.service_name
}

output "task_definition_family" {
  description = "Kong task definition family."
  value       = module.service.task_definition_family
}

output "config_bucket_name" {
  description = "Bucket holding the Kong declarative configuration."
  value       = aws_s3_bucket.config.id
}

output "config_bucket_arn" {
  description = "ARN of the Kong configuration bucket."
  value       = aws_s3_bucket.config.arn
}

output "task_role_arn" {
  description = "ARN of the Kong task role."
  value       = module.service.task_role_arn
}
