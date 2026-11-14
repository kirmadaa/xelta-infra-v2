output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_zone_id" {
  value = aws_lb.this.zone_id
}

output "alb_security_group_id" {
  value = aws_security_group.alb.id
}

output "tasks_security_group_id" {
  value = aws_security_group.tasks.id
}

output "service_names" {
  value = { for k, v in aws_ecs_service.service : k => v.name }
}

output "task_role_arns" {
  value = { for k, v in aws_iam_role.task : k => v.arn }
}
