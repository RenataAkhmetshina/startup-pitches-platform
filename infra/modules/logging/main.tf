# Central log groups (CloudWatch Logs). Pod logs come from the Fluent Bit DaemonSet,
# PostgreSQL logs from the CloudWatch agent on the DB servers.

variable "prefix" { type = string }
variable "log_retention_days" { type = number }

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${var.prefix}/app"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "db" {
  name              = "/${var.prefix}/db"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_query_definition" "request_trace" {
  name            = "${var.prefix}/follow-one-request"
  log_group_names = [aws_cloudwatch_log_group.app.name]
  query_string    = <<-EOT
    fields @timestamp, kubernetes.pod_name, kubernetes.host, request_id, trace_id, method, path, status, duration_ms
    | filter request_id = "PUT-REQUEST-ID-HERE" or trace_id like "PUT-ALB-TRACE-ID-HERE"
    | sort @timestamp asc
  EOT
}

resource "aws_cloudwatch_query_definition" "errors" {
  name            = "${var.prefix}/5xx-last-hour"
  log_group_names = [aws_cloudwatch_log_group.app.name]
  query_string    = <<-EOT
    fields @timestamp, kubernetes.pod_name, request_id, method, path, status, duration_ms
    | filter status >= 500
    | sort @timestamp desc
    | limit 100
  EOT
}

resource "aws_cloudwatch_query_definition" "db_errors" {
  name            = "${var.prefix}/postgres-errors"
  log_group_names = [aws_cloudwatch_log_group.db.name]
  query_string    = <<-EOT
    fields @timestamp, @logStream, @message
    | filter @message like /ERROR|FATAL|PANIC/
    | sort @timestamp desc
    | limit 100
  EOT
}

output "app_log_group" { value = aws_cloudwatch_log_group.app.name }
output "db_log_group" { value = aws_cloudwatch_log_group.db.name }
