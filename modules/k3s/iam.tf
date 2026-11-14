data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

locals {
  managed_node_policies = [
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",       # Session Manager access, no SSH
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly", # ECR pulls via kubelet credential provider
  ]

  read_params = concat(
    [aws_ssm_parameter.token.arn],
    var.config.datastore_endpoint_ssm_param == null ? [] : [
      "arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.config.datastore_endpoint_ssm_param}"
    ]
  )
}

# ------------------------------------------------------------------ server
resource "aws_iam_role" "server" {
  name               = "${var.name}-k3s-server"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "server" {
  for_each   = toset(local.managed_node_policies)
  role       = aws_iam_role.server.name
  policy_arn = each.value
}

data "aws_iam_policy_document" "server" {
  #checkov:skip=CKV_AWS_356:Describe* calls do not support resource scoping; scaling actions are restricted by the cluster-owned ASG tag condition
  statement {
    sid       = "ReadJoinToken"
    actions   = ["ssm:GetParameter"]
    resources = local.read_params
  }

  statement {
    sid       = "AttachDataVolume"
    actions   = ["ec2:AttachVolume", "ec2:DetachVolume"]
    resources = [aws_ebs_volume.server_data.arn, "arn:aws:ec2:${var.region}:${var.account_id}:instance/*"]
  }

  statement {
    sid = "DescribeForBootstrapAndAutoscaler"
    actions = [
      "ec2:DescribeVolumes",
      "ec2:DescribeInstances",
      "ec2:DescribeImages",
      "ec2:DescribeInstanceTypes",
      "ec2:DescribeLaunchTemplateVersions",
      "ec2:GetInstanceTypesFromInstanceRequirements",
      "autoscaling:DescribeAutoScalingGroups",
      "autoscaling:DescribeAutoScalingInstances",
      "autoscaling:DescribeLaunchConfigurations",
      "autoscaling:DescribeScalingActivities",
      "autoscaling:DescribeTags",
      "eks:DescribeNodegroup",
    ]
    resources = ["*"]
  }

  statement {
    sid = "ClusterAutoscalerScaleOwnedAsgOnly"
    actions = [
      "autoscaling:SetDesiredCapacity",
      "autoscaling:TerminateInstanceInAutoScalingGroup",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/k8s.io/cluster-autoscaler/${local.cluster_name}"
      values   = ["owned"]
    }
  }

  statement {
    sid       = "PublishServerDns"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = [aws_route53_zone.this.arn]
  }

  statement {
    sid       = "ReadManifests"
    actions   = ["s3:GetObject"]
    resources = ["${module.manifests_bucket.arn}/*"]
  }
}

resource "aws_iam_role_policy" "server" {
  name   = "k3s-server"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.server.json
}

resource "aws_iam_instance_profile" "server" {
  name = "${var.name}-k3s-server"
  role = aws_iam_role.server.name
}

# ------------------------------------------------------------------ agents
resource "aws_iam_role" "agent" {
  name               = "${var.name}-k3s-agent"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "agent" {
  for_each   = toset(local.managed_node_policies)
  role       = aws_iam_role.agent.name
  policy_arn = each.value
}

data "aws_iam_policy_document" "agent" {
  statement {
    sid       = "ReadJoinToken"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.token.arn]
  }
}

resource "aws_iam_role_policy" "agent" {
  name   = "k3s-agent"
  role   = aws_iam_role.agent.id
  policy = data.aws_iam_policy_document.agent.json
}

resource "aws_iam_instance_profile" "agent" {
  name = "${var.name}-k3s-agent"
  role = aws_iam_role.agent.name
}
