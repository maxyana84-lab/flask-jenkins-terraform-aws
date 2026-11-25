# Traffic rules:
#   internet  -> ALB :80
#   ALB       -> app :8081-8082 (blue/green containers)
#   Jenkins   -> app :22 (deploy over SSH)
#   admin IP  -> Jenkins :8080 (or :80/:443 with a domain) and :22
#   admin IP  -> app :22

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "Public HTTP to the load balancer"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from anywhere"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To blue/green containers"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 8081
  to_port                      = 8082
}

resource "aws_security_group" "jenkins" {
  name        = "${local.name}-jenkins"
  description = "Jenkins controller"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-jenkins" }
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_ui" {
  security_group_id = aws_security_group.jenkins.id
  description       = "Jenkins UI from admin"
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
}

# GitHub webhooks come from GitHub's IP ranges; allow them to reach the
# webhook endpoint. With HTTPS, nginx serves on 80/443 (80 is needed for
# the Let's Encrypt HTTP challenge and redirects to 443).
resource "aws_vpc_security_group_ingress_rule" "jenkins_https" {
  for_each = local.https_enabled ? toset(["80", "443"]) : toset([])

  security_group_id = aws_security_group.jenkins.id
  description       = "HTTP(S) via nginx"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_ssh" {
  security_group_id = aws_security_group.jenkins.id
  description       = "SSH from admin"
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_egress_rule" "jenkins_all" {
  security_group_id = aws_security_group.jenkins.id
  description       = "Outbound: GitHub, ECR, apt, AWS APIs, SSH to app"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "Docker host running the Flask app"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-app" }
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "Blue/green containers from ALB"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 8081
  to_port                      = 8082
}

resource "aws_vpc_security_group_ingress_rule" "app_ssh_from_jenkins" {
  security_group_id            = aws_security_group.app.id
  description                  = "Deploy over SSH from Jenkins"
  referenced_security_group_id = aws_security_group.jenkins.id
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
}

resource "aws_vpc_security_group_ingress_rule" "app_ssh_from_admin" {
  security_group_id = aws_security_group.app.id
  description       = "SSH from admin"
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_egress_rule" "app_all" {
  security_group_id = aws_security_group.app.id
  description       = "Outbound: ECR, apt"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
