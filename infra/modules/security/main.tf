# Security-group chaining by SG reference (not by CIDR):
#   internet --80/443--> alb_sg --30080--> node_sg --5432--> db_sg
# The only 0.0.0.0/0 ingress in the whole platform is the ALB on 80/443.

variable "prefix" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }

resource "aws_security_group" "alb" {
  name        = "${var.prefix}-alb-sg"
  description = "ALB: HTTP/HTTPS from the internet"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-alb-sg" }
}

resource "aws_security_group" "node" {
  name        = "${var.prefix}-node-sg"
  description = "k3s server + agents (app tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-node-sg" }
}

resource "aws_security_group" "db" {
  name        = "${var.prefix}-db-sg"
  description = "PostgreSQL primary + replica (db tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-db-sg" }
}

resource "aws_security_group" "nat" {
  name        = "${var.prefix}-nat-sg"
  description = "NAT instance: egress for the private tiers"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-nat-sg" }
}

# ALB
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from internet (redirected to HTTPS)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "ALB to Traefik NodePort on the k3s nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

# k3s nodes
resource "aws_vpc_security_group_ingress_rule" "node_from_alb" {
  security_group_id            = aws_security_group.node.id
  description                  = "Traefik NodePort from the ALB only"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

resource "aws_vpc_security_group_ingress_rule" "node_from_node" {
  security_group_id            = aws_security_group.node.id
  description                  = "Intra-cluster: API 6443, kubelet 10250, flannel VXLAN 8472/udp, metrics"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.node.id
  description       = "Egress via NAT/S3 endpoint: ECR, SSM, CloudWatch, apt, k3s install"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# database
resource "aws_vpc_security_group_ingress_rule" "db_from_nodes" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from the app tier (k3s nodes) only"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "db_from_db" {
  security_group_id            = aws_security_group.db.id
  description                  = "Streaming replication from replica to primary"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "db_all" {
  security_group_id = aws_security_group.db.id
  description       = "Egress via NAT/S3 endpoint: apt, SSM, S3 backups, CloudWatch"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# NAT instance
resource "aws_vpc_security_group_ingress_rule" "nat_from_nodes" {
  for_each                     = { http = 80, https = 443 }
  security_group_id            = aws_security_group.nat.id
  description                  = "NAT ${each.key} from k3s nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
}

resource "aws_vpc_security_group_ingress_rule" "nat_from_db" {
  for_each                     = { http = 80, https = 443 }
  security_group_id            = aws_security_group.nat.id
  description                  = "NAT ${each.key} from DB servers"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
}

resource "aws_vpc_security_group_egress_rule" "nat_all" {
  security_group_id = aws_security_group.nat.id
  description       = "NAT forwards to the internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

output "alb_sg_id" { value = aws_security_group.alb.id }
output "node_sg_id" { value = aws_security_group.node.id }
output "db_sg_id" { value = aws_security_group.db.id }
output "nat_sg_id" { value = aws_security_group.nat.id }
