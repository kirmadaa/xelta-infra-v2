output "cluster_name" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.this.name
}

output "alb_dns_name" {
  description = "Public DNS name of the ALB."
  value       = aws_lb.this.dns_name
}

output "alb_zone_id" {
  description = "Route 53 hosted zone ID of the ALB (for alias records)."
  value       = aws_lb.this.zone_id
}

output "alb_security_group_id" {
  description = "Security group attached to the ALB."
  value       = aws_security_group.alb.id
}

output "tasks_security_group_id" {
  description = "Security group attached to every ECS task."
  value       = aws_security_group.tasks.id
}

output "service_names" {
  description = "ECS service names keyed by service key."
  value       = { for k, v in aws_ecs_service.service : k => v.name }
}

output "task_role_arns" {
  description = "IAM task role ARN per service (attach app permissions here)."
  value       = { for k, v in aws_iam_role.task : k => v.arn }
}

output "kong_target_group_arns" {
  description = "Kong NodePort target group (edge mode \"kong\"), for the k3s ASGs; empty otherwise."
  value       = aws_lb_target_group.kong[*].arn
}

output "env_bucket" {
  description = "Per-region bucket holding <service>.env files (null if no service uses env_file)."
  value       = one(module.env_bucket[*].id)
}

output "service_discovery_namespace" {
  description = "Cloud Map namespace name."
  value       = aws_service_discovery_private_dns_namespace.this.name
}
