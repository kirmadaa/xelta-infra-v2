output "server_private_ip" {
  description = "Fixed private IP of the k3s server (Traefik and API address)."
  value       = var.fixed_private_ip
}

output "server_role_name" {
  description = "Name of the server's IAM instance role."
  value       = module.node.instance_role_name
}

output "server_role_arn" {
  description = "ARN of the server's IAM instance role."
  value       = module.node.instance_role_arn
}

output "asg_name" {
  description = "Name of the server Auto Scaling group."
  value       = module.node.asg_name
}

output "availability_zone" {
  description = "Availability zone of the server and its data volume."
  value       = module.node.availability_zone
}

output "oidc_issuer_url" {
  description = "Public issuer URL of the cluster's service-account tokens."
  value       = local.oidc_issuer_url
}

output "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider for the cluster (trusted by IRSA roles)."
  value       = aws_iam_openid_connect_provider.cluster.arn
}

output "etcd_snapshot_bucket_name" {
  description = "Bucket that receives hourly etcd snapshots."
  value       = aws_s3_bucket.snapshots.id
}

output "etcd_snapshot_bucket_arn" {
  description = "ARN of the etcd snapshot bucket."
  value       = aws_s3_bucket.snapshots.arn
}
