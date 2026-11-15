locals {
  region_modules = merge(
    { for m in module.ap_south_1 : "ap-south-1" => m },
    { for m in module.eu_central_1 : "eu-central-1" => m },
    { for m in module.eu_west_3 : "eu-west-3" => m },
    { for m in module.us_east_1 : "us-east-1" => m },
    { for m in module.us_east_2 : "us-east-2" => m },
  )
}

output "regions" {
  description = "Per-region endpoints and identifiers."
  value = {
    for r, m in local.region_modules : r => {
      vpc_id              = m.vpc_id
      vpc_cidr            = m.vpc_cidr
      public_subnet_ids   = m.public_subnet_ids
      private_subnet_ids  = m.private_subnet_ids
      alb_dns_name        = m.alb_dns_name
      ecs_cluster         = m.ecs_cluster_name
      k3s_cluster         = m.k3s_cluster_name
      k3s_server_fqdn     = m.k3s_server_fqdn
      k3s_server_asg      = m.k3s_server_asg_name
      k3s_agent_asg       = m.k3s_agent_asg_name
      k3s_security_group  = m.k3s_security_group_id
      ecs_tasks_sec_group = m.ecs_tasks_security_group_id
      ecr_repository_urls = m.ecr_repository_urls
      ecs_env_bucket      = m.env_bucket
      ecs_namespace       = m.service_discovery_namespace
      acm_status          = m.acm_certificate_status
    }
  }
}

output "ssm_parameter_prefix" {
  description = "SSM path under which this environment's app secrets must be created."
  value       = local.ssm_prefix
}

output "acm_validation_records" {
  description = "Add these at your DNS (Cloudflare: CNAME, DNS only) so ACM validates and renews the ALB certificates. ACM uses the same record for a domain in every region of an account."
  value = distinct(flatten([
    for r, m in local.region_modules : [for d, rec in m.acm_validation_records : merge(rec, { domain = d })]
  ]))
}
