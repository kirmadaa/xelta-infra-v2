output "pool_ids" {
  description = "Map of region short code to Cloudflare pool ID."
  value       = { for k, p in cloudflare_load_balancer_pool.region : k => p.id }
}

output "monitor_id" {
  description = "ID of the shared health monitor."
  value       = cloudflare_load_balancer_monitor.api_health.id
}

output "load_balancer_ids" {
  description = "Map of hostname role (app, api) to load balancer ID."
  value       = { for k, l in cloudflare_load_balancer.public : k => l.id }
}
