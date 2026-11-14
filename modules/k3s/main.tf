terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    aws    = { source = "hashicorp/aws", version = ">= 6.0" }
    random = { source = "hashicorp/random", version = ">= 3.6" }
  }
}

locals {
  cluster_name     = var.name
  goarch           = var.config.arch == "arm64" ? "arm64" : "amd64"
  zone_name        = "${var.name}.k3s.internal"
  server_fqdn      = "server.${local.zone_name}"
  server_node_name = "${var.name}-server"
  token_param      = "${var.ssm_parameter_prefix}/k3s/${var.region}/node-token"

  ecr_credential_provider_url = "https://artifacts.k8s.io/binaries/cloud-provider-aws/${var.config.ecr_credential_provider_version}/linux/${local.goarch}/ecr-credential-provider-linux-${local.goarch}"

  ami_id = coalesce(var.config.ami_id, data.aws_ssm_parameter.al2023.insecure_value)

  common_tpl_vars = {
    region                      = var.region
    token_param                 = local.token_param
    server_fqdn                 = local.server_fqdn
    k3s_version                 = var.config.version
    ecr_credential_provider_url = local.ecr_credential_provider_url
  }
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${var.config.arch}"
}

# ------------------------------------------------------------------ join token
resource "random_password" "token" {
  length  = 64
  special = false
}

resource "aws_ssm_parameter" "token" {
  #checkov:skip=CKV_AWS_337:SecureString with the AWS-managed aws/ssm key; a CMK per region is not justified
  name  = local.token_param
  type  = "SecureString"
  value = random_password.token.result
  tags  = var.tags
}

# ------------------------------------------------------------------ server discovery (private DNS)
# The server writes its current private IP here on every boot, so agents keep
# finding it after the server ASG replaces the instance.
resource "aws_route53_zone" "this" {
  name          = local.zone_name
  force_destroy = true
  vpc {
    vpc_id = var.vpc_id
  }
  tags = var.tags
}

# ------------------------------------------------------------------ security group
resource "aws_security_group" "nodes" {
  name        = "${var.name}-k3s-nodes"
  description = "k3s server + agents"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-k3s-nodes" })
}

resource "aws_vpc_security_group_ingress_rule" "self" {
  security_group_id            = aws_security_group.nodes.id
  referenced_security_group_id = aws_security_group.nodes.id
  ip_protocol                  = "-1"
  description                  = "intra-cluster (API, kubelet, flannel VXLAN)"
}

resource "aws_vpc_security_group_ingress_rule" "api" {
  for_each          = toset(var.config.api_ingress_cidrs)
  security_group_id = aws_security_group.nodes.id
  cidr_ipv4         = each.value
  from_port         = 6443
  to_port           = 6443
  ip_protocol       = "tcp"
  description       = "kube-apiserver"
}

resource "aws_vpc_security_group_egress_rule" "all" {
  description       = "Nodes to internet (images, AI APIs) - outbound only"
  security_group_id = aws_security_group.nodes.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ------------------------------------------------------------------ server persistent data volume
# Holds /var/lib/rancher and /etc/rancher (SQLite datastore, certs, node password),
# re-attached to whichever instance the server ASG launches.
resource "aws_ebs_volume" "server_data" {
  #checkov:skip=CKV_AWS_189:encrypted with the AWS-managed EBS key; a CMK per region is not justified
  availability_zone = var.server_az
  size              = var.config.server_data_volume_gb
  type              = "gp3"
  encrypted         = true
  tags = merge(var.tags, {
    Name          = "${var.name}-k3s-server-data"
    K3sServerData = var.name
  })
}

resource "aws_iam_role" "dlm" {
  name = "${var.name}-k3s-dlm"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "dlm.amazonaws.com" }
    }]
  })
  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "server_data" {
  description        = "${var.name} k3s server data daily snapshots"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      K3sServerData = var.name
    }

    schedule {
      name = "daily"
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }
      retain_rule {
        count = var.config.server_snapshot_retain_count
      }
      copy_tags = true
    }
  }

  tags = var.tags
}

