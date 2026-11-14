variable "name" {
  description = "Resource name prefix, e.g. xelta-prod-aps1. Also used as the k3s cluster name for autoscaler discovery."
  type        = string
}

variable "region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  description = "Workload subnets for agents. The server is pinned to the first one (its data volume is AZ-bound)."
  type        = list(string)
}

variable "server_az" {
  description = "AZ of subnet_ids[0]."
  type        = string
}

variable "assign_public_ip" {
  type = bool
}

variable "ssm_parameter_prefix" {
  type = string
}

variable "schedule" {
  type = object({
    enabled         = bool
    timezone        = string
    scale_down_cron = string
    scale_up_cron   = string
  })
}

variable "config" {
  description = "Resolved k3s settings (see live/variables.tf var.k3s for documentation of each field)."
  type = object({
    version                          = string
    arch                             = string
    ami_id                           = string
    server_instance_type             = string
    server_root_volume_gb            = number
    server_data_volume_gb            = number
    server_snapshot_retain_count     = number
    agent_instance_types             = list(string)
    agent_min                        = number
    agent_max                        = number
    agent_on_demand_base             = number
    agent_on_demand_pct_above_base   = number
    agent_spot_allocation_strategy   = string
    agent_root_volume_gb             = number
    disable_components               = list(string)
    extra_server_args                = list(string)
    extra_agent_args                 = list(string)
    api_ingress_cidrs                = list(string)
    datastore_endpoint_ssm_param     = string
    autoscaler_chart_version         = string
    scale_down_utilization_threshold = number
    scale_down_unneeded_time         = string
    install_node_termination_handler = bool
    nth_chart_version                = string
    ecr_credential_provider_version  = string
    stale_node_gc_minutes            = number
  })
}

variable "tags" {
  type    = map(string)
  default = {}
}
