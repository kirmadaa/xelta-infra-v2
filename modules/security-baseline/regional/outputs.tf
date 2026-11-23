output "guardduty_detector_id" {
  description = "GuardDuty detector ID in this region."
  value       = aws_guardduty_detector.this.id
}

output "securityhub_arn" {
  description = "Security Hub account ARN in this region (the aggregator depends on it)."
  value       = aws_securityhub_account.this.arn
}
