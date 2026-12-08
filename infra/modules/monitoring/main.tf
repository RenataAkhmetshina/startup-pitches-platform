# Alarms (variant thresholds), SNS e-mail notifications, CloudWatch dashboard, budget.
# App/pod metrics are in Grafana.

variable "prefix" { type = string }
variable "region" { type = string }
variable "alert_email" { type = string }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "alb_arn_suffix" { type = string }
variable "tg_arn_suffix" { type = string }
variable "asg_name" { type = string }
variable "db_primary_id" { type = string }
variable "enable_budget" { type = bool }
variable "monthly_budget_usd" { type = number }
variable "db_log_group" { type = string }
variable "replication_namespace" { type = string }

resource "aws_sns_topic" "alerts" {
  name = "${var.prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email # click "Confirm subscription" in the e-mail once
}

locals {
  actions = [aws_sns_topic.alerts.arn]
  lb_dims = { LoadBalancer = var.alb_arn_suffix }
  tg_dims = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.tg_arn_suffix }
  pg_dims = { Cluster = var.prefix }
}

# 1. CPU above alert_cpu_pct (variant: 60 %) on the k3s agent group
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${var.prefix}-nodes-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "Average CPU of the k3s agents > ${var.alert_cpu_pct}% for 3 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = var.asg_name }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 2. 5xx per minute above alert_5xx_per_min (variant: 10) = target 5xx + ALB-generated 5xx
resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.prefix}-5xx-above-${var.alert_5xx_per_min}-per-min"
  alarm_description   = "More than ${var.alert_5xx_per_min} HTTP 5xx responses in one minute"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "total"
    expression  = "FILL(target5xx, 0) + FILL(elb5xx, 0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "target5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = local.lb_dims
      period      = 60
      stat        = "Sum"
    }
  }
  metric_query {
    id = "elb5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = local.lb_dims
      period      = 60
      stat        = "Sum"
    }
  }
}

# 3. unhealthy targets behind the ALB
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${var.prefix}-unhealthy-targets"
  alarm_description   = "At least one k3s node fails the /readyz health check for 2 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = local.tg_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 4. p95 latency
