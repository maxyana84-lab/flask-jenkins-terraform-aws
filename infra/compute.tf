# Latest Ubuntu 24.04 LTS AMI published by Canonical.
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_key_pair" "admin" {
  count      = var.ssh_public_key != "" ? 1 : 0
  key_name   = "${local.name}-admin"
  public_key = var.ssh_public_key
}

# ======================= Jenkins =======================
resource "aws_instance" "jenkins" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.jenkins_instance_type
  subnet_id              = aws_subnet.public[0].id
  vpc_security_group_ids = [aws_security_group.jenkins.id]
  iam_instance_profile   = aws_iam_instance_profile.jenkins.name
  key_name               = one(aws_key_pair.admin[*].key_name)

  user_data = templatefile("${path.module}/templates/jenkins_user_data.sh.tftpl", {
    region            = var.aws_region
    artifacts_bucket  = aws_s3_bucket.artifacts.id
    ssm_prefix        = local.ssm_prefix
    admin_user        = var.jenkins_admin_user
    jenkins_url       = local.jenkins_url
    jenkins_domain    = local.https_enabled ? var.jenkins_domain : ""
    letsencrypt_email = var.letsencrypt_email
    github_repo_url   = var.github_repo_url
    github_branch     = var.github_branch
    ecr_repository    = aws_ecr_repository.app.repository_url
    app_host          = aws_instance.app.private_ip
    alb_dns           = aws_lb.app.dns_name
    listener_arn      = aws_lb_listener.http.arn
    tg_blue_arn       = aws_lb_target_group.app["blue"].arn
    tg_green_arn      = aws_lb_target_group.app["green"].arn
    app_instance_id   = aws_instance.app.id
    # Re-create the instance when the setup scripts change.
    setup_hash = sha1(join("", [for f in local.jenkins_files : filesha1("${path.module}/../jenkins/${f}")]))
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
    encrypted   = true
  }

  # Setup scripts must be in S3 before the instance boots and downloads them.
  depends_on = [aws_s3_object.jenkins_setup]

  tags = { Name = "${local.name}-jenkins" }
}

# Fixed public IP, so the Jenkins URL and DNS record survive a re-create.
resource "aws_eip" "jenkins" {
  domain = "vpc"
  tags   = { Name = "${local.name}-jenkins" }
}

resource "aws_eip_association" "jenkins" {
  instance_id   = aws_instance.jenkins.id
  allocation_id = aws_eip.jenkins.id
}

# ======================= App (Docker host) =======================
resource "aws_instance" "app" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.app_instance_type
  subnet_id              = aws_subnet.public[1].id
  vpc_security_group_ids = [aws_security_group.app.id]
  iam_instance_profile   = aws_iam_instance_profile.app.name
  key_name               = one(aws_key_pair.admin[*].key_name)

  user_data = templatefile("${path.module}/templates/app_user_data.sh.tftpl", {
    deploy_public_key = trimspace(tls_private_key.deploy.public_key_openssh)
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1 # containers cannot reach the instance role
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  tags = { Name = "${local.name}-app" }
}
