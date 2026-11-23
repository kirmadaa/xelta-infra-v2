output "function_name" {
  description = "Name of the Spot fallback Lambda function."
  value       = aws_lambda_function.spot_fallback.function_name
}

output "function_arn" {
  description = "ARN of the Spot fallback Lambda function."
  value       = aws_lambda_function.spot_fallback.arn
}
