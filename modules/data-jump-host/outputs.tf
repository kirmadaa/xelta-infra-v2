output "public_ip" {
  description = "Public address of the host."
  value       = aws_eip.jump.public_ip
}

output "private_ip" {
  description = "Fixed private address, which the databases admit."
  value       = local.private_ip
}

output "instance_id" {
  description = "Instance ID, for Session Manager."
  value       = aws_instance.jump.id
}
