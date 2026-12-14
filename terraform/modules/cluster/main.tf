variable "n" {}
variable "p" {}
variable "appnets" {}
variable "ci" {}
variable "app" {}
variable "cert" {}
resource "aws_iam_role" "eks" {
  for_each           = { control = "eks", node = "ec2" }
  name               = "${var.p}-${each.key}"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "${each.value}.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role_policy_attachment" "policies" {
  for_each   = { AmazonEKSClusterPolicy = "control", AmazonEKSWorkerNodePolicy = "node", AmazonEKS_CNI_Policy = "node", AmazonEC2ContainerRegistryPullOnly = "node", AmazonSSMManagedInstanceCore = "node" }
  role       = aws_iam_role.eks[each.value].name
  policy_arn = "arn:aws:iam::aws:policy/${each.key}"
}
resource "aws_eks_cluster" "this" {
  name     = var.p
  role_arn = aws_iam_role.eks["control"].arn
  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }
  vpc_config {
    subnet_ids              = var.appnets
    endpoint_private_access = true
    endpoint_public_access  = true
  }
  depends_on = [aws_iam_role_policy_attachment.policies]
}
resource "aws_eks_access_entry" "ci" {
  cluster_name      = aws_eks_cluster.this.name
  principal_arn     = var.ci
  kubernetes_groups = ["mentor-deploy"]
}
resource "aws_launch_template" "worker" {
  name_prefix            = "${var.p}-worker-"
  vpc_security_group_ids = [aws_eks_cluster.this.vpc_config[0].cluster_security_group_id, var.n.security_groups.app]
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 24
      encrypted             = true
      delete_on_termination = true
    }
  }
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.p}-node", Project = var.p }
  }
}
resource "aws_eks_node_group" "workers" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${var.p}-workers"
  node_role_arn   = aws_iam_role.eks["node"].arn
  subnet_ids      = var.appnets
  instance_types  = ["m7i-flex.large"]
  ami_type        = "AL2023_x86_64_STANDARD"
  launch_template {
    id      = aws_launch_template.worker.id
    version = tostring(aws_launch_template.worker.latest_version)
  }
  scaling_config {
    min_size     = 2
    desired_size = 2
    max_size     = 4
  }
  lifecycle { ignore_changes = [scaling_config[0].desired_size, scaling_config[0].min_size] }
}
resource "aws_eks_addon" "extra" {
  for_each     = toset(["eks-pod-identity-agent", "metrics-server"])
  cluster_name = aws_eks_cluster.this.name
  addon_name   = each.value
  depends_on   = [aws_eks_node_group.workers]
}
resource "aws_eks_pod_identity_association" "app" {
  cluster_name    = aws_eks_cluster.this.name
  namespace       = "mentors"
  service_account = "mentors"
  role_arn        = var.app
}
locals { group = aws_eks_node_group.workers.resources[0].autoscaling_groups[0].name }
resource "aws_autoscaling_schedule" "peak" {
  for_each               = { before = { cron = "45 11 * * 1-5", size = 3 }, after = { cron = "00 13 * * 1-5", size = 2 } }
  scheduled_action_name  = "${var.p}-${each.key}"
  autoscaling_group_name = local.group
  recurrence             = each.value.cron
  time_zone              = "Asia/Almaty"
  min_size               = each.value.size
  desired_capacity       = each.value.size
  max_size               = 4
}
resource "aws_autoscaling_policy" "cpu" {
  name                   = "${var.p}-workers-cpu"
  autoscaling_group_name = local.group
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification { predefined_metric_type = "ASGAverageCPUUtilization" }
    target_value = 55
  }
}
resource "aws_lb" "app" {
  name                       = "${var.p}-alb"
  security_groups            = [var.n.security_groups.lb]
  subnets                    = [for k in ["public_a", "public_b"] : var.n.subnets[k].id]
  drop_invalid_header_fields = true
}
resource "aws_lb_target_group" "app" {
  name                 = "${var.p}-app"
  port                 = 30080
  protocol             = "HTTP"
  vpc_id               = var.n.vpc
  deregistration_delay = 30
  health_check {
    path                = "/readyz"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}
resource "aws_autoscaling_attachment" "app" {
  autoscaling_group_name = local.group
  lb_target_group_arn    = aws_lb_target_group.app.arn
}
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  certificate_arn   = var.cert
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}
output "host" { value = aws_lb.app.dns_name }
output "lb" { value = aws_lb.app.arn_suffix }
output "tg" { value = aws_lb_target_group.app.arn_suffix }
resource "aws_iam_role_policy_attachment" "metrics" {
  role       = aws_iam_role.eks["node"].name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}
resource "aws_eks_addon" "logs" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "amazon-cloudwatch-observability"
  depends_on   = [aws_eks_node_group.workers, aws_iam_role_policy_attachment.metrics]
}
