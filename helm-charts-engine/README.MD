## Prerequisites

### Install Docker

### Install Minikube

```bash
brew install minikube
minikube start -- vm-driver=virtualbox
eval $(minikube docker-env)
```
The “eval” command above associates your Minikube environment to your current shell

### Setup EKS cluster access

```bash
aws configure

aws eks --region us-east-1 update-kubeconfig --name fluxnova-sandbox-cluster
```
You'll need to input `AWS Access Key` and `AWS Secret Key`, which can be created in [IAM > Users section](https://us-east-1.console.aws.amazon.com/iam/home?region=us-east-1#/users) in the AWS Portal.

To test, run `kubectl get nodes`.

### Install Helm

```bash
brew install helm
```

## Helm Charts

This repository includes Helm charts for deploying the application using Kubernetes. The charts are located in the `fluxnova/` directory and are configured to pull images from GitHub Container Registry.

## Deploying with Helm

1. **Create image pull secret** (if using private images):

   ```bash
   kubectl create secret docker-registry ghcr-secret \
     --docker-server=ghcr.io \
     --docker-username=<your-github-username> \
     --docker-password=<your-personal-access-token> \
     --docker-email=<your-email>
   ```
2. **Clone the repository**:

   ```bash
   git clone https://github.com/finos/fluxnova-deploy
   cd fluxnova-deploy
   ```
   
3. **Install the chart**:

   ```bash
    cd helm-charts-engine
    helm install fluxnova --namespace fluxnova-ns --create-namespace ./fluxnova
   ```

4. **Installing ArgoCD**:
   ```bash
    helm repo add argo "https://argoproj.github.io/argo-helm"
    helm repo update
   
    helm install argocd argo/argo-cd \
    -f argo-cd-values.yaml \
    -n argocd --create-namespace
   ```

5. **Check deployment and pod status**:

   ```bash
   kubectl get deployments -n fluxnova-ns
   kubectl get pods -n fluxnova-ns
   ```

## Authentication (OIDC)

The chart deploys the official `finos/fluxnova-bpm-platform` Run image with its bundled
OAuth2/OIDC security module activated (`--oauth2 --rest --webapps`) and configured against
the Keycloak realm at `https://auth.fluxnova.finos.org/realms/fluxnova` (see
`../helm-charts-keycloak/`). A chart-managed ConfigMap replaces the image's argument-ignoring
entrypoint, preserves DB and certificate setup, and forwards the configured arguments to
`start.sh`. The engine source image is unchanged.

- Self-registered users land in the realm's `fluxnova-users` group. A
  post-install/post-upgrade Helm hook Job seeds that group's authorizations via
  the engine REST API (`auth.seedAuthorizations` in `fluxnova/values.yaml`):
  access to the Tasklist, Monitoring and Welcome applications (not Admin), and
   `CREATE` on deployments plus full permissions on process definitions,
   process instances and tasks. Each grant is created only if none exists yet
   for that group/resource, so grants tuned later in the webapp's Admin section
   are never overwritten.
- Engine REST requires a Keycloak JWT with audience `fluxnova-engine`, carried
   in the `x-fxn-identity-token` header. The Keycloak realm chart adds the
   required audience and group claims to the Modeler and Control Center clients.
- The seed Job obtains its token from the dedicated `fluxnova-seed` client.
   Create `fluxnova-seed-user` with `username` and `password` keys for a
   dedicated account in `fluxnova-admin`; add `FXN_SEED_CLIENT_SECRET` to the
   `fluxnova-oidc-clients` Secret. Do not use a personal account for this job.
   Create the account in the `fluxnova` realm, set a permanent password, and
   join it to `fluxnova-admin` before installing/upgrading the engine chart,
   because the seed Job runs as a Helm hook. Then create its Kubernetes Secret:

   ```bash
   kubectl create secret generic fluxnova-seed-user \
      --from-literal=username='<seed-account-username>' \
      --from-literal=password='<seed-account-password>' \
      -n fluxnova-ns
   ```
- Members of `fluxnova-admin` get full admin rights via the Run image's built-in
  admin-auth group mapping (`auth.adminAuth.groupName`).
- The OIDC client secret is read from the `fluxnova-oidc-clients` Kubernetes Secret
  (key `FXN_ENGINE_OIDC_CLIENT_SECRET`) — the same Secret that feeds the Keycloak
  realm import, so the values always agree.
- Deploy Keycloak and create its secrets **before** enabling `auth.enabled` here.
- To run unauthenticated (previous sandbox posture), set `auth.enabled=false`.

All settings live under the `auth:` block in `fluxnova/values.yaml`.