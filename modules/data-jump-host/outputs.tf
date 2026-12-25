output "public_ip" {
  description = "Public address of the host."
  value       = aws_eip.jump.public_ip
}

output "subnet_cidr" {
  description = "Subnet that holds only this host, which the databases admit."
  value       = local.subnet_cidr
}

output "asg_name" {
  description = "Auto Scaling group that holds the host."
  value       = module.node.asg_name
}
