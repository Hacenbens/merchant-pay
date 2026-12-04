# Deployment: Merchant Pay on Amazon EKS (AWS Academy Learner Lab)

The deployment follows the ShopOps method from the DevOps module (Terraform → Jenkins → Docker →
Trivy → ECR → EKS, Prometheus/Grafana, CloudWatch → SNS → Lambda), adapted to this app: 2 services
(api, web) and Postgres, plus HTTPS through an API Gateway HTTP API (CloudFront is not available in
the Learner Lab).

## 1. Architecture

```
 browser ──HTTPS──► API Gateway ──HTTP + X-Origin-Verify──► NLB ──► web (nginx, 2-3 pods)
                   (AWS certificate,  + X-Viewer-Address             │  /api/*  + X-Client-IP
                    rate limit 100/s)                                ▼
                                                               api (FastAPI, 2-4 pods) ──► postgres (StatefulSet, gp3)
                                                                     ▲                          │ nightly pg_dump
 GitHub ──webhook──► Jenkins (EC2) ── test → build → Trivy → ECR → migrate Job → rollout → smoke test
                                                                                                ▼
 Prometheus + Grafana (namespace monitoring) ◄── /metrics            S3 (backups, incident reports)
 CloudWatch alarm (node CPU > 75 %) ──► SNS ──► Lambda ──► DynamoDB incidents + S3 report
 Terraform: VPC (2 AZ, public subnets, no NAT), EKS, ECR, S3, DynamoDB, Jenkins, alarm, Lambda, API Gateway
```

| Layer | Where |
|---|---|
| Infrastructure | `terraform/` (state in S3, native lock file) |
| Cluster objects (admin) | `deploy/k8s/cluster/` |
| Application | `deploy/k8s/base/` + `overlays/eks` (AWS) / `overlays/local` (minikube) |
| One-off Jobs | `deploy/k8s/jobs/migrate.yaml` (every deploy), `seed-demo.yaml` (by hand) |
| Pipeline | `Jenkinsfile` → `scripts/deploy.sh`, `scripts/rollback.sh`, `scripts/smoke_test.py` |
| Monitoring | `deploy/monitoring/` (Helm values, ServiceMonitor, alert rules, dashboard) |
| Incident Lambda | `ops/lambda/incident_handler/` |

## 2. Before the first session (once)

Tools on the admin laptop: AWS CLI v2, Terraform ≥ 1.10, kubectl, Helm 3, Docker, envsubst
(`gettext`), Python 3.

1. Start the Learner Lab, copy the AWS CLI credentials into `~/.aws/credentials` (they change every
   session).
2. Check the role: `aws iam get-role --role-name LabRole`.
3. Check the EKS version is offered: `aws eks describe-cluster-versions --default-only`, and set
   `eks_version` in `terraform/variables.tf` if 1.37 is no longer the default (a version in extended support costs ~6x more per hour).

## 3. Every session: from zero to a live app (~35 min, mostly EKS creation)

```bash
make infra-up        # state bucket + budget, then terraform apply (~20 min). Writes your IP to admin.auto.tfvars
make k8s-bootstrap   # kubeconfig, namespace, gp3, Jenkins account, secrets
make release         # build + push images (tag = commit), migrate, rolling deploy
make eks-seed        # DESTRUCTIVE: load the demo data (asks for confirmation)
make edge            # HTTPS entry point (API Gateway) in front of the load balancer (~1 min). Prints the app URL
make smoke           # 15 checks through the HTTPS URL, including the demo figures
make monitoring      # Prometheus + Grafana + our dashboard and alerts (~5 min)
```

The state survives between sessions (S3), but the cluster does not: `make destroy` at the end of
every session, `make infra-up` at the start of the next one.

## 4. Jenkins (once per session, after `make infra-up`)

1. Open `terraform output jenkins_url`. Initial password: connect with Session Manager
   (`aws ssm start-session --target $(terraform -chdir=terraform output -raw jenkins_instance_id)`),
   then `sudo cat /var/lib/jenkins/secrets/initialAdminPassword`.