# ------------------------------------------------------------------ launch templates
resource "aws_launch_template" "server" {
  #checkov:skip=CKV_AWS_341:hop limit 2 is required so pods (cluster-autoscaler, NTH, ECR credential provider) can reach IMDSv2; tokens stay required
  name_prefix   = "${var.name}-k3s-server-"
  image_id      = local.ami_id
  instance_type = var.config.server_instance_type
  user_data = base64encode(templatefile("${path.module}/templates/server.sh.tftpl", merge(local.common_tpl_vars, {
    cluster_name                     = local.cluster_name
    server_node_name                 = local.server_node_name
    data_volume_id                   = aws_ebs_volume.server_data.id
    hosted_zone_id                   = aws_route53_zone.this.zone_id
    disable_components               = var.config.disable_components
    extra_args                       = var.config.extra_server_args
    datastore_endpoint_ssm_param     = var.config.datastore_endpoint_ssm_param
    autoscaler_chart_version         = var.config.autoscaler_chart_version
    scale_down_utilization_threshold = var.config.scale_down_utilization_threshold
    scale_down_unneeded_time         = var.config.scale_down_unneeded_time
    install_nth                      = var.config.install_node_termination_handler
    nth_chart_version                = var.config.nth_chart_version
    stale_node_gc_minutes            = var.config.stale_node_gc_minutes
  })))

  iam_instance_profile {
    arn = aws_iam_instance_profile.server.arn
  }

  network_interfaces {
    associate_public_ip_address = var.assign_public_ip
    security_groups             = [aws_security_group.nodes.id]
    delete_on_termination       = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # pods (cluster-autoscaler, NTH) need IMDS
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.config.server_root_volume_gb
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(var.tags, { Name = "${var.name}-k3s-server", K3sRole = "server" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(var.tags, { Name = "${var.name}-k3s-server-root" })
  }

  tags = var.tags
}

resource "aws_launch_template" "agent" {
  #checkov:skip=CKV_AWS_341:hop limit 2 is required so pods (cluster-autoscaler, NTH, ECR credential provider) can reach IMDSv2; tokens stay required
  name_prefix = "${var.name}-k3s-agent-"
  image_id    = local.ami_id
  user_data = base64encode(templatefile("${path.module}/templates/agent.sh.tftpl", merge(local.common_tpl_vars, {
    extra_args = var.config.extra_agent_args
  })))

  iam_instance_profile {
    arn = aws_iam_instance_profile.agent.arn
  }

  network_interfaces {
    associate_public_ip_address = var.assign_public_ip
    security_groups             = [aws_security_group.nodes.id]
    delete_on_termination       = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.config.agent_root_volume_gb
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(var.tags, { Name = "${var.name}-k3s-agent", K3sRole = "agent" })
  }

  tags = var.tags
}

# ------------------------------------------------------------------ workload manifests
# CI renders Kong, Valkey and the apps (Helm) into plain manifests, uploads them
# here and has the server copy them into k3s' auto-deploy directory via SSM.
module "manifests_bucket" {
  source = "../private-bucket"
  name   = "${var.name}-k3s-${var.account_id}"
  tags   = var.tags
}

# ------------------------------------------------------------------ server ASG (1 node, On-Demand, self-healing)
resource "aws_autoscaling_group" "server" {
  name                      = "${var.name}-k3s-server"
  min_size                  = 1
  max_size                  = 1
  desired_capacity          = 1
  vpc_zone_identifier       = [var.subnet_ids[0]]
  target_group_arns         = var.target_group_arns
  health_check_type         = "EC2"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }

  # Not tagged for cluster-autoscaler discovery: CA must never touch the server.
  tag {
    key                 = "Name"
    value               = "${var.name}-k3s-server"
    propagate_at_launch = true
  }

  dynamic "tag" {
    for_each = var.tags
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    ignore_changes = [desired_capacity, min_size, max_size] # scheduled actions may change these
  }

  # Agents need the server's DNS record + token before they can join.
  depends_on = [aws_ssm_parameter.token, aws_iam_role_policy.server]
}

# ------------------------------------------------------------------ agent ASG (autoscaled, 50% Spot)
resource "aws_autoscaling_group" "agent" {
  name                      = "${var.name}-k3s-agents"
  min_size                  = var.config.agent_min
  max_size                  = var.config.agent_max
  desired_capacity          = var.config.agent_min
  vpc_zone_identifier       = var.subnet_ids
  target_group_arns         = var.target_group_arns
  health_check_type         = "EC2"
  health_check_grace_period = 300
  capacity_rebalance        = true

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = var.config.agent_on_demand_base
      on_demand_percentage_above_base_capacity = var.config.agent_on_demand_pct_above_base
      spot_allocation_strategy                 = var.config.agent_spot_allocation_strategy
    }

    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.agent.id
        version            = aws_launch_template.agent.latest_version
      }

      dynamic "override" {
        for_each = var.config.agent_instance_types
        content {
          instance_type = override.value
        }
      }
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.name}-k3s-agent"
    propagate_at_launch = true
  }

  tag {
    key                 = "k8s.io/cluster-autoscaler/enabled"
    value               = "true"
    propagate_at_launch = false
  }

  tag {
    key                 = "k8s.io/cluster-autoscaler/${local.cluster_name}"
    value               = "owned"
    propagate_at_launch = false
  }

  # Lets CA scale up from 0 for pods selecting these labels.
  tag {
    key                 = "k8s.io/cluster-autoscaler/node-template/label/role"
    value               = "agent"
    propagate_at_launch = false
  }

  dynamic "tag" {
    for_each = var.tags
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    ignore_changes = [desired_capacity] # owned by cluster-autoscaler
  }

  depends_on = [aws_autoscaling_group.server, aws_iam_role_policy.agent]
}

