output "asg_name" {
  description = "Auto Scaling group that holds the node."
  value       = module.node.asg_name
}

output "private_ip" {
  description = "Fixed private IP of the node."
  value       = var.fixed_private_ip
}

output "postgres_host" {
  description = "Name of this region's PostgreSQL."
  value       = aws_route53_record.local["pg-regional"].name
}

output "security_group_id" {
  description = "Security group of the node."
  value       = aws_security_group.this.id
}
