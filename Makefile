# Merchant Pay - common tasks. Run from the repository root.
BACK := src/backend
FRONT := src/frontend

.PHONY: up down logs migrate seed reset-demo test lint gen-api dev-back dev-front install

install:            ## install backend + frontend dependencies
	cd $(BACK) && uv sync
	cd $(FRONT) && npm install

up:                 ## start Postgres + API (http://localhost:8000/api/docs)
	docker compose up -d --build

down:
	docker compose down

logs:
	docker compose logs -f backend

migrate:            ## apply DB migrations (one-shot container; `make up` already runs it)
	docker compose run --rm migrate

seed reset-demo:    ## wipe + reseed deterministic demo data (+ workbook in data/source/)
	docker compose exec backend python -m app.seed.reset

test:               ## backend tests + incident Lambda tests + frontend typecheck
	cd $(BACK) && uv run pytest -q
	cd $(BACK) && uv run pytest -q ../../ops/lambda/incident_handler
	cd $(FRONT) && npx tsc --noEmit

lint:
	cd $(BACK) && uv run ruff check .
	cd $(FRONT) && npx tsc --noEmit

gen-api:            ## regenerate frontend API types from the FastAPI schema (no server needed)
	cd $(BACK) && uv run python -c "import json; from app.main import create_app; print(json.dumps(create_app().openapi()))" > ../frontend/openapi.json
	cd $(FRONT) && npx openapi-typescript openapi.json -o src/api/schema.d.ts && rm openapi.json

dev-back:           ## run API locally with reload (needs `docker compose up -d db`)
	cd $(BACK) && uv run alembic upgrade head && uv run uvicorn app.main:app --reload

dev-front:          ## run the web app (http://localhost:5173)
	cd $(FRONT) && npm run dev

# ---- Deployment: AWS EKS (Learner Lab) ----------------------------------------------------------
# New lab session: infra-up -> k8s-bootstrap -> release -> eks-seed -> edge -> monitoring
# End of session:  destroy.          Full guide: docs/deployment.md
TF         := terraform -chdir=terraform
TAG        ?= $(shell git rev-parse --short=12 HEAD)
DEMO_TODAY := 2026-11-20
SEED_JOB   := deploy/k8s/jobs/seed-demo.yaml

.PHONY: infra-up kubeconfig k8s-bootstrap images eks-deploy release eks-seed edge monitoring smoke \
        destroy k8s-local k8s-local-down

