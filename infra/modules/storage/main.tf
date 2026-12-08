# One private bucket for: attachments (items/), DB logical backups (backups/),
# ALB access logs (alb-logs/) and DB bootstrap SQL (bootstrap/sql/).

variable "prefix" { type = string }
variable "account_id" { type = string }
variable "backup_retention_days" { type = number }
variable "sql_dir" { type = string }

# Learner Lab: the aws_s3_bucket resource reads settings the lab's SCP denies (object lock,
# acceleration ...), so the bucket itself is created/deleted with the AWS CLI. Every setting
# below is a normal Terraform resource. On destroy the bucket is emptied (all versions) first.
resource "terraform_data" "files" {
  input = {
    bucket = "${var.prefix}-files"
    script = abspath("${path.module}/../../../scripts/s3-delete-bucket.sh")
  }
  provisioner "local-exec" {
    command = "aws s3api head-bucket --bucket ${self.input.bucket} 2>/dev/null || aws s3api create-bucket --bucket ${self.input.bucket} --region us-east-1"
  }
  # default_tags do not reach a CLI-created bucket: tag it explicitly
  provisioner "local-exec" {
    command = "aws s3api put-bucket-tagging --bucket ${self.input.bucket} --tagging 'TagSet=[{Key=Project,Value=${var.prefix}},{Key=ManagedBy,Value=terraform}]'"
  }
  provisioner "local-exec" {
    when    = destroy
    command = "bash ${self.input.script} ${self.input.bucket}"
  }
}

locals {
  bucket     = terraform_data.files.output.bucket
  bucket_arn = "arn:aws:s3:::${terraform_data.files.output.bucket}"
}

resource "aws_s3_bucket_ownership_controls" "files" {
  bucket = local.bucket
  rule { object_ownership = "BucketOwnerEnforced" } # ACLs disabled
}

resource "aws_s3_bucket_public_access_block" "files" {
  bucket                  = local.bucket
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "files" {
  bucket = local.bucket
  versioning_configuration { status = "Enabled" }
}

# SSE-S3: encryption at rest. (ALB access logs only support SSE-S3, not SSE-KMS.)
resource "aws_s3_bucket_server_side_encryption_configuration" "files" {
  bucket = local.bucket
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "files" {
  bucket     = local.bucket
  depends_on = [aws_s3_bucket_versioning.files]

  rule {
    id     = "attachments-to-ia"
    status = "Enabled"
    filter { prefix = "items/" }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    noncurrent_version_expiration { noncurrent_days = var.backup_retention_days }
  }

  rule {
    id     = "backups-retention"
    status = "Enabled"
    filter { prefix = "backups/" }
    expiration { days = var.backup_retention_days }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  rule {
    id     = "alb-logs-retention"
    status = "Enabled"
    filter { prefix = "alb-logs/" }
    expiration { days = var.backup_retention_days }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  rule {
    id     = "vpc-flow-logs-retention"
    status = "Enabled"
    filter { prefix = "vpc-flow-logs/" }
    expiration { days = var.backup_retention_days }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  rule {
    id     = "abort-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload { days_after_initiation = 1 }
  }
}

# us-east-1 Elastic Load Balancing account that writes ALB access logs
data "aws_elb_service_account" "this" {}

resource "aws_s3_bucket_policy" "files" {
  bucket     = local.bucket
  depends_on = [aws_s3_bucket_public_access_block.files]
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [local.bucket_arn, "${local.bucket_arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "VpcFlowLogsAclCheck"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = ["s3:GetBucketAcl", "s3:ListBucket"]
        Resource  = local.bucket_arn
        Condition = { StringEquals = { "aws:SourceAccount" = var.account_id } }
      },
      {
        Sid       = "VpcFlowLogsWrite"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${local.bucket_arn}/vpc-flow-logs/AWSLogs/${var.account_id}/*"
        Condition = { StringEquals = { "aws:SourceAccount" = var.account_id } }
      },
      {
        Sid       = "AlbAccessLogs"
        Effect    = "Allow"
        Principal = { AWS = data.aws_elb_service_account.this.arn }
        Action    = "s3:PutObject"
        Resource  = "${local.bucket_arn}/alb-logs/AWSLogs/${var.account_id}/*"
      }
    ]
  })
}

# DB bootstrap SQL from the repo (db/sql) -> s3://bucket/bootstrap/sql/ (no secrets inside)
resource "aws_s3_object" "sql" {
  for_each = fileset(var.sql_dir, "*.sql")
  bucket   = local.bucket
  key      = "bootstrap/sql/${each.value}"
  source   = "${var.sql_dir}/${each.value}"
  etag     = filemd5("${var.sql_dir}/${each.value}")
}

output "bucket_name" { value = local.bucket }
output "bucket_arn" { value = local.bucket_arn }
