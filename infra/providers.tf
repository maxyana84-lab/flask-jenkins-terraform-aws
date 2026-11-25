provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project_name
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name       = var.project_name
  account_id = data.aws_caller_identity.current.account_id
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)

  https_enabled = var.jenkins_domain != "" && var.route53_zone_id != ""
  jenkins_url   = local.https_enabled ? "https://${var.jenkins_domain}/" : "http://${aws_eip.jenkins.public_ip}:8080/"

  # Blue/green: one container per colour on the app host.
  colors = {
    blue  = 8081
    green = 8082
  }
}
