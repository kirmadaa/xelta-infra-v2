output "cluster_name" {
  value = local.cluster_name
}

output "server_fqdn" {
  value = local.server_fqdn
}

output "server_asg_name" {
  value = aws_autoscaling_group.server.name
}

output "agent_asg_name" {
  value = aws_autoscaling_group.agent.name
}

output "security_group_id" {
  value = aws_security_group.nodes.id
}

output "server_role_arn" {
  value = aws_iam_role.server.arn
}

output "agent_role_name" {
  description = "Attach extra policies here if k3s workloads need AWS access (all pods on agents share this role)."
  value       = aws_iam_role.agent.name
}

output "token_ssm_parameter" {
  value = aws_ssm_parameter.token.name
}

output "server_data_volume_id" {
  value = aws_ebs_volume.server_data.id
}
