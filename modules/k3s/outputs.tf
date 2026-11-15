output "cluster_name" {
  description = "k3s cluster name (also the cluster-autoscaler discovery tag)."
  value       = local.cluster_name
}

output "server_fqdn" {
  description = "Private DNS name agents use to reach the API server."
  value       = local.server_fqdn
}

output "server_asg_name" {
  description = "Auto Scaling group running the single k3s server."
  value       = aws_autoscaling_group.server.name
}

output "agent_asg_name" {
  description = "Auto Scaling group running the k3s agents."
  value       = aws_autoscaling_group.agent.name
}

output "security_group_id" {
  description = "Security group shared by all k3s nodes."
  value       = aws_security_group.nodes.id
}

output "server_role_arn" {
  description = "IAM role of the k3s server node."
  value       = aws_iam_role.server.arn
}

output "agent_role_name" {
  description = "Attach extra policies here if k3s workloads need AWS access (all pods on agents share this role)."
  value       = aws_iam_role.agent.name
}

output "token_ssm_parameter" {
  description = "SSM SecureString holding the k3s join token."
  value       = aws_ssm_parameter.token.name
}

output "server_data_volume_id" {
  description = "Persistent EBS volume holding k3s server state."
  value       = aws_ebs_volume.server_data.id
}

output "zone_id" {
  description = "Private hosted zone <name>.k3s.internal (server.<name>.k3s.internal)."
  value       = aws_route53_zone.this.zone_id
}
