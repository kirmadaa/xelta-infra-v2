output "private_app_subnet_ids" {
  description = "IDs of the private app subnets."
  value       = aws_subnet.app[*].id
}

output "private_k8s_subnet_ids" {
  description = "IDs of the private Kubernetes subnets."
  value       = aws_subnet.k8s[*].id
}

output "private_k8s_subnet_cidrs" {
  description = "CIDRs of the private Kubernetes subnets."
  value       = aws_subnet.k8s[*].cidr_block
}

output "route_table_id" {
  description = "ID of the route table shared by the private subnets."
  value       = aws_route_table.private.id
}
