resource "aws_security_group" "tier" {
  for_each = toset(["lb", "app", "db"])
  name     = "${var.prefix}-${each.key}"
  vpc_id   = aws_vpc.main.id
  tags     = { Name = "${var.prefix}-${each.key}" }
}
resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each          = toset(["80", "443"])
  security_group_id = aws_security_group.tier["lb"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}
locals {
  links = {
    nodeport    = { src = "lb", dst = "app", port = 30080 }
    sql         = { src = "app", dst = "db", port = 5432 }
    replication = { src = "db", dst = "db", port = 5432 }
  }
}
resource "aws_vpc_security_group_ingress_rule" "links" {
  for_each                     = local.links
  security_group_id            = aws_security_group.tier[each.value.dst].id
  referenced_security_group_id = aws_security_group.tier[each.value.src].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}
resource "aws_vpc_security_group_egress_rule" "links" {
  for_each                     = local.links
  security_group_id            = aws_security_group.tier[each.value.src].id
  referenced_security_group_id = aws_security_group.tier[each.value.dst].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}
resource "aws_vpc_security_group_egress_rule" "updates" {
  for_each          = { app_http = "app", app_https = "app", db_http = "db", db_https = "db" }
  security_group_id = aws_security_group.tier[each.value].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = endswith(each.key, "https") ? 443 : 80
  to_port           = endswith(each.key, "https") ? 443 : 80
}
resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = [for k, s in aws_subnet.tier : s.id if local.subnets[k].tier == "db"]
  tags       = { Name = "${var.prefix}-db-acl" }
}
resource "aws_network_acl_rule" "db" {
  for_each = {
    for k, s in local.subnets : k => s if s.tier != "public"
  }
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100 + index(keys(local.subnets), each.key)
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = each.value.cidr
  from_port      = 5432
  to_port        = 5432
}
resource "aws_network_acl_rule" "traffic" {
  for_each = {
    deny_other_sql = { out = false, num = 120, action = "deny", start = 5432, end = 5432 }
    returns        = { out = false, num = 130, action = "allow", start = 1024, end = 65535 }
    replies        = { out = true, num = 100, action = "allow", start = 1024, end = 65535 }
    http           = { out = true, num = 110, action = "allow", start = 80, end = 80 }
    https          = { out = true, num = 120, action = "allow", start = 443, end = 443 }
  }
  network_acl_id = aws_network_acl.db.id
  rule_number    = each.value.num
  egress         = each.value.out
  protocol       = "tcp"
  rule_action    = each.value.action
  cidr_block     = "0.0.0.0/0"
  from_port      = each.value.start
  to_port        = each.value.end
}
