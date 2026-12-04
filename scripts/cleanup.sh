#!/usr/bin/env bash
# End of every Learner Lab session: delete everything that costs money, then check nothing is left.
# Order matters: the load balancer and EBS volumes are created by Kubernetes, not Terraform, so
# they must go first (otherwise `terraform destroy` hangs on the VPC and volumes keep billing).
#   scripts/cleanup.sh          (asks for confirmation)      FORCE=1 scripts/cleanup.sh  (no prompt)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TF="terraform -chdir=$ROOT/terraform"
REGION=$($TF output -raw region 2>/dev/null || echo us-east-1)
CLUSTER=$($TF output -raw cluster_name 2>/dev/null || true)
VPC=$($TF output -raw vpc_id 2>/dev/null || true)

if [ "${FORCE:-0}" != 1 ]; then
  read -r -p "Destroy the cluster, Jenkins, the API Gateway and the database (S3 backups are kept)? Type 'destroy': " ok
  [ "$ok" = destroy ] || { echo "aborted"; exit 1; }
fi

if [ -n "$CLUSTER" ] && aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" >/dev/null 2>&1; then
  echo "==> Kubernetes-created resources"
  kubectl -n merchantpay delete svc web --ignore-not-found --wait=true          # the load balancer
  helm uninstall monitoring -n monitoring 2>/dev/null || true
  kubectl -n merchantpay delete statefulset postgres --ignore-not-found --wait=true
  kubectl delete pvc --all -n merchantpay --wait=true                             # EBS volumes
  kubectl delete pvc --all -n monitoring --wait=true 2>/dev/null || true
  echo "    waiting for the load balancer and volumes to be released..."
  for _ in $(seq 1 30); do
    lbs=$(aws elbv2 describe-load-balancers --region "$REGION" --query "length(LoadBalancers[?VpcId=='$VPC'])" --output text 2>/dev/null || echo 0)
    pvs=$(kubectl get pv --no-headers 2>/dev/null | wc -l)
    [ "$lbs" = 0 ] && [ "$pvs" = 0 ] && break
    sleep 10
  done
fi

echo "==> terraform destroy"
$TF destroy -auto-approve || { echo "terraform destroy failed: re-run this script" >&2; exit 1; }

echo "==> leftovers check"
left=0
vols=$(aws ec2 describe-volumes --region "$REGION" --filters Name=tag-key,Values=kubernetes.io/created-for/pvc/name \
  --query 'Volumes[].VolumeId' --output text)
[ -n "$vols" ] && { echo "EBS volumes still there: $vols (aws ec2 delete-volume --volume-id ...)"; left=1; }
eips=$(aws ec2 describe-addresses --region "$REGION" --query 'Addresses[?AssociationId==null].PublicIp' --output text)
[ -n "$eips" ] && { echo "unattached Elastic IPs: $eips"; left=1; }
lbs=$(aws elbv2 describe-load-balancers --region "$REGION" --query 'LoadBalancers[].LoadBalancerName' --output text)
[ -n "$lbs" ] && { echo "load balancers still there: $lbs"; left=1; }
[ "$left" = 0 ] && echo "nothing left running: done" || exit 1
