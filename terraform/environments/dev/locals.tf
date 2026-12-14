locals {
  resource_prefix         = var.resource_prefix
  vpc_cidr                = var.vpc_cidr
  common_tags             = { Project = local.resource_prefix, Environment = "dev", ManagedBy = "Terraform", Course = "CSS4005" }
  project_name            = "alumni-mentors"
  app_name                = var.app_name
  environment             = "dev"
  traffic_pattern         = var.traffic_pattern
  rpo_hours               = var.rpo_hours
  rto_hours               = var.rto_hours
  monthly_budget_usd      = var.monthly_budget_usd
  database_engine         = var.database_engine
  clickhouse_enabled      = var.clickhouse_enabled
  cluster_type            = var.cluster_type
  hpa_cpu_target          = var.hpa_cpu_target
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  cpu_alarm_threshold     = var.cpu_alarm_threshold
  alarm_5xx_per_min       = var.alarm_5xx_per_min
  backup_retention_days   = var.backup_retention_days
}
