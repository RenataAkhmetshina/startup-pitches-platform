# Self-hosted PostgreSQL 17: primary in zone a, streaming replica in zone b.
# Each server = launch template (startup script) + aws_instance + separate encrypted EBS data disk.

variable "prefix" { type = string }
variable "region" { type = string }
variable "zones" { type = list(string) }
variable "ami_id" { type = string }
variable "instance_type" { type = string }
variable "subnet_ids" { type = list(string) }
variable "security_group_id" { type = string }
variable "instance_profile_name" { type = string }
variable "primary_ip" { type = string }
variable "replica_ip" { type = string }
variable "app_cidrs" { type = list(string) }
variable "db_cidrs" { type = list(string) }
variable "ssm_prefix" { type = string }
variable "bucket" { type = string }
variable "password_min_length" { type = number }
variable "password_symbol" { type = bool }
variable "backup_retention_days" { type = number }
variable "rpo_minutes" { type = number }
variable "log_group_name" { type = string }

variable "data_disk_gb" {
  type    = number
  default = 10
}

locals {
  servers = {
    primary = { zone = var.zones[0], subnet = var.subnet_ids[0], ip = var.primary_ip }
    replica = { zone = var.zones[1], subnet = var.subnet_ids[1], ip = var.replica_ip }
  }
  scripts_dir = "${path.module}/../../templates"
  # backups every RPO/2 at most once per hour -> worst-case data loss from backups <= RPO
  backup_interval_min = max(30, floor(var.rpo_minutes / 2))
}

resource "aws_launch_template" "db" {
  for_each      = local.servers
  name          = "${var.prefix}-db-${each.key}-lt"
  image_id      = var.ami_id
  instance_type = var.instance_type

  iam_instance_profile { name = var.instance_profile_name }
  # security group is set on aws_instance below: with a fixed private_ip, EC2 rejects an
  # instance-level SG coming from the launch template ("InvalidParameterCombination")

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_type           = "gp3"
      volume_size           = 10
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(templatefile("${local.scripts_dir}/wrapper.sh.tftpl", {
    vars = {
      PREFIX              = var.prefix
      REGION              = var.region
      SSM_PREFIX          = var.ssm_prefix
      BUCKET              = var.bucket
      DB_ROLE             = each.key
      PRIMARY_IP          = var.primary_ip
      MY_IP               = each.value.ip
      APP_CIDRS           = join(" ", var.app_cidrs)
      DB_CIDRS            = join(" ", var.db_cidrs)
      PG_VERSION          = "17"
      DB_NAME             = "pitches"
      PW_MIN_LENGTH       = tostring(var.password_min_length)
      PW_MIN_SPECIAL      = var.password_symbol ? "1" : "0"
      RETENTION_DAYS      = tostring(var.backup_retention_days)
      BACKUP_INTERVAL_MIN = tostring(local.backup_interval_min)
      LOG_GROUP           = var.log_group_name
      METRIC_NAMESPACE    = "${var.prefix}/Postgres"
    }
    scripts = [file("${local.scripts_dir}/common.sh"), file("${local.scripts_dir}/postgres.sh")]
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-db-${each.key}", Role = "db-${each.key}" }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-db-${each.key}-root" }
  }
}

resource "aws_instance" "db" {
  for_each               = local.servers
  subnet_id              = each.value.subnet
  private_ip             = each.value.ip
  vpc_security_group_ids = [var.security_group_id]

  launch_template {
    id      = aws_launch_template.db[each.key].id
    version = aws_launch_template.db[each.key].latest_version
  }

  # no depends_on needed: the replica's startup script retries pg_basebackup until the
  # primary has finished its own bootstrap

  tags = { Name = "${var.prefix}-db-${each.key}", Role = "db-${each.key}" }

  lifecycle {
    # a new launch-template version must NOT silently replace a fixed-IP server (the k3s
    # control plane / a database). Replace on purpose: terraform apply -replace=<address>
    ignore_changes = [ami, launch_template]
  }
}

# PGDATA lives on its own encrypted disk, separate from the OS disk
resource "aws_ebs_volume" "data" {
  for_each          = local.servers
  availability_zone = each.value.zone
  size              = var.data_disk_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name      = "${var.prefix}-db-${each.key}-data"
    Role      = "pgdata"
    Retention = "${var.backup_retention_days}d"
  }
}

resource "aws_volume_attachment" "data" {
  for_each    = local.servers
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[each.key].id
  instance_id = aws_instance.db[each.key].id
}

output "primary_instance_id" { value = aws_instance.db["primary"].id }
output "replica_instance_id" { value = aws_instance.db["replica"].id }
output "primary_ip" { value = var.primary_ip }
output "replica_ip" { value = var.replica_ip }
output "data_volume_ids" { value = { for k, v in aws_ebs_volume.data : k => v.id } }
