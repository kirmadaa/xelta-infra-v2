output "asg_name" {
  description = "Name of the single-instance Auto Scaling group."
  value       = aws_autoscaling_group.this.name
}

output "asg_arn" {
  description = "ARN of the Auto Scaling group."
  value       = aws_autoscaling_group.this.arn
}

output "fixed_private_ip" {
  description = "Fixed private IP address of the node."
  value       = var.fixed_private_ip
}

output "availability_zone" {
  description = "Availability zone of the node and its data volume."
  value       = local.az
}

output "data_volume_id" {
  description = "ID of the persistent data volume."
  value       = aws_ebs_volume.data.id
}

output "instance_role_name" {
  description = "Name of the instance IAM role."
  value       = aws_iam_role.this.name
}

output "instance_role_arn" {
  description = "ARN of the instance IAM role."
  value       = aws_iam_role.this.arn
}
