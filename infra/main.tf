locals {
  prefix = var.project_prefix

  # 3 tiers * 2 zones, CIDR 10.25.0.0/16
  public_cidrs = [cidrsubnet(var.vpc_cidr, 8, 0), cidrsubnet(var.vpc_cidr, 8, 1)]   # 10.25.0.0/24, 10.25.1.0/24
  app_cidrs    = [cidrsubnet(var.vpc_cidr, 8, 10), cidrsubnet(var.vpc_cidr, 8, 11)] # 10.25.10.0/24, 10.25.11.0/24
  db_cidrs     = [cidrsubnet(var.vpc_cidr, 8, 20), cidrsubnet(var.vpc_cidr, 8, 21)] # 10.25.20.0/24, 10.25.21.0/24

  k3s_server_ip = cidrhost(local.app_cidrs[0], 10) # 10.25.10.10
  db_primary_ip = cidrhost(local.db_cidrs[0], 10)  # 10.25.20.10
  db_replica_ip = cidrhost(local.db_cidrs[1], 10)  # 10.25.21.10

  ssm_prefix = "/${local.prefix}"
}

data "aws_caller_identity" "current" {}

# Ubuntu 24.04 LTS for k3s and PostgreSQL nodes
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# Amazon Linux 2023 for the small NAT instance
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

module "network" {
  source       = "./modules/network"
  prefix       = local.prefix
  region       = var.region
  vpc_cidr     = var.vpc_cidr
  zones        = var.zones
  public_cidrs = local.public_cidrs
  app_cidrs    = local.app_cidrs
  db_cidrs     = local.db_cidrs
}

module "security" {
  source   = "./modules/security"
  prefix   = local.prefix
  vpc_id   = module.network.vpc_id
  vpc_cidr = var.vpc_cidr
}

module "nat" {
  source                  = "./modules/nat"
  prefix                  = local.prefix
  ami_id                  = data.aws_ami.al2023.id
  instance_type           = var.nat_instance_type
  public_subnet_id        = module.network.public_subnet_ids[0]
  security_group_id       = module.security.nat_sg_id
  instance_profile_name   = var.instance_profile_name
  vpc_cidr                = var.vpc_cidr
  private_route_table_ids = module.network.private_route_table_ids
}

resource "aws_flow_log" "vpc" {
  vpc_id               = module.network.vpc_id
  traffic_type         = "REJECT"
  log_destination_type = "s3"
  log_destination      = "${module.storage.bucket_arn}/vpc-flow-logs/"
  tags                 = { Name = "${local.prefix}-flow-logs" }
  depends_on           = [module.storage] # bucket policy must allow log delivery first
}

module "secrets" {
  source              = "./modules/secrets"
  prefix              = local.prefix
  ssm_prefix          = local.ssm_prefix
  password_min_length = var.password_min_length
}

module "storage" {
  source                = "./modules/storage"
  prefix                = local.prefix
  account_id            = data.aws_caller_identity.current.account_id
  backup_retention_days = var.backup_retention_days
  sql_dir               = "${path.root}/../db/sql"
}

module "registry" {
  source = "./modules/registry"
  prefix = local.prefix
}

module "database" {
  source                = "./modules/database"
  prefix                = local.prefix
  region                = var.region
  zones                 = var.zones
  ami_id                = data.aws_ami.ubuntu.id
  instance_type         = var.db_instance_type
  subnet_ids            = module.network.db_subnet_ids
  security_group_id     = module.security.db_sg_id
  instance_profile_name = var.instance_profile_name
  primary_ip            = local.db_primary_ip
  replica_ip            = local.db_replica_ip
  app_cidrs             = local.app_cidrs
  db_cidrs              = local.db_cidrs
  ssm_prefix            = local.ssm_prefix
  bucket                = module.storage.bucket_name
  password_min_length   = var.password_min_length
  password_symbol       = var.password_require_symbol
  backup_retention_days = var.backup_retention_days
  rpo_minutes           = var.rpo_minutes
  log_group_name        = module.logging.db_log_group

  depends_on = [module.nat, module.secrets, module.storage, module.logging]
}

module "alb" {
  source            = "./modules/alb"
  prefix            = local.prefix
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids
  security_group_id = module.security.alb_sg_id
  logs_bucket       = module.storage.bucket_name
  node_port         = 30080

  depends_on = [module.storage]
}

module "cluster" {
  source                = "./modules/cluster"
  prefix                = local.prefix
  region                = var.region
  ami_id                = data.aws_ami.ubuntu.id
  instance_type         = var.node_instance_type
  app_subnet_ids        = module.network.app_subnet_ids
  agent_subnet_ids      = [for i in var.agent_zones : module.network.app_subnet_ids[i]]
  security_group_id     = module.security.node_sg_id
  instance_profile_name = var.instance_profile_name
  server_ip             = local.k3s_server_ip
  ssm_prefix            = local.ssm_prefix
  k3s_channel           = var.k3s_channel
  ecr_registry          = module.registry.registry_host
  target_group_arn      = module.alb.target_group_arn
  agent_min             = var.agent_min
  agent_max             = var.agent_max
  traffic_pattern       = var.traffic_pattern
  # node-level target sits a bit below the CPU alarm (60 %) so the group scales before it alarms
  node_cpu_target = var.alert_cpu_pct - 10

  depends_on = [module.nat, module.secrets, module.logging]
}

module "logging" {
  source             = "./modules/logging"
  prefix             = local.prefix
  log_retention_days = var.backup_retention_days
}

module "monitoring" {
  source                = "./modules/monitoring"
  prefix                = local.prefix
  region                = var.region
  alert_email           = var.alert_email
  alert_cpu_pct         = var.alert_cpu_pct
  alert_5xx_per_min     = var.alert_5xx_per_min
  alb_arn_suffix        = module.alb.alb_arn_suffix
  tg_arn_suffix         = module.alb.target_group_arn_suffix
  asg_name              = module.cluster.agent_asg_name
  db_primary_id         = module.database.primary_instance_id
  enable_budget         = var.enable_budget
  monthly_budget_usd    = var.monthly_budget_usd
  db_log_group          = module.logging.db_log_group
  replication_namespace = "${local.prefix}/Postgres"
}
