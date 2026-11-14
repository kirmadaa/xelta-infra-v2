output "vpc_id" {
  value = module.network.vpc_id
}

output "vpc_cidr" {
  value = module.network.vpc_cidr
}

output "route_table_ids" {
  value = module.network.route_table_ids
}

output "public_subnet_ids" {
  value = module.network.public_subnet_ids
}

output "private_subnet_ids" {
  value = module.network.private_subnet_ids
}

output "ecs_cluster_name" {
  value = module.ecs.cluster_name
}

output "alb_dns_name" {
  value = module.ecs.alb_dns_name
}

output "alb_zone_id" {
  value = module.ecs.alb_zone_id
}

output "ecs_tasks_security_group_id" {
  value = module.ecs.tasks_security_group_id
}

output "ecr_repository_urls" {
  value = { for k, v in aws_ecr_repository.this : k => v.repository_url }
}

output "k3s_cluster_name" {
  value = module.k3s.cluster_name
}

output "k3s_server_fqdn" {
  value = module.k3s.server_fqdn
}

output "k3s_server_asg_name" {
  value = module.k3s.server_asg_name
}

output "k3s_agent_asg_name" {
  value = module.k3s.agent_asg_name
}

output "k3s_security_group_id" {
  value = module.k3s.security_group_id
}
