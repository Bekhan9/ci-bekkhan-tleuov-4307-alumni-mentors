variable "p" { type = string }
variable "bucket" { type = string }
variable "repo" { type = string }
variable "oidc" { type = string }
variable "ecr" { type = string }
data "aws_caller_identity" "me" {}
locals {
  account = data.aws_caller_identity.me.account_id
  params  = "arn:aws:ssm:us-east-1:${local.account}:parameter/${var.p}"
  bucket  = "arn:aws:s3:::${var.bucket}"
}
resource "aws_iam_role" "db" {
  name               = "${var.p}-pg"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role_policy_attachment" "session" {
  role       = aws_iam_role.db.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}
resource "aws_iam_role_policy" "db" {
  role = aws_iam_role.db.id
  name = "${var.p}-db"
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["ssm:GetParametersByPath"], Resource = "${local.params}/db" },
    { Effect = "Deny", Action = ["ssm:GetParameter", "ssm:GetParameters"], NotResource = "${local.params}/db/*" },
    { Effect = "Allow", Action = ["s3:PutObject", "s3:GetObject"], Resource = "${local.bucket}/backup/*" },
    { Effect = "Allow", Action = "s3:ListBucket", Resource = local.bucket, Condition = { StringLike = { "s3:prefix" = "backup/*" } } },
    { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"], Resource = "arn:aws:logs:us-east-1:${local.account}:log-group:/${var.p}/postgres:*" },
    { Effect = "Allow", Action = "cloudwatch:PutMetricData", Resource = "*", Condition = { StringEquals = { "cloudwatch:namespace" = var.p } } }
  ] })
}
resource "aws_iam_instance_profile" "db" {
  name = "${var.p}-db"
  role = aws_iam_role.db.name
}
resource "aws_iam_role" "app" {
  name               = "${var.p}-pod"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "pods.eks.amazonaws.com" }, Action = ["sts:AssumeRole", "sts:TagSession"], Condition = { StringEquals = { "aws:SourceAccount" = local.account } } }] })
}
resource "aws_iam_role_policy" "app" {
  role = aws_iam_role.app.id
  name = "${var.p}-files"
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = "s3:ListBucket", Resource = local.bucket },
    { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject"], Resource = "${local.bucket}/items/*" }
  ] })
}
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.oidc == "" ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}
resource "aws_iam_role" "ci" {
  name               = "${var.p}-ci"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Federated = var.oidc != "" ? var.oidc : aws_iam_openid_connect_provider.github[0].arn }, Action = "sts:AssumeRoleWithWebIdentity", Condition = { StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com", "token.actions.githubusercontent.com:sub" = "repo:Bekhan9@233698482/ci-bekkhan-tleuov-4307-alumni-mentors@1496182921:ref:refs/heads/main" } } }] })
}
resource "aws_iam_role_policy" "ci" {
  role = aws_iam_role.ci.id
  name = "${var.p}-deploy"
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
    { Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:DescribeImages", "ecr:DescribeImageScanFindings"], Resource = var.ecr },
    { Effect = "Allow", Action = "eks:DescribeCluster", Resource = "arn:aws:eks:us-east-1:${local.account}:cluster/${var.p}" }
  ] })
}
output "ci" { value = aws_iam_role.ci.arn }
output "profile" { value = aws_iam_instance_profile.db.name }
output "app" { value = aws_iam_role.app.arn }
