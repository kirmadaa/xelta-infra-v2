output "vpc_id" {
  description = "VPC ID."
  value       = module.network.vpc_id
}

output "vpc_cidr" {
  description = "VPC CIDR block."
  value       = module.network.vpc_cidr
}

output "route_table_ids" {
  description = "All route tables (for peering routes)."
  value       = module.network.route_table_ids
}

output "public_subnet_ids" {
  description = "Public subnet IDs."
  value       = module.network.public_subnet_ids
}

output "private_subnet_ids" {
  description = "Private subnet IDs."
  value       = module.network.private_subnet_ids
}

output "ecs_cluster_name" {
  description = "ECS cluster name."
  value       = module.ecs.cluster_name
}

output "alb_dns_name" {
  description = "Public DNS name of the ALB."
  value       = module.ecs.alb_dns_name
}

output "alb_zone_id" {
  description = "Route 53 hosted zone ID of the ALB."
  value       = module.ecs.alb_zone_id
}

output "ecs_tasks_security_group_id" {
  description = "Security group of ECS tasks."
  value       = module.ecs.tasks_security_group_id
}

output "ecr_repository_urls" {
  description = "ECR repository URLs in this region, keyed by repository name."
  value       = { for k, v in aws_ecr_repository.this : k => v.repository_url }
}

output "k3s_cluster_name" {
  description = "k3s cluster name."
  value       = module.k3s.cluster_name
}

output "k3s_server_fqdn" {
  description = "Private DNS name of the k3s API server."
  value       = module.k3s.server_fqdn
}

output "k3s_server_asg_name" {
  description = "Auto Scaling group of the k3s server."
  value       = module.k3s.server_asg_name
}

output "k3s_agent_asg_name" {
  description = "Auto Scaling group of the k3s agents."
  value       = module.k3s.agent_asg_name
}

output "k3s_security_group_id" {
  description = "Security group of k3s nodes."
  value       = module.k3s.security_group_id
}

output "env_bucket" {
  description = "S3 bucket ECS services with env_file = true read <service>.env from (null if none)."
  value       = module.ecs.env_bucket
}

output "service_discovery_namespace" {
  description = "Cloud Map namespace ECS services register in (<service>.<namespace>)."
  value       = module.ecs.service_discovery_namespace
}

output "acm_validation_records" {
  description = "ACM DNS validation CNAMEs for the ALB certificate."
  value       = module.ecs.acm_validation_records
}

output "acm_certificate_status" {
  description = "Status of the managed ALB certificate."
  value       = module.ecs.acm_certificate_status
}

output "k3s_zone_id" {
  description = "Private hosted zone <name>.k3s.internal."
  value       = module.k3s.zone_id
}
