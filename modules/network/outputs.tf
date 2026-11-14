output "vpc_id" {
  value = aws_vpc.this.id
}

output "vpc_cidr" {
  value = aws_vpc.this.cidr_block
}

output "azs" {
  value = local.azs
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  value = aws_subnet.private[*].id
}

output "route_table_ids" {
  description = "All route tables (public + private), e.g. for VPC peering routes."
  value       = concat([aws_route_table.public.id], aws_route_table.private[*].id)
}

output "workload_subnet_ids" {
  description = "Subnets where ECS tasks and k3s nodes run."
  value       = var.nat_mode == "none" ? aws_subnet.public[*].id : aws_subnet.private[*].id
}

output "assign_public_ip" {
  description = "Whether workloads need a public IP for egress (true when there is no NAT)."
  value       = var.nat_mode == "none"
}
