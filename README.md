# Flask → Jenkins → Terraform → AWS

A complete DevOps pipeline for a containerized Python web API:
**Terraform** provisions AWS (VPC, EC2, ALB, ECR, S3, IAM), a self-hosted **Jenkins**
configures itself as code, and every push to `main` is linted, tested, built into a
**Docker** image, pushed to **ECR** and rolled out with a **zero-downtime blue/green deploy**
behind an Application Load Balancer.

[![CI](https://github.com/maxyana84-lab/flask-jenkins-terraform-aws/actions/workflows/ci.yml/badge.svg)](https://github.com/maxyana84-lab/flask-jenkins-terraform-aws/actions/workflows/ci.yml)

## What CI verifies

The deploy itself runs in Jenkins on AWS (see [the pipeline](#the-pipeline-jenkinsfile)). On every push and pull request, GitHub Actions ([`ci.yml`](.github/workflows/ci.yml)) checks the code without touching AWS:

- **App:** `flake8` and 7 `pytest` tests for `/`, `/echo` and `/health`. Then the Docker image is built, started and smoke-tested with `curl` (`/`, `/health` with the baked-in version, `POST /echo`).
- **Terraform:** `fmt -check`, `validate` and `terraform test` with a mocked AWS provider, in 3 scenarios: the default HTTP setup (two public subnets, blue/green target groups on 8081/8082 with `/health` checks, IMDSv2 enforced), HTTPS with a domain (Route 53 record, ports 80/443), and rejection of a bad `admin_cidr`. The `bootstrap` state module is validated too.
- **Shell:** ShellCheck on `jenkins/install.sh`, `deploy/remote_deploy.sh` and the `user_data` templates.

All three jobs passed on the latest run on `main`.

---

## Architecture

```mermaid
flowchart LR
    dev([Developer]) -- git push --> gh[(GitHub repo)]
    user([Users]) -- HTTP :80 --> alb

    subgraph aws [AWS · VPC 10.20.0.0/16 · 2 public subnets / 2 AZs]
        subgraph jenkins_ec2 [EC2 · Jenkins · Ubuntu 24.04]
            jenkins[Jenkins LTS<br/>JCasC + systemd]
            docker_j[Docker build]
        end

        alb[Application Load Balancer<br/>listener :80]
        tg_b[Target group BLUE<br/>:8081]
        tg_g[Target group GREEN<br/>:8082]

        subgraph app_ec2 [EC2 · App · Docker host]
            blue[container app-blue<br/>:8081 → 8000]
            green[container app-green<br/>:8082 → 8000]
        end

        ecr[(ECR<br/>app images)]
        s3[(S3<br/>build artifacts +<br/>Jenkins setup)]
        ssm[(SSM Parameter Store<br/>admin pwd, SSH key, Slack)]
    end

    gh -- webhook / poll --> jenkins
    jenkins --> docker_j -- push --> ecr
    jenkins -- reports --> s3
    jenkins -. reads secrets at boot .-> ssm
    jenkins -- SSH deploy --> app_ec2
    jenkins -- ModifyListener<br/>blue ⇄ green --> alb
    app_ec2 -- pull --> ecr
    alb --> tg_b --> blue
    alb -.-> tg_g -.-> green
    jenkins -. Slack webhook .-> slack([Slack])
```

| Component | What it is | Why |
|---|---|---|
| **VPC** | 2 public subnets in 2 AZs, IGW, no NAT | An ALB needs two AZs; public subnets avoid NAT gateway cost |
| **Jenkins EC2** | Ubuntu 24.04, `t3.medium`, Elastic IP | CI/CD controller; the fixed IP keeps the URL and DNS stable |
| **App EC2** | Ubuntu 24.04, `t3.micro`, Docker | Runs the `app-blue` / `app-green` containers |
| **ALB** | Listener :80 → blue *or* green target group | Public entry point and the blue/green traffic switch |
| **ECR** | Private image registry, scan on push, keeps 20 images | Bonus: ECR instead of Docker Hub, auth through IAM roles (no passwords) |
| **S3** | Encrypted and versioned, public access blocked | Build artifacts (`builds/<n>/`) and the Jenkins setup scripts |
| **IAM** | One instance role per server, least privilege | Jenkins: push to ECR, write to S3, flip the listener, read its secrets. App: pull from ECR only |
| **SSM Parameter Store** | SecureString parameters | Jenkins admin password, deploy SSH key, Slack URL. Nothing secret in git or user_data |
| **Security groups** | See below | Only the ALB reaches the app; only Jenkins (and you) can SSH to it |

**Network rules:** internet → ALB `:80` · ALB → app `:8081-8082` · Jenkins → app `:22` ·
your IP (`admin_cidr`) → Jenkins `:8080` and `:22` on both servers · with HTTPS enabled, `:80/:443` on Jenkins are open to the world through nginx.

---

## Repository layout

```
.
├── app/                     Python source
│   ├── app.py               Flask API: GET /, POST /echo, GET /health
│   ├── tests/test_app.py    pytest unit tests
│   ├── Dockerfile           multi-stage build, non-root, gunicorn, HEALTHCHECK
│   ├── requirements*.txt    runtime / dev dependencies (pinned)
│   └── setup.cfg            flake8 + pytest settings
├── infra/                   Terraform
│   ├── versions.tf          providers + S3 remote-state backend
│   ├── network.tf           VPC, subnets, routing
│   ├── security_groups.tf
│   ├── compute.tf           Jenkins and App EC2 instances, Elastic IP
│   ├── alb.tf               ALB, blue/green target groups, listener
│   ├── storage.tf           S3 artifacts bucket, ECR repository
│   ├── iam.tf               instance roles and policies
│   ├── secrets.tf           generated admin password and deploy key → SSM
│   ├── dns.tf               optional Route 53 record for Jenkins HTTPS
│   ├── outputs.tf           public IPs, URLs, password command
│   ├── templates/           EC2 user_data (first-boot scripts)
│   ├── tests/               `terraform test` with a mocked AWS provider
│   └── bootstrap/           one-time S3 bucket for remote state
├── jenkins/                 Jenkins setup (uploaded to S3, run on first boot)
│   ├── install.sh           Java, Jenkins LTS, Docker, plugins, secrets, HTTPS
│   ├── plugins.txt          plugins installed up front
│   ├── casc/jenkins.yaml    JCasC: admin user, security, credentials, env, pipeline job
│   ├── systemd/override.conf restart policy + JCasC settings
│   └── nginx/jenkins.conf   reverse proxy for the HTTPS option
├── deploy/remote_deploy.sh  runs on the app host over SSH (start/health-check/stop a colour)
├── Jenkinsfile              declarative CI/CD pipeline
├── docker-compose.yml       local development
└── .github/workflows/ci.yml repository checks (no AWS needed)
```

---

## The pipeline (`Jenkinsfile`)

```mermaid
flowchart LR
    A[Checkout] --> B[Install deps] --> C[Lint<br/>flake8] --> D[Unit tests<br/>pytest] --> E[Build image] --> F[Push to ECR] --> G[Artifacts → S3]
    G --> H[Deploy to<br/>idle colour] --> I[Wait for ALB<br/>healthy, switch] --> J{Health check<br/>via ALB}
    J -- ok --> K[Stop old colour] --> L([Slack ✅])
    J -- fail --> R[Roll listener back] --> M([Slack ❌])
```

**CI**
1. **Checkout** from GitHub. The image tag is the short commit SHA (for example `3f9c2ab`).
2. **Lint**: `flake8`.
3. **Unit tests**: `pytest`, JUnit report published in Jenkins.
4. **Build**: `docker build` with `APP_VERSION=<sha>` baked into the image.
5. **Push** `<sha>` and `latest` to ECR. Auth uses the ECR credential helper with the instance role, so there is no `docker login` and no stored password.
6. **Artifacts**: test report, flake8 output and `build-info.json` go to `s3://<bucket>/builds/<build>/`.

**CD: blue/green, zero downtime**

7. Ask the ALB which colour is live. If blue is live, the new version goes to green, and the other way round.
8. **SSH** to the app host as `deploy` and stream [`deploy/remote_deploy.sh`](deploy/remote_deploy.sh): `docker pull`, start `app-<idle>`, then wait until **its own** `/health` reports the new SHA. A container that never gets healthy is removed and the build fails. Live traffic was never touched.
9. Wait until the ALB marks the idle target group healthy, then **switch the listener**.
10. **Health check through the ALB**: `/health` must return the new SHA 3 times in a row. If it does not, the listener is **rolled back** to the old colour automatically.
11. Stop the old colour. It is kept on disk, so a rollback by hand is a single listener switch.
12. **Slack** notification on success or failure (optional).

`GET /health` returns `{"status":"ok","version":"<sha>"}`. Because the version is checked, the pipeline proves the *new* build is serving, not just that *something* answers.

---

## Setup

### Prerequisites
- An AWS account and credentials with admin rights (`aws configure`, or `AWS_PROFILE`)
- Terraform ≥ 1.10, AWS CLI v2
- This repository public on GitHub. Jenkins clones it anonymously; change `github_repo_url` if you use a fork.

### 1. Remote state (one time)
```bash
cd infra/bootstrap
terraform init
terraform apply                      # creates s3://flask-devops-tfstate-<account-id>
terraform output -raw backend_hcl > ../backend.hcl
cd ..
```
State is encrypted, versioned and locked with S3-native lock files (`use_lockfile`), so no DynamoDB table is needed.

> Prefer local state? Delete the `backend "s3" {}` line in `infra/versions.tf` and skip this step.

### 2. Configure
```bash
cp terraform.tfvars.example terraform.tfvars
# required: your IP, the only address allowed to open Jenkins and SSH
echo "admin_cidr = \"$(curl -s https://checkip.amazonaws.com)/32\"" >> terraform.tfvars
```
Optional variables: `ssh_public_key`, `slack_webhook_url`, `jenkins_domain` + `route53_zone_id` + `letsencrypt_email` (HTTPS), `aws_region`, instance types. See [`variables.tf`](infra/variables.tf).

### 3. Provision
```bash
terraform init -backend-config=backend.hcl
terraform apply
```
Outputs:
```
jenkins_url        = "http://<jenkins-ip>:8080/"
jenkins_public_ip  = "<jenkins-ip>"
app_public_ip      = "<app-ip>"
app_url            = "http://flask-devops-alb-....elb.amazonaws.com/"
ecr_repository_url = "<account>.dkr.ecr.<region>.amazonaws.com/flask-devops-app"
jenkins_admin_password_command = "aws ssm get-parameter ..."
```
Jenkins installs itself on first boot, which takes about 5 minutes. Progress is logged to `/var/log/jenkins-setup.log` on the instance.

### 4. Log in to Jenkins
```bash
$(terraform output -raw jenkins_admin_password_command)   # prints the password
```
Open `jenkins_url` and log in as `admin`. There is no setup wizard: plugins, the admin user, credentials and the **`flask-app`** pipeline job already exist (JCasC).

### 5. Run the pipeline
- Click **Build Now** on `flask-app`, or push to `main`. The job polls GitHub every 5 minutes.
- For instant builds, add a GitHub webhook to `<jenkins_url>github-webhook/` (content type `application/json`, push events). Jenkins must be reachable from GitHub for that: use the HTTPS option, or allow GitHub's [hook IP ranges](https://api.github.com/meta) in the Jenkins security group.

### 6. Verify
```bash
APP=$(terraform output -raw app_url)
curl "$APP"                                   # Hello, DevOps!
curl -X POST -H 'Content-Type: application/json' -d '{"hello":"world"}' "${APP}echo"
curl "${APP}health"                           # {"status":"ok","version":"<commit sha>"}
```
Push another commit and run `while true; do curl -s "${APP}health"; echo; sleep 0.5; done` during the deploy. The version flips from the old SHA to the new one with no failed requests.

### Teardown
```bash
cd infra && terraform destroy
# the state bucket has prevent_destroy; remove it explicitly if you really want to:
# cd bootstrap && terraform destroy   (after removing prevent_destroy)
```

**Approximate cost** (eu-central-1, on-demand): t3.medium + t3.micro + ALB + public IPv4 addresses ≈ **$2–3 per day**. Destroy when you are done.

---

## Local development

```bash
docker compose up --build              # production image → http://localhost:8000
docker compose --profile dev up dev    # Flask dev server with auto-reload → http://localhost:5000
docker compose --profile test run --rm test   # flake8 + pytest in a container
```
Without Docker:
```bash
cd app && python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
flake8 . && pytest -v
```
Terraform checks without an AWS account (mocked provider):
```bash
cd infra && terraform init -backend=false && terraform validate && terraform test
```

---

## Bonus points

| Bonus | Status | Where |
|---|---|---|
| Jenkins on a custom domain + HTTPS | ✅ optional, set `jenkins_domain` + `route53_zone_id` | `dns.tf`, nginx + Let's Encrypt in `jenkins/install.sh` (auto-renew via `certbot.timer`) |
| ECR instead of Docker Hub | ✅ | `storage.tf`, IAM-based auth through the ECR credential helper |
| Docker Compose for local dev | ✅ | `docker-compose.yml` (`app`, `dev`, `test`) |
| Slack webhook for success/failure | ✅ optional, set `slack_webhook_url` | `post { success / failure }` in `Jenkinsfile` |
| systemd for Jenkins persistence | ✅ | `jenkins/systemd/override.conf` (`Restart=always`, starts after Docker, enabled at boot) |
| Blue/green deployment | ✅ | ALB with two target groups, listener switch with automatic rollback |
| Remote state in S3 | ✅ | `infra/bootstrap`, `backend "s3"` with S3-native locking |

---

## Security notes
- **No secrets in git or user_data.** The admin password and deploy key are generated by Terraform and stored in SSM (SecureString). Jenkins reads them at boot through its IAM role. They are also in Terraform state, which is why the state bucket is private and encrypted.
- **Least-privilege IAM.** Jenkins can push only to this ECR repository, modify only this listener and read only `/<project>/jenkins/*` parameters. The app host can only pull images.
- **IMDSv2 required**, hop limit 1, so containers cannot borrow the instance role.
- Jenkins UI and SSH are limited to `admin_cidr`. The app port is reachable only from the ALB. SSH to the app is allowed only from Jenkins and `admin_cidr`. SSM Session Manager works on both instances without SSH.
- Containers run as a non-root user. Images are scanned on push to ECR.
- Encrypted EBS volumes and S3 buckets. S3 public access is blocked.

## Trade-offs (kept simple on purpose)
- Builds run on the Jenkins controller (2 executors). In production you would use separate agents.
- One app instance: blue/green runs as two containers on one host. That gives zero-downtime releases, not high availability. An Auto Scaling group or ECS would be the next step.
- The ALB serves plain HTTP. Adding an ACM certificate and a 443 listener is a small change once a domain exists.
- Jenkins accepts the app host's SSH key on first connection (`StrictHostKeyChecking=accept-new`), inside the VPC.

## Troubleshooting
| Symptom | Check |
|---|---|
| Jenkins URL does not open | Wait ~5 min after `apply`; on the instance run `sudo tail -f /var/log/jenkins-setup.log` and `systemctl status jenkins` (use SSM Session Manager or SSH). Is `admin_cidr` still your IP? |
| `Push to ECR` fails | `cat /var/lib/jenkins/.docker/config.json` should contain `ecr-login`; the instance role must be attached |
| `Deploy` fails on SSH | `/var/log/app-setup.log` on the app host; `deploy` user and `authorized_keys` exist? |
| `Switch traffic` hangs | Target group health in the EC2 console; on the app host `docker ps`, `curl localhost:8081/health` |