2. Install the suggested plugins (they include Pipeline, Git, GitHub Branch Source, Credentials,
   Timestamper, Workspace Cleanup).
3. Credentials → add a **Secret file** named `eks-deployer-kubeconfig`:
   ```bash
   scripts/jenkins-kubeconfig.sh > jenkins-kubeconfig   # upload it, then: shred -u jenkins-kubeconfig
   ```
   It holds a token for the `merchantpay` namespace only: it can deploy, it cannot read Secrets.
4. Manage Jenkins → System → Global properties → environment variable `APP_URL` = the HTTPS
   URL from `make edge` (`https://<id>.execute-api.us-east-1.amazonaws.com`).
5. New item → **Multibranch Pipeline** → GitHub source (this repository), script path `Jenkinsfile`.
6. GitHub repository → Settings → Webhooks → `http://<jenkins EIP>:8080/github-webhook/`, content type
   `application/json`, push + pull request events.

### What the pipeline does

| Stage | Every branch / PR | `main` |
|---|---|---|
| Lint and test (backend 138 tests, Lambda tests, frontend typecheck) | ✅ | ✅ |
| Build images (tag = 12-character commit SHA) | ✅ | ✅ |
| Trivy: image vulnerabilities + config scan; **fails on CRITICAL** (fixable) | ✅ | ✅ |
| Push to ECR (immutable tags; an existing tag is kept) | | ✅ |
| `scripts/deploy.sh eks`: migrate Job → apply → rollout status | | ✅ |
| `scripts/smoke_test.py --demo` through the HTTPS URL | | ✅ |
| On failure after deploy: `scripts/rollback.sh eks` | | ✅ |

## 5. Releases, rollbacks and migrations

- **Zero downtime:** `maxUnavailable: 0`, readiness on `/ready` (database reachable), a 10 s
  `preStop` drain, and a PodDisruptionBudget. Measured on minikube: 3,902 requests during a rolling
  restart, 0 failures.
- **A broken build never replaces a working one:** the old pods keep serving until the new ones are
  ready. If the rollout or the smoke test fails, `rollback.sh` returns each deployment the release
  changed to its exact previous revision, and leaves the others alone.
- **Migrations run once per deploy** (a Job), before the rollout. A failed migration stops the
  deploy before any pod changes. Migrations are **not** rolled back, so they must stay backward
  compatible: add a column in one release, use it in the next, remove old ones a release later.
- **Manual rollback:** `kubectl -n merchantpay rollout history deploy/api`, then
  `kubectl -n merchantpay rollout undo deploy/api --to-revision=<n>`.

## 6. Security model

| Concern | How |
|---|---|
| AWS credentials | None stored: Terraform runs with the lab session, Jenkins/Lambda/nodes use LabRole |
| Cluster access | EKS API private in the VPC + public only from `admin_cidrs`; Jenkins uses a namespaced token |
| Secrets | `merchantpay-secrets` created by `scripts/k8s-secrets.sh` (random, never in Git); the API refuses to start in prod with the dev secret or insecure cookies |
| Entry point | API Gateway only: it overwrites `X-Origin-Verify` with a secret on every request; nginx returns 403 without it. The gateway also rate-limits (100 req/s, bursts of 200) |
| Client IP (login throttle) | API Gateway overwrites `X-Viewer-Address` with the caller's IP; nginx passes it as `X-Client-IP`, which the API believes only from the pod network |
| Pods | Non-root, read-only root filesystem, no capabilities, seccomp, `restricted` Pod Security; default-deny NetworkPolicies |
| Images | Pinned bases, non-root, Trivy gate, immutable ECR tags, scan on push |
| Browser | CSP `script-src 'self'`, HSTS, nosniff, frame-deny; API responses `no-store` |

**Accepted exceptions** (annotated inline where Trivy reports them):

- public EKS endpoint, restricted to the admin IP;
- Jenkins outbound traffic to any address (package mirrors);
- public subnets (no NAT, to save cost);
- SNS without a customer KMS key (CloudWatch could not publish to it);
- S3 encrypted with SSE-S3;
- the Jenkins role may change Services and NetworkPolicies (needed by `kubectl apply`).

