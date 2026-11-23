output "oidc_provider_arn" {
  description = "ARN of the GitHub Actions OIDC provider."
  value       = local.oidc_provider_arn
}

output "permission_boundary_arn" {
  description = "ARN of the permission boundary that must be attached to every role Terraform creates."
  value       = aws_iam_policy.boundary.arn
}

output "plan_role_arn" {
  description = "ARN of the read-only Terraform plan role."
  value       = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  description = "ARN of the Terraform apply role."
  value       = aws_iam_role.apply.arn
}

output "build_role_arn" {
  description = "ARN of the image build-and-push role."
  value       = aws_iam_role.build.arn
}

output "ecs_deploy_role_arn" {
  description = "ARN of the ECS deployment role."
  value       = aws_iam_role.ecs_deploy.arn
}
