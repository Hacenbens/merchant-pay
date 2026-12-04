#!/usr/bin/env bash
# Create the app's Kubernetes Secret once (random values), plus the aws-resources ConfigMap.
# Idempotent: an existing Secret is kept, so re-running never rotates the database password
# (Postgres keeps the password it was initialised with).
#
#   ORIGIN_SECRET  CloudFront's X-Origin-Verify value (terraform output); empty = not enforced (local)
#   OPS_BUCKET     S3 bucket for backups (terraform output); optional
set -euo pipefail
NS=merchantpay

rand() { head -c 48 /dev/urandom | od -An -tx1 | tr -d ' \n'; }  # hex: safe inside a DB URL

if kubectl -n "$NS" get secret merchantpay-secrets >/dev/null 2>&1; then
  echo "secret merchantpay-secrets exists: kept"
  if [ -n "${ORIGIN_SECRET:-}" ]; then  # CloudFront can be added later: update only this key
    kubectl -n "$NS" patch secret merchantpay-secrets --type merge \
      -p "{\"stringData\":{\"ORIGIN_SECRET\":\"${ORIGIN_SECRET}\"}}" >/dev/null
    echo "ORIGIN_SECRET updated (restart web to apply: kubectl -n $NS rollout restart deploy/web)"
  fi
else
  kubectl -n "$NS" create secret generic merchantpay-secrets \
    --from-literal=JWT_SECRET="$(rand)" \
    --from-literal=POSTGRES_PASSWORD="$(rand)" \
    --from-literal=ORIGIN_SECRET="${ORIGIN_SECRET:-}" >/dev/null
  echo "secret merchantpay-secrets created"
fi

if [ -n "${OPS_BUCKET:-}" ]; then
  kubectl -n "$NS" create configmap aws-resources --from-literal=OPS_BUCKET="$OPS_BUCKET" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "configmap aws-resources: OPS_BUCKET=$OPS_BUCKET"
fi
