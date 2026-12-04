#!/usr/bin/env bash
# Print a kubeconfig for Jenkins: the jenkins-deployer ServiceAccount token (namespace
# merchantpay only), the cluster's API endpoint and CA. Upload it to Jenkins as a
# "Secret file" credential named eks-deployer-kubeconfig. Never commit the output.
#   scripts/jenkins-kubeconfig.sh > /tmp/jenkins-kubeconfig && chmod 600 /tmp/jenkins-kubeconfig
set -euo pipefail
NS=merchantpay
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CA=$(kubectl -n "$NS" get secret jenkins-deployer-token -o jsonpath='{.data.ca\.crt}')
TOKEN=$(kubectl -n "$NS" get secret jenkins-deployer-token -o jsonpath='{.data.token}' | base64 -d)
cat <<YAML
apiVersion: v1
kind: Config
clusters:
  - name: merchantpay
    cluster: { server: $SERVER, certificate-authority-data: $CA }
users:
  - name: jenkins-deployer
    user: { token: $TOKEN }
contexts:
  - name: jenkins-deployer
    context: { cluster: merchantpay, user: jenkins-deployer, namespace: $NS }
current-context: jenkins-deployer
YAML
