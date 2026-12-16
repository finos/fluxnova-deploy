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

## Existing sandbox cluster maintenance

The following procedures are specific to the existing `fluxnova-sandbox-cluster`; verify the cluster, node group, Kubernetes version, and maintenance window before running them.

### Upgrade the control plane and node group

The sandbox was originally created on Kubernetes 1.34 and is targeted for Kubernetes 1.35:

```bash
eksctl get cluster --name fluxnova-sandbox-cluster --region us-east-1
kubectl get nodes -o wide

eksctl upgrade cluster \
  --name fluxnova-sandbox-cluster \
  --region us-east-1 \
  --version 1.35 \
  --approve

eksctl upgrade nodegroup \
  --cluster fluxnova-sandbox-cluster \
  --region us-east-1 \
  --name standard-workers \
  --kubernetes-version 1.35

eksctl utils update-kube-proxy --cluster fluxnova-sandbox-cluster --region us-east-1 --approve
eksctl utils update-coredns --cluster fluxnova-sandbox-cluster --region us-east-1 --approve
eksctl utils update-aws-node --cluster fluxnova-sandbox-cluster --region us-east-1 --approve

kubectl get nodes -o wide
kubectl get pods -A
```

### Resize the node group

Before downsizing from `t3.xlarge` to `t3.large` (4 vCPU / 16 GiB to 2 vCPU / 8 GiB), check current usage and allocatable capacity:

```bash
kubectl top nodes
kubectl top pods -A --sort-by=memory
kubectl describe node <node-name> | grep -A 5 "Allocated resources"
```

Managed node groups cannot be resized in place. Create a replacement node group, confirm its node is Ready and workloads are healthy, then drain and delete the old group:

```bash
eksctl create nodegroup \
  --cluster fluxnova-sandbox-cluster \
  --region us-east-1 \
  --name standard-workers-t3large \
  --node-type t3.large \
  --nodes 1 \
  --nodes-min 1 \
  --nodes-max 1 \
  --node-volume-size 100 \
  --managed \
  --ssh-access \
  --ssh-public-key fluxnova-cluster-nodes

kubectl get nodes -o wide
eksctl delete nodegroup \
  --cluster fluxnova-sandbox-cluster \
  --region us-east-1 \
  --name standard-workers \
  --drain
```

### Resize the Aurora PostgreSQL instance

Confirm current workload and instance details before changing the class. Take a manual snapshot first; applying the change immediately can cause a failover or restart, so coordinate an appropriate maintenance window:

```bash
aws rds describe-db-clusters \
  --db-cluster-identifier fluxnova-sandbox-cluster \
  --query 'DBClusters[0].DBClusterMembers'

aws rds create-db-cluster-snapshot \
  --db-cluster-identifier fluxnova-sandbox-cluster \
  --db-cluster-snapshot-identifier fluxnova-pre-downsize-$(date +%Y%m%d)

aws rds modify-db-instance \
  --db-instance-identifier <writer-instance-id> \
  --db-instance-class db.t4g.medium \
  --apply-immediately

aws rds describe-db-instances \
  --db-instance-identifier <writer-instance-id> \
  --query 'DBInstances[0].[DBInstanceStatus,DBInstanceClass]'
```