**Known limitations:**

- API Gateway → load balancer is plain HTTP (no domain, so no certificate). The origin secret
  travels over that hop; with a domain, add an ACM certificate to the load balancer and use `https://`
  in the integration.
- No edge caching of static files (CloudFront would have cached `/assets/`): fine at demo traffic.
- API Gateway limits: 29 s per request and 10 MB bodies, far above what the app needs.

## 7. Monitoring and incidents

- **Grafana** (private):
  ```bash
  kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
  ```
  Then open the dashboard "Merchant Pay: API and pods". It shows request rate, error rate, p95
  latency per route, logins failed or throttled, CPU and memory per pod, HPA replicas and restarts.
- **Alert rules** (`deploy/monitoring/rules.yaml`):
  - `ApiErrorRateHigh`, `DashboardSlow`, `LoginFailuresSpike`;
  - `PodCrashLooping`, `PostgresDown`, `ApiNotReady`, `BackupFailed`.

  Each one has a `runbook` line.
- **Alert-rule drill (crash loop):**
  ```bash
  kubectl -n merchantpay set env deploy/api DATABASE_URL=bad://
  ```
  Watch `PodCrashLooping` fire, then `make eks-deploy` to restore.
- **CloudWatch → Lambda drill** (no need to load the CPU):
  ```bash
  aws cloudwatch set-alarm-state --alarm-name merchantpay-nodes-cpu-high \
    --state-value ALARM --state-reason "drill"
  ```
  Then check:
  ```bash
  aws dynamodb scan --table-name merchantpay-incidents --max-items 5
  aws s3 ls s3://$(terraform -chdir=terraform output -raw ops_bucket)/incidents/ --recursive
  ```
- **Load test for the HPA:** run `hey -z 3m -c 50 <APP_URL>/api/v1/merchant/me` from the laptop,
  then `kubectl -n merchantpay get hpa -w`.

## 8. End of session (mandatory)

```bash
make destroy    # asks you to type "destroy"
```

1. Deletes the load balancer and the EBS volumes. Kubernetes created them, so Terraform can't.
2. Runs `terraform destroy`.
3. Lists anything still billing: volumes, unattached Elastic IPs, load balancers.

The Terraform state bucket, the ops bucket (Postgres backups, incident reports) and the $10 budget
are kept.

## 9. Local rehearsal (no AWS)

```bash
minikube start --cpus=4 --memory=6g --addons=metrics-server
make k8s-local      # same manifests and scripts as EKS: build, deploy, seed, smoke test
make k8s-local-down
```

## 10. Mapping to the course deliverables

| Deliverable | Where |
|---|---|
| IaC: VPC without NAT, EKS + 2 t3.medium (LabRole), remote state, clean apply/destroy | `terraform/`, `scripts/tf-bootstrap.sh`, `scripts/cleanup.sh` |
| CI/CD: webhook, build, Trivy, ECR, EKS deploy, rollout check | `Jenkinsfile` |
| Kubernetes: probes, rolling update/rollback, HPA | `deploy/k8s/base/`, `scripts/deploy.sh`, `scripts/rollback.sh` |
| Observability: Prometheus + Grafana on gp3, exported dashboard, tested alert rule | `deploy/monitoring/` |
| Managed + serverless: DynamoDB (incidents), CloudWatch → SNS → Lambda → DynamoDB + S3 | `terraform/alerting.tf`, `ops/lambda/` |
| Security + cost control: LabRole only, restricted ports, verified cleanup | §6, `make destroy` |
| Documentation | this file, `README.md`, `docs/demo_runbook.md` |

Our app has no shopping cart, so the brief's DynamoDB `carts` table becomes the `incidents` table,
which the app's incident Lambda uses. Terraform state locking uses S3's native lock file, which
replaces the DynamoDB lock table (deprecated since Terraform 1.11).

## 11. Walkthrough: the first deployment on AWS (4 December 2026)

Every step of §3, run on the Learner Lab and captured as it happened. The account ID and the Jenkins IP are
masked. The URL `https://mk0j0yn3eg.execute-api…` belonged to that session's API Gateway; each session
gets a new one.

