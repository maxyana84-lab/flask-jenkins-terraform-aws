variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "eu-central-1"
}

variable "project_name" {
  description = "Prefix for all resource names."
  type        = string
  default     = "flask-devops"
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC."
  type        = string
  default     = "10.20.0.0/16"
}

variable "admin_cidr" {
  description = "Your public IP in CIDR form (e.g. 203.0.113.10/32). Only this range may reach Jenkins UI and SSH."
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0))
    error_message = "admin_cidr must be a valid CIDR, e.g. 203.0.113.10/32."
  }
}

variable "ssh_public_key" {
  description = "Optional SSH public key for admin access to both instances. Leave empty to use SSM Session Manager only."
  type        = string
  default     = ""
}

variable "jenkins_instance_type" {
  description = "Jenkins needs at least 2 GB RAM; t3.medium (4 GB) is comfortable."
  type        = string
  default     = "t3.medium"
}

variable "app_instance_type" {
  description = "Instance type of the Docker host."
  type        = string
  default     = "t3.micro"
}

variable "github_repo_url" {
  description = "Public Git URL that the Jenkins job checks out."
  type        = string
  default     = "https://github.com/maxyana84-lab/flask-jenkins-terraform-aws.git"
}

variable "github_branch" {
  description = "Branch the Jenkins job builds."
  type        = string
  default     = "main"
}

variable "jenkins_admin_user" {
  description = "Jenkins admin username. The password is generated and stored in SSM."
  type        = string
  default     = "admin"
}

variable "slack_webhook_url" {
  description = "Optional Slack Incoming Webhook URL for deploy notifications."
  type        = string
  default     = ""
  sensitive   = true
}

variable "jenkins_domain" {
  description = "Optional domain for Jenkins (e.g. jenkins.example.com). With route53_zone_id set, Jenkins is served over HTTPS (Let's Encrypt)."
  type        = string
  default     = ""
}

variable "route53_zone_id" {
  description = "Optional Route 53 hosted zone ID that owns jenkins_domain."
  type        = string
  default     = ""
}

variable "letsencrypt_email" {
  description = "Email for Let's Encrypt expiry notices (only used with jenkins_domain)."
  type        = string
  default     = ""
}
