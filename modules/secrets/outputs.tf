output "secret_arns" {
  description = "Map of secret key to the ARN of its SecureString parameter."
  value       = local.arns
}

output "secret_names" {
  description = "Map of secret key to the parameter name (/platform/secret/<env>/<region>/<key>)."
  value       = local.names
}
