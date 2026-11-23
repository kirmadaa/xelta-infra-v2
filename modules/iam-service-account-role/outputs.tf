output "role_arn" {
  description = "ARN of the service-account role; set as the eks.amazonaws.com/role-arn style annotation on the ServiceAccount."
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "Name of the service-account role."
  value       = aws_iam_role.this.name
}
