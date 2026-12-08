# One-time bootstrap: the S3 bucket that holds the Terraform state of ../ (the platform).
# Run once:  terraform -chdir=infra/bootstrap init && terraform -chdir=infra/bootstrap apply
#
# Learner Lab note: the aws_s3_bucket resource reads every bucket setting after creating it
# (object lock, acceleration, ...) and the lab's SCP denies some of those reads. So the bucket
# itself is created with the AWS CLI; all its settings are normal Terraform resources.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

variable "project_prefix" {
  type    = string
  default = "ci-renata-akhmetshina-8475"
}

variable "region" {
  type    = string
  default = "us-east-1"
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = var.project_prefix, ManagedBy = "terraform", Component = "tfstate" }
  }
}

locals {
  bucket = "${var.project_prefix}-tfstate"
}

# create the bucket if it does not exist yet (idempotent); kept on destroy on purpose
resource "terraform_data" "state_bucket" {
  input = local.bucket
  provisioner "local-exec" {
    command = "aws s3api head-bucket --bucket ${self.input} 2>/dev/null || aws s3api create-bucket --bucket ${self.input} --region ${var.region}"
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = terraform_data.state_bucket.output
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = terraform_data.state_bucket.output
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = terraform_data.state_bucket.output
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "state_tls_only" {
  bucket = terraform_data.state_bucket.output
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = ["arn:aws:s3:::${local.bucket}", "arn:aws:s3:::${local.bucket}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.state]
}

output "state_bucket" {
  value = terraform_data.state_bucket.output
}
