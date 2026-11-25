// CI/CD pipeline for the Flask app.
//
// CI: checkout -> lint -> unit tests -> docker build -> push to ECR -> S3 artifacts
// CD: blue/green deploy to the app host behind the ALB:
//     1. find the live colour from the ALB listener
//     2. SSH to the app host, start the new image in the idle colour
//     3. wait until the ALB sees the idle colour healthy
//     4. switch the listener to it (zero downtime)
//     5. health-check through the ALB; roll back the listener on failure
//     6. stop the old colour
//
// Environment (set by JCasC from Terraform outputs): AWS_REGION, ECR_REPOSITORY,
// ARTIFACTS_BUCKET, APP_HOST, APP_INSTANCE_ID, ALB_DNS, ALB_LISTENER_ARN,
// TG_BLUE_ARN, TG_GREEN_ARN.
// Credentials (JCasC): app-ssh-key (SSH to app host), slack-webhook.

pipeline {
    agent any

    options {
        skipDefaultCheckout()
        timestamps()
        timeout(time: 30, unit: 'MINUTES')
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '30'))
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    env.IMAGE_TAG = sh(script: 'git rev-parse --short=7 HEAD', returnStdout: true).trim()
                    env.IMAGE = "${env.ECR_REPOSITORY}:${env.IMAGE_TAG}"
                    currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.IMAGE_TAG}"
                }
            }
        }

        stage('Install dependencies') {
            steps {
                sh '''
                    python3 -m venv .venv
                    . .venv/bin/activate
                    pip install --quiet --upgrade pip
                    pip install --quiet -r app/requirements-dev.txt
                '''
            }
        }

        stage('Lint') {
            steps {
                sh '''
                    . .venv/bin/activate
                    mkdir -p reports
                    cd app && flake8 . --tee --output-file=../reports/flake8.txt
                '''
            }
        }

        stage('Unit tests') {
            steps {
                sh '''
                    . .venv/bin/activate
                    cd app && pytest -v --junitxml=../reports/junit.xml
                '''
            }
            post {
                always {
                    junit allowEmptyResults: true, testResults: 'reports/junit.xml'
                }
            }
        }

        stage('Build image') {
            steps {
                sh '''
                    docker build --pull \
                        --build-arg APP_VERSION="$IMAGE_TAG" \
                        -t "$IMAGE" \
                        -t "$ECR_REPOSITORY:latest" \
                        app
                '''
            }
        }

        stage('Push to ECR') {
            steps {
                // Auth: ECR credential helper + the Jenkins instance IAM role.
                sh '''
                    docker push "$IMAGE"
                    docker push "$ECR_REPOSITORY:latest"
                '''
            }
        }

        stage('Upload artifacts to S3') {
            steps {
                sh '''
                    cat > reports/build-info.json <<EOF
{"build": "$BUILD_NUMBER", "commit": "$(git rev-parse HEAD)", "image": "$IMAGE", "date": "$(date -u +%FT%TZ)"}
EOF
                    aws s3 cp --recursive reports/ "s3://$ARTIFACTS_BUCKET/builds/$BUILD_NUMBER/"
                '''
            }
        }

        stage('Deploy to idle colour') {
            steps {
                script {
                    def liveTg = sh(
                        script: '''aws elbv2 describe-listeners --listener-arns "$ALB_LISTENER_ARN" \
                                   --query 'Listeners[0].DefaultActions[0].TargetGroupArn' --output text''',
                        returnStdout: true
                    ).trim()
                    def blueIsLive = (liveTg == env.TG_BLUE_ARN)
                    env.LIVE_COLOR   = blueIsLive ? 'blue' : 'green'
                    env.LIVE_TG      = blueIsLive ? env.TG_BLUE_ARN : env.TG_GREEN_ARN
                    env.TARGET_COLOR = blueIsLive ? 'green' : 'blue'
                    env.TARGET_TG    = blueIsLive ? env.TG_GREEN_ARN : env.TG_BLUE_ARN
                    env.TARGET_PORT  = blueIsLive ? '8082' : '8081'
                    echo "Live: ${env.LIVE_COLOR}. Deploying ${env.IMAGE_TAG} to ${env.TARGET_COLOR} (port ${env.TARGET_PORT})."
                }
                sshagent(credentials: ['app-ssh-key']) {
                    sh '''
                        ssh -o StrictHostKeyChecking=accept-new "deploy@$APP_HOST" \
                            bash -s -- deploy "$IMAGE" "$TARGET_COLOR" "$TARGET_PORT" "$IMAGE_TAG" \
                            < deploy/remote_deploy.sh
                    '''
                }
            }
        }

        stage('Switch traffic') {
            steps {
                sh '''
                    echo "Waiting for the ALB to mark $TARGET_COLOR healthy..."
                    aws elbv2 wait target-in-service \
                        --target-group-arn "$TARGET_TG" \
                        --targets "Id=$APP_INSTANCE_ID,Port=$TARGET_PORT"

                    aws elbv2 modify-listener \
                        --listener-arn "$ALB_LISTENER_ARN" \
                        --default-actions "Type=forward,TargetGroupArn=$TARGET_TG" > /dev/null
                    echo "Traffic switched: $LIVE_COLOR -> $TARGET_COLOR"
                '''
            }
        }

        stage('Health check') {
            steps {
                script {
                    try {
                        // 3 consecutive answers with the new version, within ~2 minutes.
                        sh '''
                            ok=0
                            for i in $(seq 1 60); do
                                version=$(curl -fsS --max-time 3 "http://$ALB_DNS/health" \
                                    | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])' 2>/dev/null || true)
                                if [ "$version" = "$IMAGE_TAG" ]; then
                                    ok=$((ok + 1))
                                    [ $ok -ge 3 ] && { echo "Healthy: ALB serves $version"; exit 0; }
                                else
                                    ok=0
                                fi
                                sleep 2
                            done
                            echo "ALB did not serve version $IMAGE_TAG (last: '$version')"
                            exit 1
                        '''
                        sh 'curl -fsS "http://$ALB_DNS/" && echo'
                    } catch (err) {
                        echo "Health check failed. Rolling traffic back to ${env.LIVE_COLOR}."
                        sh '''
                            aws elbv2 modify-listener \
                                --listener-arn "$ALB_LISTENER_ARN" \
                                --default-actions "Type=forward,TargetGroupArn=$LIVE_TG" > /dev/null
                        '''
                        throw err
                    }
                }
            }
        }

        stage('Retire old colour') {
            steps {
                sshagent(credentials: ['app-ssh-key']) {
                    sh '''
                        ssh -o StrictHostKeyChecking=accept-new "deploy@$APP_HOST" \
                            bash -s -- stop "$LIVE_COLOR" < deploy/remote_deploy.sh
                    '''
                }
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'reports/**', allowEmptyArchive: true
            sh '''
                docker rmi "$IMAGE" "$ECR_REPOSITORY:latest" >/dev/null 2>&1 || true
                docker image prune -f >/dev/null 2>&1 || true
            '''
        }
        success {
            notifySlack('good', "Deployed `${env.IMAGE_TAG}` to *${env.TARGET_COLOR}*: http://${env.ALB_DNS}/")
        }
        failure {
            notifySlack('danger', "Pipeline failed at build #${env.BUILD_NUMBER} (`${env.IMAGE_TAG}`). ${env.BUILD_URL}")
        }
        cleanup {
            cleanWs()
        }
    }
}

// Posts to Slack when the slack-webhook credential holds a real URL.
// A notification problem never fails the build.
def notifySlack(String color, String message) {
    catchError(buildResult: null, stageResult: null) {
        withCredentials([string(credentialsId: 'slack-webhook', variable: 'SLACK_URL')]) {
            def payload = groovy.json.JsonOutput.toJson([
                attachments: [[color: color, text: "${env.JOB_NAME}: ${message}".toString()]]
            ])
            writeFile file: '.slack-payload.json', text: payload
            sh '''
                if [ -n "$SLACK_URL" ] && [ "$SLACK_URL" != "disabled" ]; then
                    curl -fsS -X POST -H 'Content-Type: application/json' \
                        --data @.slack-payload.json "$SLACK_URL" > /dev/null
                else
                    echo "Slack webhook not configured, skipping notification."
                fi
            '''
        }
    }
}
