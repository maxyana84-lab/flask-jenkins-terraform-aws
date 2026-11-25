# Tests with a mocked AWS provider: no AWS account or credentials
# needed, nothing is created. Run: terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.7" }
  }
  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:eu-central-1:123456789012:loadbalancer/app/flask-devops-alb/0123456789abcdef"
      dns_name = "flask-devops-alb-123.eu-central-1.elb.amazonaws.com"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-central-1:123456789012:targetgroup/flask-devops/0123456789abcdef" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-central-1:123456789012:listener/app/flask-devops-alb/0123456789abcdef/0123456789abcdef" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::flask-devops-artifacts-123456789012" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:eu-central-1:123456789012:repository/flask-devops-app"
      repository_url = "123456789012.dkr.ecr.eu-central-1.amazonaws.com/flask-devops-app"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/flask-devops" }
  }
  mock_resource "aws_instance" {
    defaults = { private_ip = "10.20.1.10", public_ip = "198.51.100.8" }
  }
}

variables {
  admin_cidr = "203.0.113.10/32"
}

run "default_http_setup" {
  command = apply # with the mocked provider nothing is created

  assert {
    condition     = length(aws_subnet.public) == 2
    error_message = "Expected two public subnets (ALB needs two AZs)."
  }
  assert {
    condition     = aws_lb_target_group.app["blue"].port == 8081 && aws_lb_target_group.app["green"].port == 8082
    error_message = "Blue must listen on 8081 and green on 8082."
  }
  assert {
    condition     = aws_lb_target_group.app["blue"].health_check[0].path == "/health"
    error_message = "Target groups must health-check /health."
  }
  assert {
    condition     = length(aws_route53_record.jenkins) == 0 && length(aws_vpc_security_group_ingress_rule.jenkins_https) == 0
    error_message = "No DNS record or 80/443 rules without a domain."
  }
  assert {
    condition     = output.jenkins_url == "http://198.51.100.7:8080/"
    error_message = "Jenkins URL should point at the Elastic IP on 8080."
  }
  assert {
    condition     = aws_instance.jenkins.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 must be enforced."
  }
  assert {
    condition     = strcontains(aws_instance.jenkins.user_data, "APP_HOST=10.20.1.10") && strcontains(aws_instance.jenkins.user_data, "JENKINS_DOMAIN=\n")
    error_message = "Jenkins user_data must carry the app host IP and an empty domain."
  }
  assert {
    condition     = strcontains(aws_instance.app.user_data, "ssh-ed25519 ")
    error_message = "App user_data must install the deploy public key."
  }
  assert {
    condition     = aws_ssm_parameter.slack_webhook.value == "disabled"
    error_message = "Slack must default to disabled."
  }
  assert {
    condition     = strcontains(aws_instance.jenkins.user_data, "ECR_REPOSITORY=123456789012.dkr.ecr.eu-central-1.amazonaws.com/flask-devops-app")
    error_message = "Jenkins must know the ECR repository."
  }
  assert {
    condition     = length(aws_key_pair.admin) == 0
    error_message = "No key pair without ssh_public_key."
  }
}

run "https_with_domain" {
  command = apply

  variables {
    jenkins_domain    = "jenkins.example.com"
    route53_zone_id   = "Z0123456789ABCDEFGHIJ"
    letsencrypt_email = "ops@example.com"
    slack_webhook_url = "https://hooks.slack.com/services/A/B/C"
  }

  assert {
    condition     = length(aws_route53_record.jenkins) == 1
    error_message = "A DNS record must be created for the domain."
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.jenkins_https) == 2
    error_message = "Ports 80 and 443 must open with HTTPS."
  }
  assert {
    condition     = output.jenkins_url == "https://jenkins.example.com/"
    error_message = "Jenkins URL must switch to HTTPS."
  }
  assert {
    condition     = strcontains(aws_instance.jenkins.user_data, "JENKINS_DOMAIN=jenkins.example.com")
    error_message = "install.sh must receive the domain."
  }
}

run "rejects_bad_admin_cidr" {
  command = plan

  variables {
    admin_cidr = "not-a-cidr"
  }

  expect_failures = [var.admin_cidr]
}
