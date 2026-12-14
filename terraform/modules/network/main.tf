variable "prefix" { type = string }
variable "cidr" { type = string }
locals {
  subnets = {
    for key, number in { public_a = 1, public_b = 2, app_a = 11, app_b = 12, db_a = 21, db_b = 22 } :
    key => { cidr = cidrsubnet(var.cidr, 8, number), zone = "us-east-1${substr(key, -1, 1)}", tier = split("_", key)[0] }
  }
}
resource "aws_vpc" "main" {
  cidr_block           = var.cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}
resource "aws_subnet" "tier" {
  for_each                = local.subnets
  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.value.zone
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = false
  tags                    = merge({ Name = "${var.prefix}-${each.key}" }, each.value.tier == "public" ? { "kubernetes.io/role/elb" = "1" } : each.value.tier == "app" ? { "kubernetes.io/role/internal-elb" = "1" } : {})
}
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.prefix}-igw" }
}
resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${var.prefix}-nat-ip" }
}
resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.tier["public_a"].id
  depends_on    = [aws_internet_gateway.main]
  tags          = { Name = "${var.prefix}-nat-a" }
}
resource "aws_route_table" "tier" {
  for_each = toset(["public", "app", "db"])
  vpc_id   = aws_vpc.main.id
  tags     = { Name = "${var.prefix}-rt-${each.key}" }
}
resource "aws_route" "internet" {
  route_table_id         = aws_route_table.tier["public"].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}
resource "aws_route" "private" {
  for_each               = toset(["app", "db"])
  route_table_id         = aws_route_table.tier[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main.id
}
resource "aws_route_table_association" "tier" {
  for_each       = local.subnets
  route_table_id = aws_route_table.tier[each.value.tier].id
  subnet_id      = aws_subnet.tier[each.key].id
}
output "details" {
  value = {
    vpc             = aws_vpc.main.id
    subnets         = { for k, s in aws_subnet.tier : k => { id = s.id, zone = s.availability_zone, cidr = s.cidr_block } }
    security_groups = { for k, g in aws_security_group.tier : k => g.id }
    routes          = { for k, r in aws_route_table.tier : k => r.id }
  }
}
