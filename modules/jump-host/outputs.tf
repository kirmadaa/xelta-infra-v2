output "instance_id" {
  description = "Instance ID to pass to `aws ssm start-session --target`."
  value       = aws_instance.this.id
}

output "security_group_id" {
  description = "Security group of the jump host; the k3s server allows the API from it."
  value       = aws_security_group.this.id
}