infra-up:           ## create/update the AWS infrastructure (VPC, EKS, ECR, Jenkins, alarms)
	scripts/tf-bootstrap.sh
	@echo 'admin_cidrs = ["'$$(curl -fsS https://checkip.amazonaws.com)'/32"]' > terraform/admin.auto.tfvars
	@# GitHub adds webhook ranges over time: take today's list (IPv4) from its meta API.
	@curl -fsS https://api.github.com/meta | python3 scripts/github_hook_cidrs.py > terraform/github.auto.tfvars
	$(TF) init -backend-config=backend.hcl -upgrade
	$(TF) apply

kubeconfig:         ## point kubectl at the EKS cluster
	aws eks update-kubeconfig --name $$($(TF) output -raw cluster_name) --region $$($(TF) output -raw region)

k8s-bootstrap: kubeconfig  ## cluster objects + secrets (admin, once per cluster)
	kubectl apply -f deploy/k8s/cluster/storageclass-gp3.yaml
	kubectl apply -k deploy/k8s/cluster
	ORIGIN_SECRET=$$($(TF) output -raw origin_secret) OPS_BUCKET=$$($(TF) output -raw ops_bucket) \
	  scripts/k8s-secrets.sh
	@echo "Jenkins credential: scripts/jenkins-kubeconfig.sh > jenkins-kubeconfig (upload it, then shred it)"

images:             ## build + push both images to ECR, tagged with the git commit
	aws ecr get-login-password --region $$($(TF) output -raw region) | \
	  docker login --username AWS --password-stdin $$($(TF) output -raw ecr_api | cut -d/ -f1)
	docker build -t $$($(TF) output -raw ecr_api):$(TAG) $(BACK)
	docker build --build-arg VITE_DEMO_TODAY=$(DEMO_TODAY) -t $$($(TF) output -raw ecr_web):$(TAG) $(FRONT)
	docker push $$($(TF) output -raw ecr_api):$(TAG)
	docker push $$($(TF) output -raw ecr_web):$(TAG)

eks-deploy:         ## migrate + rolling deploy of TAG (default: the current commit)
	scripts/deploy.sh eks $$($(TF) output -raw ecr_api):$(TAG) $$($(TF) output -raw ecr_web):$(TAG)

release: images eks-deploy  ## first deploy before Jenkins exists (no tests or scan: use the pipeline after)

eks-seed:           ## DESTRUCTIVE: wipe the EKS database and load the demo data
	@read -p "Wipe the EKS database and reseed the demo data? [y/N] " a && [ "$$a" = y ]
	kubectl -n merchantpay delete job seed-demo --ignore-not-found --wait=true
	IMAGE=$$(kubectl -n merchantpay get deploy api -o jsonpath='{.spec.template.spec.containers[0].image}') \
	  envsubst '$${IMAGE}' < $(SEED_JOB) | kubectl apply -f -
	kubectl -n merchantpay wait --for=condition=complete job/seed-demo --timeout=300s
	kubectl -n merchantpay logs job/seed-demo | tail -5

edge:               ## HTTPS entry point (API Gateway) in front of the web load balancer
	@LB=$$(kubectl -n merchantpay get svc web -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'); \
	  test -n "$$LB" || { echo "no load balancer yet: run make release first"; exit 1; }; \
	  echo "origin_domain = \"$$LB\"" > terraform/edge.auto.tfvars
	$(TF) apply
	@echo "App: $$($(TF) output -raw app_url)   (set it as APP_URL in Jenkins)"

monitoring:         ## Prometheus + Grafana (Helm), our dashboard and alert rules
	helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
	helm repo update >/dev/null
	kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 || \
	  kubectl -n monitoring create secret generic grafana-admin --from-literal=admin-user=admin \
	  --from-literal=admin-password=$$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
	helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring \
	  -f deploy/monitoring/values.yaml --wait --timeout 10m
	kubectl apply -k deploy/monitoring
	@echo "Grafana:  kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80"
	@echo "Password: kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d"

smoke:              ## post-deploy checks through the HTTPS entry point, including the demo figures
	python3 scripts/smoke_test.py $$($(TF) output -raw app_url) --demo

destroy:            ## END OF SESSION: delete everything that costs money, then check
	scripts/cleanup.sh

# ---- Same manifests on a local minikube (no AWS needed) -----------------------------------------
k8s-local:          ## build, load into minikube, deploy, seed, smoke test
	docker build -t merchantpay-api:$(TAG) $(BACK)
	docker build --build-arg VITE_DEMO_TODAY=$(DEMO_TODAY) -t merchantpay-web:$(TAG) $(FRONT)
	minikube image load merchantpay-api:$(TAG)
	minikube image load merchantpay-web:$(TAG)
	kubectl config use-context minikube
	kubectl apply -k deploy/k8s/cluster
	scripts/k8s-secrets.sh
	scripts/deploy.sh local merchantpay-api:$(TAG) merchantpay-web:$(TAG)
	kubectl -n merchantpay delete job seed-demo --ignore-not-found --wait=true
	IMAGE=merchantpay-api:$(TAG) envsubst '$${IMAGE}' < $(SEED_JOB) | kubectl apply -f -
	kubectl -n merchantpay wait --for=condition=complete job/seed-demo --timeout=300s
	python3 scripts/smoke_test.py $$(minikube service -n merchantpay web --url | head -1) --demo

k8s-local-down:     ## remove the app from minikube
	kubectl delete namespace merchantpay --ignore-not-found
