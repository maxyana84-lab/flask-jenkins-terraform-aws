# Optional (bonus): jenkins.<your-domain> -> Jenkins Elastic IP.
# install.sh then requests a Let's Encrypt certificate and serves
# Jenkins over HTTPS through nginx.
resource "aws_route53_record" "jenkins" {
  count = local.https_enabled ? 1 : 0

  zone_id = var.route53_zone_id
  name    = var.jenkins_domain
  type    = "A"
  ttl     = 60
  records = [aws_eip.jenkins.public_ip]
}
