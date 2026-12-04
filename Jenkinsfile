// Merchant Pay CI/CD (Jenkins multibranch pipeline, triggered by a GitHub webhook).
//
//   every branch / PR : lint + tests -> build images -> Trivy scan
//   main              : ... -> push to ECR -> migrate -> rolling deploy to EKS -> smoke test
//                       a failed rollout or smoke test rolls back to the previous revisions
//
// Tests and builds run in containers: the Jenkins host only needs Docker, Trivy, kubectl, the
// AWS CLI and envsubst (terraform/templates/jenkins-user-data.sh.tftpl).
// Jenkins setup (credentials, APP_URL, webhook): docs/deployment.md.
pipeline {
    agent any
    options {
        timestamps()
        disableConcurrentBuilds()           // one deploy at a time
        buildDiscarder(logRotator(numToKeepStr: '20'))
        timeout(time: 45, unit: 'MINUTES')
    }
    environment {
        AWS_REGION      = 'us-east-1'
        VITE_DEMO_TODAY = '2026-11-20'      // must match DEMO_TODAY in deploy/k8s/base/config.yaml
    }
    stages {
        stage('Init') {
            steps {
                script {
                    // Tag = git commit: ECR tags are immutable, so a tag always means one build.
                    env.TAG = env.GIT_COMMIT.take(12)
                    env.ACCOUNT = sh(returnStdout: true,
                        script: 'aws sts get-caller-identity --query Account --output text').trim()
                    env.REGISTRY  = "${env.ACCOUNT}.dkr.ecr.${env.AWS_REGION}.amazonaws.com"
                    env.API_IMAGE = "${env.REGISTRY}/merchantpay-api:${env.TAG}"
                    env.WEB_IMAGE = "${env.REGISTRY}/merchantpay-web:${env.TAG}"
                    currentBuild.description = env.TAG
                }
            }
        }

        stage('Lint and test') {
            parallel {
                // Same base image as src/backend/Dockerfile, same pinned uv. (Astral publishes
                // uv:<version> and uv:python3.12-<distro>, but not the two combined.)
                stage('Backend') {
                    steps {
                        sh '''
                          docker run --rm --user "$(id -u):$(id -g)" \
                            -e HOME=/tmp -e UV_CACHE_DIR=/tmp/uv-cache -e UV_PROJECT_ENVIRONMENT=/tmp/venv \
                            -v "$WORKSPACE:/ws" -w /ws/src/backend \
                            python:3.12-slim sh -c '
                              pip install -q --user --disable-pip-version-check uv==0.12.1 &&
                              export PATH="$HOME/.local/bin:$PATH" &&
                              uv sync --frozen &&
                              uv run ruff check . &&
                              uv run pytest -q &&
                              uv run pytest -q /ws/ops/lambda/incident_handler'
                        '''
                    }
                }
                stage('Frontend') {
                    steps {
                        sh '''
                          docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
                            -v "$WORKSPACE/src/frontend:/app" -w /app node:24-alpine \
                            sh -c 'npm ci --no-audit --no-fund && npx tsc --noEmit'
                        '''
                    }
                }
            }
        }

        stage('Build images') {
            parallel {
                stage('api') { steps { sh 'docker build --pull -t "$API_IMAGE" src/backend' } }
                stage('web') {
                    steps {
                        sh 'docker build --pull --build-arg VITE_DEMO_TODAY="$VITE_DEMO_TODAY" -t "$WEB_IMAGE" src/frontend'
                    }
                }
            }
        }

        stage('Security scan') {
            steps {
                // Full report kept with the build; the build FAILS on fixable CRITICAL issues only.
                sh '''
                  for img in "$API_IMAGE" "$WEB_IMAGE"; do
                    name=$(basename "${img%:*}")
                    trivy image --no-progress --severity HIGH,CRITICAL --format json -o "trivy-$name.json" "$img"
                    trivy image --no-progress --severity CRITICAL --ignore-unfixed --exit-code 1 "$img"
                  done
                  # Misconfigurations in the Kubernetes manifests, Dockerfiles and Terraform (one target
                  # per call). Deliberate exceptions are annotated inline with their reason.
                  for dir in deploy terraform src/backend src/frontend; do
                    trivy config --quiet --severity CRITICAL --exit-code 1 \
                      --skip-dirs "**/node_modules" --skip-dirs "**/.venv" --skip-dirs "**/.terraform" "$dir"
                  done
                '''
            }
            post { always { archiveArtifacts artifacts: 'trivy-*.json', allowEmptyArchive: true } }
        }

        stage('Push to ECR') {
            when { branch 'main' }
            steps {
                sh '''
                  aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$REGISTRY"
                  for img in "$API_IMAGE" "$WEB_IMAGE"; do
                    repo=$(basename "${img%:*}")
                    # Immutable tags: a rebuild of the same commit is already there, keep it.
                    if aws ecr describe-images --repository-name "$repo" --image-ids imageTag="$TAG" >/dev/null 2>&1; then
                      echo "$img already in ECR"
                    else
                      docker push "$img"
                    fi
                  done
                '''
            }
        }

        stage('Deploy to EKS') {
            when { branch 'main' }
            steps {
                // Namespaced ServiceAccount token, not an IAM identity (see deploy/k8s/cluster).
                withCredentials([file(credentialsId: 'eks-deployer-kubeconfig', variable: 'KUBECONFIG')]) {
                    sh 'scripts/deploy.sh eks "$API_IMAGE" "$WEB_IMAGE"'   // rolls back by itself on failure
                }
                script { env.DEPLOYED = 'true' }
            }
        }

        stage('Smoke test') {
            when { branch 'main' }
            steps {
                script {
                    if (!env.APP_URL) {
                        error 'APP_URL is not set (Manage Jenkins > System > Global properties): the HTTPS app URL from make edge'
                    }
                }
                sh '''
                  docker run --rm -v "$WORKSPACE/scripts:/scripts:ro" python:3.12-slim \
                    python /scripts/smoke_test.py "$APP_URL" --demo --wait 120
                '''
            }
        }
    }
    post {
        failure {
            script {
                if (env.DEPLOYED == 'true') {   // deployed, but the smoke test failed
                    withCredentials([file(credentialsId: 'eks-deployer-kubeconfig', variable: 'KUBECONFIG')]) {
                        sh 'scripts/rollback.sh eks'
                    }
                }
            }
        }
        always {
            sh 'docker image prune -f --filter "until=72h" >/dev/null || true'
            cleanWs()
        }
    }
}
