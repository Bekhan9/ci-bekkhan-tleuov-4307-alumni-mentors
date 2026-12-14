variable "p" {}
variable "email" {}
variable "budget" {}
variable "cpu" {}
variable "errors" {}
variable "alb" {}
variable "tg" {}
variable "db" {}
resource "aws_budgets_budget" "monthly" {
  name         = "${var.p}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.budget)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  cost_types {
    include_credit = false
    include_refund = false
  }
  dynamic "notification" {
    for_each = toset(["50", "80", "100"])
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = tonumber(notification.value)
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.email]
    }
  }
}
resource "aws_cloudwatch_log_group" "postgres" {
  name              = "/${var.p}/postgres"
  retention_in_days = 14
}
resource "aws_sns_topic" "alarm" { name = "${var.p}-alarms" }
resource "aws_sns_topic_subscription" "mail" {
  topic_arn = aws_sns_topic.alarm.arn
  protocol  = "email"
  endpoint  = var.email
}
locals {
  alb = { LoadBalancer = var.alb }
  alarms = {
    cpu       = { ns = "AWS/EC2", metric = "CPUUtilization", stat = "Average", limit = var.cpu, dims = { InstanceId = var.db.primary }, period = 300 }
    errors    = { ns = "AWS/ApplicationELB", metric = "HTTPCode_Target_5XX_Count", stat = "Sum", limit = var.errors, dims = local.alb, period = 60 }
    unhealthy = { ns = "AWS/ApplicationELB", metric = "UnHealthyHostCount", stat = "Maximum", limit = 0, dims = { LoadBalancer = var.alb, TargetGroup = var.tg }, period = 60 }
    disk      = { ns = var.p, metric = "DiskUsed", stat = "Maximum", limit = 80, dims = { Instance = "primary" }, period = 60 }
  }
}
resource "aws_cloudwatch_metric_alarm" "this" {
  for_each            = local.alarms
  alarm_name          = "${var.p}-${each.key}"
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.limit
  evaluation_periods  = 1
  metric_name         = each.value.metric
  namespace           = each.value.ns
  dimensions          = each.value.dims
  statistic           = each.value.stat
  period              = each.value.period
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarm.arn]
  ok_actions          = [aws_sns_topic.alarm.arn]
}
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = var.p
  dashboard_body = jsonencode({ widgets = [for i, m in ["RequestCount", "HTTPCode_Target_5XX_Count", "TargetResponseTime", "Connections", "LagBytes", "DiskUsed", "Standbys"] : {
    type       = "metric", width = 12, height = 6, x = (i % 2) * 12, y = floor(i / 2) * 6,
    properties = { region = "us-east-1", period = 60, title = m, stat = i < 2 ? "Sum" : "Average", metrics = [[i < 3 ? "AWS/ApplicationELB" : var.p, m, i < 3 ? "LoadBalancer" : "Instance", i < 3 ? var.alb : "primary"]] }
  }] })
}
