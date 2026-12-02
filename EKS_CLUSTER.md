# EKS Infrastructure for Fluxnova

This guide covers cluster and shared ingress prerequisites. For namespace setup, PostgreSQL, secrets, dev hostname overrides, and the correct Keycloak → engine → Control Center deployment sequence, follow the [dev environment runbook](DEV_ENVIRONMENT.md). Do not use the legacy engine-first deployment order from older instructions; the engine's authorization seed hook requires Keycloak and its seed account.

## Create a development cluster

Install the AWS CLI and `eksctl`, authenticate using your organization's approved AWS method, then choose a supported EKS version and node sizing appropriate for the test. This example keeps the environment separate from the shared sandbox:

```bash
export AWS_REGION=us-east-1
export CLUSTER_NAME=fluxnova-dev
export EKS_VERSION="<currently-supported-eks-version>"
export NODE_TYPE="<approved-dev-instance-type>"

eksctl create cluster \
  --name "$CLUSTER_NAME" \
  --region "$AWS_REGION" \
  --version "$EKS_VERSION" \
  --nodegroup-name standard-workers \
  --node-type "$NODE_TYPE" \
  --nodes 2 \
  --nodes-min 1 \
  --nodes-max 3 \
  --managed \
  --with-oidc

aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER_NAME"
kubectl get nodes
```

Review expected AWS costs and required IAM permissions before creating the cluster. Configure node networking and security groups so workloads can reach the PostgreSQL databases without exposing database ports publicly.

## Install shared ingress and certificate services

Install ingress-nginx and a version-pinned cert-manager release using your organization's approved versions. For ingress-nginx, the Helm chart can publish its load balancer address with:

```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
helm upgrade --install nginx-ingress ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.publishService.enabled=true
```

Wait for the ingress controller to become ready and record its load balancer address. Install cert-manager following its version-specific Helm instructions and wait for its webhook to be ready.

Create DNS records for both dev hosts (`demo-dev...` and `auth-dev...`) pointing to the ingress load balancer. Create the Cloudflare token Secret in the `cert-manager` namespace, then install the repository's ClusterIssuer:

```bash
kubectl create secret generic cloudflare-api-token-secret \
  --from-literal=api-token='<cloudflare-dns-token>' \
  --namespace cert-manager
kubectl apply -f helm-charts-engine/cluster-issuer.yaml
```

The token should have only the DNS permissions required for the dev zone. The Keycloak and UI Helm charts create their Ingress and request separate TLS certificates; do not apply the legacy standalone engine ingress alongside the UI chart's combined demo ingress.

## Certificate troubleshooting

```bash
export NAMESPACE=fluxnova-dev

kubectl get clusterissuer letsencrypt-cloudflare
kubectl get certificates,certificaterequests,orders,challenges -n "$NAMESPACE"
kubectl describe certificate fluxnova-tls -n "$NAMESPACE"
kubectl describe certificate keycloak-tls -n "$NAMESPACE"
kubectl get events -n "$NAMESPACE" --sort-by=.lastTimestamp
```

Check that the `letsencrypt-cloudflare` ClusterIssuer is Ready and that dev DNS points to the ingress load balancer before retrying issuance. To force a fresh certificate request in the isolated dev namespace, remove only its two chart-managed Certificates and TLS Secrets:

```bash
kubectl delete certificate fluxnova-tls keycloak-tls \
  -n "$NAMESPACE" --ignore-not-found
kubectl delete secret fluxnova-tls keycloak-tls \
  -n "$NAMESPACE" --ignore-not-found
kubectl get certificates,orders,challenges -n "$NAMESPACE" --watch
```

The chart Ingresses recreate the Certificates, and cert-manager generates new Order and Challenge names. Do not delete the shared `letsencrypt-cloudflare` ClusterIssuer or hard-code Order names for this reset. Deleting the TLS Secrets can briefly interrupt HTTPS, so use this only in the dedicated dev namespace.