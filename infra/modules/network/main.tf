# VPC with 3 tiers * 2 zones: public (ALB, NAT), app (k3s nodes, private), db (PostgreSQL, private).

variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "zones" { type = list(string) }
variable "public_cidrs" { type = list(string) }
variable "app_cidrs" { type = list(string) }
variable "db_cidrs" { type = list(string) }

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

# The default SG of the VPC is locked down so nothing can use it by accident.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-default-sg-unused" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-igw" }
}

# subnets

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.public_cidrs[count.index]
  availability_zone       = var.zones[count.index]
  map_public_ip_on_launch = false # only the NAT instance gets a public IP, explicitly
  tags                    = { Name = "${var.prefix}-public-${substr(var.zones[count.index], -1, 1)}", Tier = "public" }
}

resource "aws_subnet" "app" {
  count             = 2
  vpc_id            = aws_vpc.this.id
  cidr_block        = var.app_cidrs[count.index]
  availability_zone = var.zones[count.index]
  tags              = { Name = "${var.prefix}-app-${substr(var.zones[count.index], -1, 1)}", Tier = "app" }
}

resource "aws_subnet" "db" {
  count             = 2
  vpc_id            = aws_vpc.this.id
  cidr_block        = var.db_cidrs[count.index]
  availability_zone = var.zones[count.index]
  tags              = { Name = "${var.prefix}-db-${substr(var.zones[count.index], -1, 1)}", Tier = "db" }
}

# routing

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-rt-public" }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One private route table per tier; the 0.0.0.0/0 route to the NAT instance is added by modules/nat.
resource "aws_route_table" "app" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-rt-app" }
}

resource "aws_route_table" "db" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-rt-db" }
}

resource "aws_route_table_association" "app" {
  count          = 2
  subnet_id      = aws_subnet.app[count.index].id
  route_table_id = aws_route_table.app.id
}

resource "aws_route_table_association" "db" {
  count          = 2
  subnet_id      = aws_subnet.db[count.index].id
  route_table_id = aws_route_table.db.id
}

# Free S3 gateway endpoint: backups, ECR image layers and ALB logs do not go through the NAT.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.app.id, aws_route_table.db.id]
  tags              = { Name = "${var.prefix}-vpce-s3" }
}

# second layer: NACL on the DB subnets (stateless)

resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = aws_subnet.db[*].id
  tags       = { Name = "${var.prefix}-nacl-db" }
}

locals {
  # PostgreSQL may be reached only from the app subnets (clients) and the db subnets (replication)
  pg_sources = concat(var.app_cidrs, var.db_cidrs)
}

resource "aws_network_acl_rule" "db_in_pg" {
  count          = length(local.pg_sources)
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100 + count.index * 10
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = local.pg_sources[count.index]
  from_port      = 5432
  to_port        = 5432
}

# Explicit deny of 5432 from everything else 
resource "aws_network_acl_rule" "db_in_pg_deny" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 190
  egress         = false
  protocol       = "tcp"
  rule_action    = "deny"
  cidr_block     = "0.0.0.0/0"
  from_port      = 5432
  to_port        = 5432
}

resource "aws_network_acl_rule" "db_in_ephemeral" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 200
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 32768
  to_port        = 65535
}

resource "aws_network_acl_rule" "db_out_https" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 443
  to_port        = 443
}

resource "aws_network_acl_rule" "db_out_http" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 110
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 80
  to_port        = 80
}

resource "aws_network_acl_rule" "db_out_replies" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 120
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 1024
  to_port        = 65535
}

# replica -> primary on 5432 
resource "aws_network_acl_rule" "db_out_replication" {
  count          = 2
  network_acl_id = aws_network_acl.db.id
  rule_number    = 130 + count.index * 10
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = var.db_cidrs[count.index]
  from_port      = 5432
  to_port        = 5432
}

output "vpc_id" { value = aws_vpc.this.id }
output "public_subnet_ids" { value = aws_subnet.public[*].id }
output "app_subnet_ids" { value = aws_subnet.app[*].id }
output "db_subnet_ids" { value = aws_subnet.db[*].id }
output "private_route_table_ids" { value = [aws_route_table.app.id, aws_route_table.db.id] }
