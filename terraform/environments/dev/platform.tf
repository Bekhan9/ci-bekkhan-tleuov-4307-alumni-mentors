variable "email" { type = string }
variable "certificate_arn" { type = string }
variable "repository" { type = string }
variable "oidc_provider" {
  type    = string
  default = ""
}
variable "ami" {
  type    = string
  default = ""
}
data "aws_caller_identity" "me" {}
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}
locals {
  p       = var.resource_prefix
  n       = module.network.details
  bucket  = "${local.p}-${data.aws_caller_identity.me.account_id}"
  appnets = [for k in ["app_a", "app_b"] : local.n.subnets[k].id]
}
module "storage" {
  source = "../../modules/storage"
  bucket = local.bucket
  p      = local.p
  days   = var.backup_retention_days
}
module "identity" {
  source = "../../modules/identity"
  p      = local.p
  bucket = local.bucket
  repo   = var.repository
  oidc   = var.oidc_provider
  ecr    = module.storage.arn
}
module "database" {
  source     = "../../modules/database"
  p          = local.p
  n          = local.n
  ami        = var.ami != "" ? var.ami : nonsensitive(data.aws_ssm_parameter.ubuntu.value)
  bucket     = local.bucket
  profile    = module.identity.profile
  days       = var.backup_retention_days
  hours      = max(1, floor(var.rpo_hours / 2))
  length     = var.password_min_length
  depends_on = [module.network, module.identity, module.storage]
}
module "cluster" {
  source     = "../../modules/cluster"
  p          = local.p
  n          = local.n
  appnets    = local.appnets
  cert       = var.certificate_arn
  ci         = module.identity.ci
  app        = module.identity.app
  depends_on = [module.network, module.identity]
}
module "monitoring" {
  source = "../../modules/monitoring"
  p      = local.p
  email  = var.email
  budget = var.monthly_budget_usd
  cpu    = var.cpu_alarm_threshold
  errors = var.alarm_5xx_per_min
  alb    = module.cluster.lb
  tg     = module.cluster.tg
  db     = module.database.ids
}
output "platform" {
  value = {
    cluster = local.p, bucket = local.bucket, registry = module.storage.url, ci = module.identity.ci,
    url     = "https://${module.cluster.host}", db = module.database.ids, writer = module.database.primary,
    app     = var.app_name, minlength = var.password_min_length, hpa = var.hpa_cpu_target
  }
}
