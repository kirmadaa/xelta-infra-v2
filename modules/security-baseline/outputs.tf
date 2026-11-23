output "audit_bucket_name" {
  description = "Locked archive bucket that receives CloudTrail."
  value       = aws_s3_bucket.audit.id
}

output "audit_kms_key_arn" {
  description = "KMS key that encrypts the audit archive and Config delivery."
  value       = aws_kms_key.audit.arn
}

output "trail_arn" {
  description = "ARN of the multi-region CloudTrail trail."
  value       = aws_cloudtrail.this.arn
}

output "guardduty_detector_ids" {
  description = "GuardDuty detector IDs per region."
  value = {
    "ap-south-1" = module.regional_aps1.guardduty_detector_id
    "eu-north-1" = module.regional_eun1.guardduty_detector_id
    "us-east-2"  = module.regional_use2.guardduty_detector_id
  }
}
