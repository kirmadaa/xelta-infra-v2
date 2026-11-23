output "alb_sg_id" {
  description = "Security group ID of the public ALB."
  value       = local.alb_sg_id
}

output "frontend_sg_id" {
  description = "Security group ID of the ECS frontend tasks."
  value       = aws_security_group.frontend.id
}

output "kong_sg_id" {
  description = "Security group ID of the ECS Kong tasks."
  value       = aws_security_group.kong.id
}

output "backend_sg_id" {
  description = "Security group ID of the ECS backend tasks."
  value       = aws_security_group.backend.id
}

output "k3s_server_sg_id" {
  description = "Security group ID of the k3s server."
  value       = aws_security_group.k3s_server.id
}

output "k3s_agent_sg_id" {
  description = "Security group ID of the k3s agents."
  value       = aws_security_group.k3s_agent.id
}

output "cloudflare_prefix_list_id" {
  description = "ID of the Cloudflare managed prefix list, or null when the ALB group is shared."
  value       = local.create_alb ? aws_ec2_managed_prefix_list.cloudflare[0].id : null
}