resource "aws_cloudwatch_metric_alarm" "p95_latency" {
  alarm_name          = "${var.prefix}-p95-latency-above-1s"
  alarm_description   = "p95 target response time > 1 s for 3 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = local.lb_dims
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 5. replication lag (custom metric from pg-metrics.sh on the primary)
resource "aws_cloudwatch_metric_alarm" "replication_lag" {
  alarm_name          = "${var.prefix}-replication-lag-above-60s"
  alarm_description   = "Replica is more than 60 s behind the primary"
  namespace           = var.replication_namespace
  metric_name         = "ReplicationLagSeconds"
  dimensions          = local.pg_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 6. replica missing 
resource "aws_cloudwatch_metric_alarm" "replica_missing" {
  alarm_name          = "${var.prefix}-replica-missing"
  alarm_description   = "No streaming replica attached to the primary (or the primary stopped reporting)"
  namespace           = var.replication_namespace
  metric_name         = "ReplicaCount"
  dimensions          = local.pg_dims
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 7. DB data disk usage
resource "aws_cloudwatch_metric_alarm" "db_disk" {
  alarm_name          = "${var.prefix}-db-disk-above-80"
  alarm_description   = "PGDATA disk on the primary is more than 80% full"
  namespace           = "CWAgent"
  metric_name         = "disk_used_percent"
  dimensions          = { InstanceId = var.db_primary_id, path = "/var/lib/postgresql", fstype = "ext4" }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 8. RPO watchdog: no successful logical backup in the last hour
resource "aws_cloudwatch_metric_alarm" "backup_missing" {
  alarm_name          = "${var.prefix}-no-backup-in-1h"
  alarm_description   = "pg_dump to S3 did not succeed within the RPO (1 h)"
  namespace           = var.replication_namespace
  metric_name         = "BackupSuccess"
  dimensions          = local.pg_dims
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# dashboard
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.prefix}-platform"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 8, height = 6
        properties = {
          title   = "ALB requests / min", region = var.region, stat = "Sum", period = 60
          metrics = [["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix]]
        }
      },
      {
        type = "metric", x = 8, y = 0, width = 8, height = 6
        properties = {
          title = "5xx / min (alarm at ${var.alert_5xx_per_min})", region = var.region, stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", var.alb_arn_suffix],
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", var.alb_arn_suffix]
          ]
          annotations = { horizontal = [{ value = var.alert_5xx_per_min, label = "alarm" }] }
        }
      },
      {
        type = "metric", x = 16, y = 0, width = 8, height = 6
        properties = {
          title = "Latency p50 / p95 (s)", region = var.region, period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50" }],
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p95" }]
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 8, height = 6
        properties = {
          title       = "Agents CPU % (alarm at ${var.alert_cpu_pct})", region = var.region, stat = "Average", period = 60
          metrics     = [["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name]]
          annotations = { horizontal = [{ value = var.alert_cpu_pct, label = "alarm" }] }
        }
      },
      {
        type = "metric", x = 8, y = 6, width = 8, height = 6
        properties = {
          title = "Agents memory % / node count", region = var.region, period = 60
          metrics = [
            ["CWAgent", "mem_used_percent", "AutoScalingGroupName", var.asg_name, { stat = "Average" }],
            ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.asg_name, { stat = "Maximum", yAxis = "right" }]
          ]
        }
      },
      {
        type = "metric", x = 16, y = 6, width = 8, height = 6
        properties = {
          title = "Healthy / unhealthy targets", region = var.region, stat = "Maximum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix],
            ["AWS/ApplicationELB", "UnHealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix]
          ]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 8, height = 6
        properties = {
          title = "PostgreSQL replication lag (s) / replicas", region = var.region, stat = "Maximum", period = 60
          metrics = [
            [var.replication_namespace, "ReplicationLagSeconds", "Cluster", var.prefix],
            [var.replication_namespace, "ReplicaCount", "Cluster", var.prefix, { yAxis = "right" }]
          ]
        }
      },
      {
        type = "metric", x = 8, y = 12, width = 8, height = 6
        properties = {
          title   = "PostgreSQL connections", region = var.region, stat = "Maximum", period = 60
          metrics = [[var.replication_namespace, "Connections", "Cluster", var.prefix]]
        }
      },
      {
        type = "metric", x = 16, y = 12, width = 8, height = 6
        properties = {
          title   = "DB data disk used %", region = var.region, stat = "Maximum", period = 300
          metrics = [["CWAgent", "disk_used_percent", "InstanceId", var.db_primary_id, "path", "/var/lib/postgresql", "fstype", "ext4"]]
        }
      },
      {
        type = "alarm", x = 0, y = 18, width = 24, height = 4
        properties = {
          title = "Alarms"
          alarms = [
            aws_cloudwatch_metric_alarm.cpu_high.arn, aws_cloudwatch_metric_alarm.http_5xx.arn,
            aws_cloudwatch_metric_alarm.unhealthy_targets.arn, aws_cloudwatch_metric_alarm.p95_latency.arn,
            aws_cloudwatch_metric_alarm.replication_lag.arn, aws_cloudwatch_metric_alarm.replica_missing.arn,
            aws_cloudwatch_metric_alarm.db_disk.arn, aws_cloudwatch_metric_alarm.backup_missing.arn
          ]
        }
      },
      {
        type = "log", x = 0, y = 22, width = 24, height = 6
        properties = {
          title = "PostgreSQL errors", region = var.region
          query = "SOURCE '${var.db_log_group}' | fields @timestamp, @logStream, @message | filter @message like /ERROR|FATAL/ | sort @timestamp desc | limit 20"
          view  = "table"
        }
      }
    ]
  })
}

# budget (not available in Learner Lab) 
resource "aws_budgets_budget" "monthly" {
  count        = var.enable_budget ? 1 : 0
  name         = "${var.prefix}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "TagKeyValue"
    values = [format("user:Project$%s", var.prefix)]
  }

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value == 100 ? "FORECASTED" : "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }
}

output "sns_topic_arn" { value = aws_sns_topic.alerts.arn }
output "dashboard_name" { value = aws_cloudwatch_dashboard.main.dashboard_name }
