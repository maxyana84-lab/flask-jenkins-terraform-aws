#!/bin/bash
# Installs and configures Jenkins on Ubuntu 24.04:
#   - Java 21 + Jenkins LTS (official apt repo)
#   - Docker, AWS CLI helpers, Python (the pipeline runs on this node)
#   - plugins from plugins.txt (no clicking in the setup wizard)
#   - admin user, credentials and the pipeline job via JCasC (casc/jenkins.yaml)
#   - systemd restart policy (systemd/override.conf)
#   - optional nginx + Let's Encrypt HTTPS when JENKINS_DOMAIN is set
#
# Called by the EC2 user_data on first boot. Safe to re-run.
set -euo pipefail

SETUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS=/etc/jenkins-setup/settings.env
JENKINS_HOME=/var/lib/jenkins
PLUGIN_MANAGER_VERSION=2.16.1

log() { echo "[jenkins-setup] $*"; }

# shellcheck source=/dev/null
source "$SETTINGS"
export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------- packages
log "Installing packages"
apt-get update -y
apt-get install -y ca-certificates curl gnupg fontconfig openjdk-21-jre-headless \
  git jq python3 python3-venv python3-pip docker.io amazon-ecr-credential-helper

# ------------------------------------------------------------------ Jenkins
log "Adding the Jenkins LTS apt repository"
install -d -m 755 /etc/apt/keyrings
curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key \
  -o /etc/apt/keyrings/jenkins-keyring.asc
echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
  > /etc/apt/sources.list.d/jenkins.list
apt-get update -y

# Install systemd override first so the service never starts the wizard.
install -d -m 755 /etc/systemd/system/jenkins.service.d
install -m 644 "$SETUP_DIR/systemd/override.conf" /etc/systemd/system/jenkins.service.d/override.conf
systemctl daemon-reload

apt-get install -y jenkins
systemctl stop jenkins

# Docker for the jenkins user: builds run on this node.
systemctl enable --now docker
usermod -aG docker jenkins

# docker push to ECR authenticates with the instance role (no docker login).
install -d -m 700 -o jenkins -g jenkins "$JENKINS_HOME/.docker"
echo '{"credsStore": "ecr-login"}' > "$JENKINS_HOME/.docker/config.json"
chown jenkins:jenkins "$JENKINS_HOME/.docker/config.json"

# ------------------------------------------------------------------ plugins
log "Installing plugins"
PM_JAR=/opt/jenkins-plugin-manager.jar
curl -fsSL -o "$PM_JAR" \
  "https://repo.jenkins-ci.org/releases/io/jenkins/plugin-management/plugin-management-cli/${PLUGIN_MANAGER_VERSION}/plugin-management-cli-${PLUGIN_MANAGER_VERSION}.jar"
java -jar "$PM_JAR" \
  --war /usr/share/java/jenkins.war \
  --plugin-download-directory "$JENKINS_HOME/plugins" \
  --plugin-file "$SETUP_DIR/plugins.txt"
chown -R jenkins:jenkins "$JENKINS_HOME/plugins"

# ------------------------------------------------------------------ secrets
# Each file in $SECRETS becomes a ${name} variable inside jenkins.yaml.
log "Fetching secrets from SSM Parameter Store"
SECRETS_DIR="$JENKINS_HOME/casc-secrets"
install -d -m 700 -o jenkins -g jenkins "$SECRETS_DIR"
for name in admin_password app_ssh_key slack_webhook; do
  aws ssm get-parameter --region "$AWS_REGION" --with-decryption \
    --name "$SSM_PREFIX/$name" --query Parameter.Value --output text \
    > "$SECRETS_DIR/$name"
done
chown jenkins:jenkins "$SECRETS_DIR"/*
chmod 600 "$SECRETS_DIR"/*

# --------------------------------------------------------------------- JCasC
log "Installing JCasC configuration"
install -d -m 755 -o jenkins -g jenkins "$JENKINS_HOME/casc"
install -m 644 -o jenkins -g jenkins "$SETUP_DIR/casc/jenkins.yaml" "$JENKINS_HOME/casc/jenkins.yaml"

# --------------------------------------------------------------------- start
log "Starting Jenkins"
systemctl enable jenkins
systemctl restart jenkins

for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/login || true)
  [ "$code" = "200" ] && break
  sleep 5
done
log "Jenkins answered /login with HTTP $code"

# ---------------------------------------------------------- optional HTTPS
if [ -n "${JENKINS_DOMAIN:-}" ]; then
  log "Configuring nginx + Let's Encrypt for $JENKINS_DOMAIN"
  apt-get install -y nginx certbot python3-certbot-nginx
  sed "s/__JENKINS_DOMAIN__/$JENKINS_DOMAIN/" "$SETUP_DIR/nginx/jenkins.conf" \
    > /etc/nginx/sites-available/jenkins
  ln -sf /etc/nginx/sites-available/jenkins /etc/nginx/sites-enabled/jenkins
  rm -f /etc/nginx/sites-enabled/default
  nginx -t
  systemctl enable --now nginx
  systemctl reload nginx

  email_args=(--register-unsafely-without-email)
  [ -n "${LETSENCRYPT_EMAIL:-}" ] && email_args=(-m "$LETSENCRYPT_EMAIL")

  # The DNS record is created in the same terraform apply; retry until it
  # resolves and the HTTP challenge succeeds. Renewal runs via certbot.timer.
  for attempt in $(seq 1 20); do
    if certbot --nginx --non-interactive --agree-tos --redirect \
         "${email_args[@]}" -d "$JENKINS_DOMAIN"; then
      log "Certificate issued"
      break
    fi
    log "certbot attempt $attempt failed, retrying in 30s"
    sleep 30
  done
fi

log "Done. Jenkins URL: $JENKINS_URL"