### 1. `make infra-up`: the infrastructure (Terraform)

The VPC, EKS 1.37 with its 2 nodes `Ready`, the 5 add-ons running, ECR, the ops bucket, Jenkins and the
alarm chain.

![make infra-up](screenshots/deploy/01-infra.png)

### 2. `make k8s-bootstrap`: the namespace, secrets and Jenkins account

The namespace enforces the `restricted` Pod Security level. The Jenkins account can roll out
deployments but **cannot read secrets**.

![make k8s-bootstrap](screenshots/deploy/02-bootstrap.png)

### 3. `make release`: images to ECR, migration, rolling deploy

The migration runs as a Job before the rollout. Both deployments run 2 replicas, each with an HPA and
a PodDisruptionBudget. The NLB is created by Kubernetes.

![make release](screenshots/deploy/03-release.png)

### 4. `make eks-seed`: the demo data

The seed runs as a Job. The 2 alerts on the demo merchant are computed at load time.

![make eks-seed](screenshots/deploy/04-seed.png)

### 5. `make edge`: HTTPS through API Gateway

The app answers over HTTPS. Going around the gateway straight to the load balancer gets a **403**,
because the origin secret is missing.

![make edge](screenshots/deploy/05-edge.png)

### 6. `make smoke`: 15 checks through HTTPS

The checks cover:

- the security headers;
- the anonymous refusal;
- login with the `Secure` cookie, which proves HTTPS works end to end;
- tenant isolation;
- the dashboard total against the ledger, to the centime;
- both alerts and the +15% simulation.

![make smoke](screenshots/deploy/06-smoke.png)

### 7. The live app

![The app over HTTPS](screenshots/deploy/07-app-https.png)

### 8. `make monitoring`: Prometheus and alert rules

Both api pods are scraped, with requests counted per route template, and the 7 alert rules are
loaded.

![make monitoring](screenshots/deploy/08-monitoring.png)

### 9. Incident drill: CloudWatch → SNS → Lambda → DynamoDB and S3

The alarm is forced to `ALARM`. The Lambda records the incident in DynamoDB and writes a JSON report
to S3. It does the same when the alarm returns to `OK`.

![Incident drill](screenshots/deploy/09-incident-drill.png)

### 10. Grafana: the "Merchant Pay: API and pods" dashboard

These are the panels after a few minutes of smoke-test traffic:

- requests and p95 latency per route;
- responses by status, and failed or throttled logins;
- CPU and memory per pod;
- HPA replicas and container restarts.

![Grafana dashboard](screenshots/deploy/10-grafana.png)

### What this first run changed

The Learner Lab blocks some calls that the documentation doesn't mention, and the first real
deploy also found bugs that the local rehearsal could not:

| Found | Fix |
|---|---|
| EKS 1.34 had entered paid extended support 2 days earlier (~6× the hourly price) | `eks_version` = 1.37 |
| CloudFront is denied entirely (`cloudfront:*`) | HTTPS through an API Gateway HTTP API (`terraform/edge.tf`) |
| `s3:GetBucketObjectLockConfiguration` is denied, so the `aws_s3_bucket` resource broke every plan, `destroy` included | The ops bucket is created by `scripts/tf-bootstrap.sh`; Terraform manages its settings |
| The admin IP changed during the session (ISP reassignment): `kubectl` timed out | Re-run `make infra-up` (it rewrites `admin.auto.tfvars`) |
| `deploy.sh` migrated before Postgres existed (only visible on a brand-new cluster) | On a first deploy the overlay is applied first, and the script waits for Postgres |
| nginx refused to start with the real 48-character origin secret (`map_hash_bucket_size`) | `map_hash_bucket_size 128` |
| Grafana was `OOMKilled` at 256 MiB when the dashboard opened | 256 MiB requested, 512 MiB limit |
| HPA and restart panels looked empty: Grafana only draws visible panels | (screenshot taken in a taller window) |

Two steps were left to the team:

- **Jenkins setup (§4):** the initial admin password and the GitHub webhook belong to the team.
- **`make destroy`:** run at the end of the session.
