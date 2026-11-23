output "asg_name" {
  description = "Name of the agent Auto Scaling group (Cluster Autoscaler discovers it by tag)."
  value       = aws_autoscaling_group.agent.name
}

output "asg_arn" {
  description = "ARN of the agent Auto Scaling group."
  value       = aws_autoscaling_group.agent.arn
}

output "agent_role_name" {
  description = "Name of the agent instance role."
  value       = aws_iam_role.agent.name
}

output "nth_queue_arn" {
  description = "ARN of the SQS queue read by the Node Termination Handler."
  value       = aws_sqs_queue.nth.arn
}

output "nth_queue_url" {
  description = "URL of the SQS queue read by the Node Termination Handler."
  value       = aws_sqs_queue.nth.url
}

output "scale_out_topic_arn" {
  description = "SNS topic the utilisation alert publishes to; the Lambda raises the ASG by one."
  value       = aws_sns_topic.scale_out.arn
}
