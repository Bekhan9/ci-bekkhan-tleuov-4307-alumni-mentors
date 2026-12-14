variable "p" {}
variable "n" {}
variable "bucket" {}
variable "profile" {}
variable "ami" {}
variable "hours" {}
variable "days" {}
variable "length" {}
locals {
  primary = cidrhost(var.n.subnets.db_a.cidr, 10)
  replica = cidrhost(var.n.subnets.db_b.cidr, 10)
}
resource "aws_launch_template" "pg" {
  for_each      = { primary = "db_a", replica = "db_b" }
  name_prefix   = "${var.p}-${each.key}-"
  image_id      = var.ami
  instance_type = "t3.small"
  iam_instance_profile { name = var.profile }
  metadata_options { http_tokens = "required" }
  vpc_security_group_ids = [var.n.security_groups.db]
  user_data              = base64gzip(join("\n", ["#!/bin/bash", "export PREFIX=${var.p} ROLE=${each.key} BUCKET=${var.bucket} PRIMARY=${local.primary} SECONDARY=${local.replica} PERIOD=${var.hours} MINLEN=${var.length}", file("${path.module}/bootstrap.sh")]))
  dynamic "block_device_mappings" {
    for_each = { "/dev/sda1" = 12, "/dev/sdf" = 16 }
    content {
      device_name = block_device_mappings.key
      ebs {
        encrypted             = true
        volume_type           = "gp3"
        volume_size           = block_device_mappings.value
        delete_on_termination = true
      }
    }
  }
}
resource "aws_instance" "pg" {
  for_each                    = { primary = "db_a", replica = "db_b" }
  subnet_id                   = var.n.subnets[each.value].id
  private_ip                  = cidrhost(var.n.subnets[each.value].cidr, 10)
  associate_public_ip_address = false
  launch_template {
    id      = aws_launch_template.pg[each.key].id
    version = tostring(aws_launch_template.pg[each.key].latest_version)
  }
  tags        = { Name = "${var.p}-${each.key}" }
  volume_tags = { Name = "${var.p}-${each.key}", SnapshotGroup = var.p }
}
resource "aws_iam_role" "dlm" {
  name               = "${var.p}-snapshots"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "dlm.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}
resource "aws_dlm_lifecycle_policy" "pg" {
  description        = "${var.p} daily PG snapshots"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"
  depends_on         = [aws_iam_role_policy_attachment.dlm]
  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { SnapshotGroup = var.p }
    schedule {
      name = "${var.p}-daily"
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["00:00"]
      }
      retain_rule {
        interval      = var.days
        interval_unit = "DAYS"
      }
      copy_tags = true
    }
  }
}
output "ids" { value = { for k, i in aws_instance.pg : k => i.id } }
output "primary" { value = local.primary }