# ------------------------------------------------------------------ off-hours schedule (dev/prep)
resource "aws_autoscaling_schedule" "agent_down" {
  count                  = var.schedule.enabled ? 1 : 0
  scheduled_action_name  = "off-hours-down"
  autoscaling_group_name = aws_autoscaling_group.agent.name
  recurrence             = var.schedule.scale_down_cron
  time_zone              = var.schedule.timezone
  min_size               = 0
  max_size               = 0
  desired_capacity       = 0
}

resource "aws_autoscaling_schedule" "agent_up" {
  count                  = var.schedule.enabled ? 1 : 0
  scheduled_action_name  = "off-hours-up"
  autoscaling_group_name = aws_autoscaling_group.agent.name
  recurrence             = var.schedule.scale_up_cron
  time_zone              = var.schedule.timezone
  min_size               = var.config.agent_min
  max_size               = var.config.agent_max
  desired_capacity       = var.config.agent_min
}

resource "aws_autoscaling_schedule" "server_down" {
  count                  = var.schedule.enabled ? 1 : 0
  scheduled_action_name  = "off-hours-down"
  autoscaling_group_name = aws_autoscaling_group.server.name
  recurrence             = var.schedule.scale_down_cron
  time_zone              = var.schedule.timezone
  min_size               = 0
  max_size               = 0
  desired_capacity       = 0
}

resource "aws_autoscaling_schedule" "server_up" {
  count                  = var.schedule.enabled ? 1 : 0
  scheduled_action_name  = "off-hours-up"
  autoscaling_group_name = aws_autoscaling_group.server.name
  recurrence             = var.schedule.scale_up_cron
  time_zone              = var.schedule.timezone
  min_size               = 1
  max_size               = 1
  desired_capacity       = 1
}
