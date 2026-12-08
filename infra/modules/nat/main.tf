# One small NAT instance for both zones instead of a NAT Gateway (~$33/month alone would
# exceed my $25 budget). Trade-off documented in docs/adr/0001-nat-instance.md.

variable "prefix" { type = string }
variable "ami_id" { type = string }
variable "instance_type" { type = string }
variable "public_subnet_id" { type = string }
variable "security_group_id" { type = string }
variable "instance_profile_name" { type = string }
variable "vpc_cidr" { type = string }
variable "private_route_table_ids" { type = list(string) }

resource "aws_instance" "nat" {
  ami                         = var.ami_id
  instance_type               = var.instance_type
  subnet_id                   = var.public_subnet_id
  vpc_security_group_ids      = [var.security_group_id]
  associate_public_ip_address = true
  source_dest_check           = false                     # required to forward traffic
  iam_instance_profile        = var.instance_profile_name # SSM Session Manager only
  monitoring                  = false

  user_data_base64            = base64encode(templatefile("${path.module}/../../templates/nat.sh.tftpl", { vpc_cidr = var.vpc_cidr }))
  user_data_replace_on_change = true

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 8
    encrypted   = true
  }

  tags = { Name = "${var.prefix}-nat", Role = "nat" }
}

resource "aws_route" "private_default" {
  count                  = length(var.private_route_table_ids)
  route_table_id         = var.private_route_table_ids[count.index]
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}

output "nat_instance_id" { value = aws_instance.nat.id }
output "nat_public_ip" { value = aws_instance.nat.public_ip }
