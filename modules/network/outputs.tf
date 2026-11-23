output "vpc_id" {
  description = "ID of the regional VPC."
  value       = aws_vpc.this.id
}

output "vpc_cidr_block" {
  description = "Primary IPv4 CIDR block of the VPC."
  value       = aws_vpc.this.cidr_block
}

output "availability_zones" {
  description = "Availability zone names used by the subnets, in subnet index order."
  value       = aws_subnet.private_k8s[*].availability_zone
}

output "public_subnet_ids" {
  description = "Public subnet IDs (ALB, NAT gateway), one per AZ."
  value       = aws_subnet.public[*].id
}

output "private_app_subnet_ids" {
  description = "Private application subnet IDs (Fargate task ENIs), one per AZ."
  value       = aws_subnet.private_app[*].id
}

output "private_k8s_subnet_ids" {
  description = "Private Kubernetes subnet IDs (k3s server and agents), one per AZ."
  value       = aws_subnet.private_k8s[*].id
}

output "private_k8s_subnet_cidrs" {
  description = "CIDR blocks of the private Kubernetes subnets, one per AZ."
  value       = aws_subnet.private_k8s[*].cidr_block
}

output "private_data_subnet_ids" {
  description = "Private data subnet IDs (database and cache nodes managed by the data repository), one per AZ."
  value       = aws_subnet.private_data[*].id
}

output "private_route_table_ids" {
  description = "Route table IDs of the private tiers (app, k8s, data); peering routes are installed here."
  value = [
    aws_route_table.private_app.id,
    aws_route_table.private_k8s.id,
    aws_route_table.private_data.id,
  ]
}

output "nat_gateway_id" {
  description = "ID of the regional NAT gateway."
  value       = aws_nat_gateway.this.id
}

output "nat_gateway_public_ip" {
  description = "Elastic IP of the NAT gateway (the only egress address of the region)."
  value       = aws_eip.nat.public_ip
}

output "flow_logs_bucket_arn" {
  description = "ARN of the VPC flow log bucket, or null when flow logs are disabled."
  value       = var.enable_flow_logs ? aws_s3_bucket.flow_logs[0].arn : null
}
