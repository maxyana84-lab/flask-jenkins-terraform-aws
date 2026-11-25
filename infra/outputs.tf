output "jenkins_public_ip" {
  description = "Public (Elastic) IP of the Jenkins server."
  value       = aws_eip.jenkins.public_ip
}

output "jenkins_url" {
  description = "Jenkins web UI."
  value       = local.jenkins_url
}

output "app_public_ip" {
  description = "Public IP of the app (Docker) host."
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "Public URL of the app (through the ALB)."
  value       = "http://${aws_lb.app.dns_name}/"
}

output "ecr_repository_url" {
  description = "ECR repository the pipeline pushes to."
  value       = aws_ecr_repository.app.repository_url
}

output "artifacts_bucket" {
  description = "S3 bucket for build artifacts."
  value       = aws_s3_bucket.artifacts.id
}

output "jenkins_admin_password_command" {
  description = "Run this to print the Jenkins admin password."
  value       = "aws ssm get-parameter --region ${var.aws_region} --with-decryption --name ${aws_ssm_parameter.jenkins_admin_password.name} --query Parameter.Value --output text"
}
