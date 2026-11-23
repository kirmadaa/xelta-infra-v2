output "zone_id" {
  description = "ID of the private hosted zone."
  value       = aws_route53_zone.this.zone_id
}

output "zone_name" {
  description = "Name of the private hosted zone (<region>.platform.internal)."
  value       = aws_route53_zone.this.name
}

output "record_fqdns" {
  description = "Map of record key to fully-qualified name."
  value       = { for k, r in aws_route53_record.this : k => r.fqdn }
}
