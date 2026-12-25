output "cluster_id" {
  description = "ECS cluster ID."
  value       = aws_ecs_cluster.this.id
}

output "cluster_arn" {
  description = "ECS cluster ARN."
  value       = aws_ecs_cluster.this.arn
}

output "cluster_name" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.this.name
}

output "namespace_id" {
  description = "Cloud Map private DNS namespace ID."
  value       = aws_service_discovery_private_dns_namespace.this.id
}

output "namespace_name" {
  description = "Cloud Map private DNS namespace name."
  value       = aws_service_discovery_private_dns_namespace.this.name
}

output "env_bucket_name" {
  description = "Name of the S3 bucket that holds ECS environment files."
  value       = aws_s3_bucket.env.id
}

output "env_bucket_arn" {
  description = "ARN of the S3 bucket that holds ECS environment files."
  value       = aws_s3_bucket.env.arn
}

output "namespace_hosted_zone_id" {
  description = "Route 53 zone behind the Cloud Map namespace, for associating further VPCs."
  value       = aws_service_discovery_private_dns_namespace.this.hosted_zone
}
