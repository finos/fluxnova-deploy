## Creating the Fluxnova Sandbox Cluster on EKS

### 1. Make sure that `eksctl` and `aws` cli commands are installed
```
brew install eksctl awscli
```

### 2. Authenticate using AWS access and secret keys:
```
aws configure
```

### 3. Create the cluster with `eksctl`
```
eksctl create cluster \
  --name fluxnova-sandbox-cluster \
  --region us-east-1 \
  --version 1.35 \
  --nodegroup-name standard-workers \
  --node-type t3.large \
  --nodes 1 \
  --nodes-min 1 \
  --nodes-max 1 \
  --node-volume-size 100 \
  --managed \
  --with-oidc \
  --ssh-access \
  --ssh-public-key fluxnova-cluster-nodes
```

### Upgrading the live cluster / resizing nodes

These steps apply to the existing `fluxnova-sandbox-cluster`, which was originally created on
Kubernetes 1.34 with a `t3.xlarge` node.

#### 1. Upgrade control plane + node group to Kubernetes 1.35

```
# Check current version and that the cluster is healthy
eksctl get cluster --name fluxnova-sandbox-cluster --region us-east-1
kubectl get nodes -o wide

# Step 1: upgrade control plane 1.34 -> 1.35
eksctl upgrade cluster --name fluxnova-sandbox-cluster --region us-east-1 --version 1.35 --approve

# Step 2: upgrade the managed node group (and any add-ons: vpc-cni, kube-proxy, coredns, ebs-csi)
eksctl upgrade nodegroup \
  --cluster fluxnova-sandbox-cluster \
  --region us-east-1 \
  --name standard-workers \
  --kubernetes-version 1.35

eksctl utils update-kube-proxy --cluster fluxnova-sandbox-cluster --region us-east-1 --approve
eksctl utils update-coredns --cluster fluxnova-sandbox-cluster --region us-east-1 --approve
eksctl utils update-aws-node --cluster fluxnova-sandbox-cluster --region us-east-1 --approve

# Verify
kubectl get nodes -o wide
kubectl get pods -A
```

#### 2. Check pod memory usage before resizing the node

`t3.large` has half the vCPU/RAM of `t3.xlarge` (2 vCPU / 8 GiB vs. 4 vCPU / 16 GiB). Confirm there
is enough headroom before downsizing:

```
kubectl top nodes
kubectl top pods -A --sort-by=memory

# Compare against allocatable capacity on the node
kubectl describe node <node-name> | grep -A 5 "Allocated resources"
```

#### 3. Resize the node group to `t3.large`

Managed node groups can't be resized in place — create a new node group with the desired instance
type, drain traffic onto it, then delete the old one.

```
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

# Confirm the new node is Ready, then drain/delete the old one
kubectl get nodes -o wide
eksctl delete nodegroup --cluster fluxnova-sandbox-cluster --region us-east-1 --name standard-workers --drain
```

#### 4. Downsize the Aurora PostgreSQL instance

Current: `db.r6g.large` averaging ~6% CPU, ~10 steady connections, <1 GB data. That workload fits
comfortably on a `db.t4g.medium`

```
# Identify the writer instance in the cluster
aws rds describe-db-clusters --db-cluster-identifier fluxnova-sandbox-cluster \
  --query 'DBClusters[0].DBClusterMembers'

# Take a manual snapshot first (safety net before the resize)
aws rds create-db-cluster-snapshot \
  --db-cluster-identifier fluxnova-sandbox-cluster \
  --db-cluster-snapshot-identifier fluxnova-pre-downsize-$(date +%Y%m%d)

# Modify the instance class (apply immediately causes a short failover/restart;
# omit --apply-immediately to apply in the next maintenance window instead)
aws rds modify-db-instance \
  --db-instance-identifier <writer-instance-id> \
  --db-instance-class db.t4g.medium \
  --apply-immediately

# Watch status until it's "available" again
aws rds describe-db-instances --db-instance-identifier <writer-instance-id> \
  --query 'DBInstances[0].[DBInstanceStatus,DBInstanceClass]'
```

### 4. Install docker-registry secret
```
kubectl create secret docker-registry ghcr-secret \
     --docker-server=ghcr.io \
     --docker-username=<github username> \
     --docker-password=<github pat> \
     --docker-email=<github email address>
```

### 5. Create DB credentials secret (PostgreSQL)

Fluxnova's container entry script supports `DB_*` environment variables and maps them to Spring Boot datasource settings.
Create a single Kubernetes Secret that contains all DB credential values.

Replace the placeholders below with your Postgres connection details:

```
kubectl create secret generic fluxnova-db \
  --from-literal=DB_URL='jdbc:postgresql://<db-host>:5432/<db-name>' \
  --from-literal=DB_USERNAME='<db-username>' \
  --from-literal=DB_PASSWORD='<db-password>' \
  -n fluxnova-ns
```

To verify the secret exists:

```
kubectl describe secret fluxnova-db -n fluxnova-ns
kubectl get secret fluxnova-db -n fluxnova-ns -o jsonpath='{.data}'
```

### 6. Install Nginx Ingress
```
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update

helm install nginx-ingress ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.publishService.enabled=true
```

### 7. Install cert-manager
```
kubectl apply --validate=false -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml

kubectl get pods -n cert-manager
```
Wait for the webhook pod to be Ready (`1/1`).

### 8. Install fluxnova helm chart
```
cd helm-charts-engine
helm install fluxnova --namespace fluxnova-ns --create-namespace ./fluxnova
cd -
```

### 9. Configure with cloudflare
```
kubectl create secret generic cloudflare-api-token-secret \
  --from-literal=api-token=<Cloudflare API token> \
  -n cert-manager

kubectl apply -f helm-charts-engine/cluster-issuer.yaml
kubectl apply -f helm-charts-engine/certificate.yaml -n fluxnova-ns
kubectl apply -f helm-charts-engine/ingress-tls.yaml -n fluxnova-ns
```

### 11. Setup ingress basic auth
```
htpasswd -c auth us3r
kubectl create secret generic basic-auth  --from-file=auth
```

You should now be able to access https://demo.fluxnova.finos.org .

### 12. Cert manager debugging

You can then watch the request as it flows through the various stages: certificates -> certificaterequests -> orders -> challenges.

```
kubectl get certificates -A
kubectl get certificaterequests -A
kubectl get orders -A
kubectl get challenges -A
```

To reset cert manager setup:
```
kubectl delete -f helm-charts-engine/cluster-issuer.yaml
kubectl delete -f helm-charts-engine/certificate.yaml
kubectl delete -f helm-charts-engine/ingress-tls.yaml
kubectl delete certificate fluxnova-tls -n fluxnova-ns
kubectl delete certificaterequest fluxnova-tls -n fluxnova-ns
kubectl delete order fluxnova-tls-1-2206662564 -n fluxnova-ns
```