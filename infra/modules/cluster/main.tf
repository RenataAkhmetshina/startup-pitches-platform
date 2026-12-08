# Variant cluster = k3s-on-autoscaled-vms:
#   * 1 k3s server (control plane) in app subnet zone a, fixed IP, from a launch template
#   * k3s agents in an Auto Scaling Group (min 2) across the app subnets of both zones,
#     from a launch template that joins the cluster at boot (token read from SSM).

variable "prefix" { type = string }
variable "region" { type = string }
variable "ami_id" { type = string }
variable "instance_type" { type = string }
variable "app_subnet_ids" { type = list(string) }
variable "agent_subnet_ids" { type = list(string) }
variable "security_group_id" { type = string }
variable "instance_profile_name" { type = string }
variable "server_ip" { type = string }
variable "ssm_prefix" { type = string }
variable "k3s_channel" { type = string }
variable "ecr_registry" { type = string }
variable "target_group_arn" { type = string }
variable "agent_min" { type = number }
variable "agent_max" { type = number }
variable "traffic_pattern" { type = string }
variable "node_cpu_target" { type = number }

locals {
  scripts_dir = "${path.module}/../../templates"
  common_vars = {
    PREFIX      = var.prefix
    REGION      = var.region
    SSM_PREFIX  = var.ssm_prefix
    SERVER_IP   = var.server_ip
    K3S_CHANNEL = var.k3s_channel
  }
  tags = { Project = var.prefix }
}

# ---------------- server ----------------
resource "aws_launch_template" "server" {
  name          = "${var.prefix}-k3s-server-lt"
  image_id      = var.ami_id
  instance_type = var.instance_type

  iam_instance_profile { name = var.instance_profile_name }
  # security group is set on aws_instance.server (fixed private_ip + SG in the launch
  # template is rejected by EC2 with InvalidParameterCombination)

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # pods (Fluent Bit, app -> S3) use the node role via IMDSv2
  }

  monitoring { enabled = true }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_type           = "gp3"
      volume_size           = 20
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(templatefile("${local.scripts_dir}/wrapper.sh.tftpl", {
    vars    = merge(local.common_vars, { ECR_REGISTRY = var.ecr_registry, K3S_ROLE = "server" })
    scripts = [file("${local.scripts_dir}/common.sh"), file("${local.scripts_dir}/k3s-server.sh")]
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${var.prefix}-k3s-server", Role = "k3s-server" })
  }
  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags, { Name = "${var.prefix}-k3s-server-root" })
  }
}

resource "aws_instance" "server" {
  subnet_id              = var.app_subnet_ids[0]
  private_ip             = var.server_ip
  vpc_security_group_ids = [var.security_group_id]

  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }

  tags = { Name = "${var.prefix}-k3s-server", Role = "k3s-server" }

  lifecycle {
    # a new launch-template version must NOT silently replace a fixed-IP server (the k3s
    # control plane / a database). Replace on purpose: terraform apply -replace=<address>
    ignore_changes = [ami, launch_template]
  }
}

# ---------------- agents (ASG) ----------------
resource "aws_launch_template" "agent" {
  name          = "${var.prefix}-k3s-agent-lt"
  image_id      = var.ami_id
  instance_type = var.instance_type

  iam_instance_profile { name = var.instance_profile_name }
  vpc_security_group_ids = [var.security_group_id]

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  monitoring { enabled = true } # 1-minute EC2 metrics for the CPU alarm / scaling

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_type           = "gp3"
      volume_size           = 20
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(templatefile("${local.scripts_dir}/wrapper.sh.tftpl", {
    vars    = merge(local.common_vars, { K3S_ROLE = "agent" })
    scripts = [file("${local.scripts_dir}/common.sh"), file("${local.scripts_dir}/k3s-agent.sh")]
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${var.prefix}-k3s-agent", Role = "k3s-agent" })
  }
  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags, { Name = "${var.prefix}-k3s-agent-root" })
  }
}

resource "aws_autoscaling_group" "agents" {
  name                      = "${var.prefix}-k3s-agents"
  min_size                  = var.agent_min
  max_size                  = var.agent_max
  desired_capacity          = var.agent_min
  vpc_zone_identifier       = var.agent_subnet_ids
  target_group_arns         = [var.target_group_arn]
  health_check_type         = "EC2" # app health is handled by Kubernetes; ELB check would kill nodes on a DB outage
  health_check_grace_period = 300
  default_instance_warmup   = 240
  wait_for_capacity_timeout = "15m"

  launch_template {
    id      = aws_launch_template.agent.id
    version = aws_launch_template.agent.latest_version
  }

  # instance_refresh is not used: Learner Lab SCP denies autoscaling:StartInstanceRefresh.
  # After a launch-template change: terminate agents one by one, the ASG replaces them.

  enabled_metrics = ["GroupDesiredCapacity", "GroupInServiceInstances", "GroupMinSize", "GroupMaxSize"]

  tag {
    key                 = "Name"
    value               = "${var.prefix}-k3s-agent"
    propagate_at_launch = true
  }
  tag {
    key                 = "Project"
    value               = var.prefix
    propagate_at_launch = true
  }

  lifecycle {
    ignore_changes = [desired_capacity] # owned by the scaling policy
  }
}

# Node-level scaling for traffic_pattern = steady: one modest target-tracking policy.
# (spiky -> lower target + faster warmup; scheduled-peaks -> add aws_autoscaling_schedule)
resource "aws_autoscaling_policy" "cpu_target" {
  name                   = "${var.prefix}-agents-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.agents.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.node_cpu_target
  }
}

output "server_instance_id" { value = aws_instance.server.id }
output "agent_asg_name" { value = aws_autoscaling_group.agents.name }
