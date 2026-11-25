# Secrets are generated here and stored in SSM Parameter Store
# (SecureString). Jenkins reads them at boot through its IAM role, so no
# secret is ever written to git or to EC2 user_data.
#
# Note: generated values are also kept in Terraform state, which is why
# the state lives in an encrypted, private S3 bucket.

resource "random_password" "jenkins_admin" {
  length  = 24
  special = false
}

# Key pair Jenkins uses to SSH into the app host during deploys.
resource "tls_private_key" "deploy" {
  algorithm = "ED25519"
}

locals {
  ssm_prefix = "/${local.name}/jenkins"
}

resource "aws_ssm_parameter" "jenkins_admin_password" {
  name  = "${local.ssm_prefix}/admin_password"
  type  = "SecureString"
  value = random_password.jenkins_admin.result
}

resource "aws_ssm_parameter" "deploy_private_key" {
  name  = "${local.ssm_prefix}/app_ssh_key"
  type  = "SecureString"
  value = tls_private_key.deploy.private_key_openssh
}

resource "aws_ssm_parameter" "slack_webhook" {
  name = "${local.ssm_prefix}/slack_webhook"
  type = "SecureString"
  # SSM cannot store an empty string; the pipeline treats "disabled" as off.
  value = var.slack_webhook_url != "" ? var.slack_webhook_url : "disabled"
}
