# Fluxnova Dev Environment Deployment

This runbook deploys the Keycloak-backed sandbox into an isolated Kubernetes namespace. It assumes an EKS cluster is available; use a dedicated dev cluster if stronger isolation is required. Commands use Bash syntax and work in Git Bash, WSL, or Linux.

## 1. Prepare the environment

Choose a namespace and two dev-only DNS names. Both names must resolve to the ingress controller's load balancer. Do not reuse the production hostnames.

```bash
export AWS_REGION=us-east-1
export CLUSTER_NAME=<dev-eks-cluster>
export NAMESPACE=fluxnova-dev
export DEMO_HOST=demo-dev.fluxnova.finos.org
export AUTH_HOST=auth-dev.fluxnova.finos.org
export ENGINE_TAG="<tested-engine-tag>"
export UI_TAG="<tested-control-center-tag>"
export KEYCLOAK_TAG="<approved-keycloak-tag>"
export DEMO_URL="https://${DEMO_HOST}"
export AUTH_URL="https://${AUTH_HOST}"
export REALM_URL="${AUTH_URL}/realms/fluxnova"

aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER_NAME"
kubectl get nodes
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
```

The cluster needs worker capacity, an ingress-nginx controller, cert-manager, and the `letsencrypt-cloudflare` ClusterIssuer. For a new cluster, provision these through the approved infrastructure process. Create `cloudflare-api-token-secret` in the `cert-manager` namespace with DNS-edit permissions before enabling the issuer. Allow cluster workloads to reach PostgreSQL and Keycloak's required outbound endpoints.

## 2. Provision databases and Kubernetes secrets

Provision PostgreSQL before deploying workloads. Use separate databases and database users for Keycloak and the engine; they may share a managed PostgreSQL instance. Configure private networking, encryption, backups, and a tested restore path. The Helm charts configure database connections but do not provision PostgreSQL.

Create these secrets in `$NAMESPACE` before installing charts. The commands below show the required keys; replace every placeholder and use your organization's secret manager or other approved secure method to supply real credentials. Do not commit populated values files or expose credentials in shell history or logs.

```bash
kubectl create secret generic keycloak-admin -n "$NAMESPACE" \
  --from-literal=KC_BOOTSTRAP_ADMIN_USERNAME='<dev-admin>' \
  --from-literal=KC_BOOTSTRAP_ADMIN_PASSWORD='<strong-password>'

kubectl create secret generic keycloak-db -n "$NAMESPACE" \
  --from-literal=KC_DB_URL='jdbc:postgresql://<postgres-host>:5432/<keycloak-db>' \
  --from-literal=KC_DB_USERNAME='<keycloak-db-user>' \
  --from-literal=KC_DB_PASSWORD='<strong-password>'

kubectl create secret generic fluxnova-db -n "$NAMESPACE" \
  --from-literal=DB_URL='jdbc:postgresql://<postgres-host>:5432/<engine-db>' \
  --from-literal=DB_USERNAME='<engine-db-user>' \
  --from-literal=DB_PASSWORD='<strong-password>'

kubectl create secret generic fluxnova-oidc-clients -n "$NAMESPACE" \
  --from-literal=FXN_ENGINE_OIDC_CLIENT_SECRET='<random-secret>' \
  --from-literal=FXN_CONTROL_CENTER_OIDC_CLIENT_SECRET='<random-secret>' \
  --from-literal=FXN_SEED_CLIENT_SECRET='<random-secret>' \
  --from-literal=FXN_SESSION_SECRET='<random-secret>' \
  --from-literal=FXN_CSRF_KEY='<random-secret>' \
  --from-literal=FXN_COOKIE_KEYS='<random-secret>'
```

The engine chart currently references an image-pull Secret named `ghcr-secret` by default. If the selected image registry requires authentication, create the Secret with credentials for that registry; otherwise override `imagePullSecrets` to an empty list in the engine Helm command.

Use the secret commands in [the Keycloak deployment guide](helm-charts-keycloak/README.MD) as a template, substituting the dev namespace and database endpoints. Generate distinct strong OIDC and session secrets, store them in a secret manager, and never put secret values in Helm values files or source control. Add SMTP credentials only if email verification/password reset is being tested.

## 3. Install Keycloak

The Keycloak chart's realm import reads the public demo URL and public Keycloak hostname from values. Install it with dev hosts and a pinned image tag:

```bash
helm upgrade --install keycloak ./helm-charts-keycloak/keycloak \
  --namespace "$NAMESPACE" \
  --set-string image.tag="$KEYCLOAK_TAG" \
  --set-string env.KC_HOSTNAME="$AUTH_URL" \
  --set-string realm.appUrl="$DEMO_URL" \
  --set-string ingress.host="$AUTH_HOST"

kubectl rollout status deployment/keycloak -n "$NAMESPACE" --timeout=10m
curl -fsS "${REALM_URL}/.well-known/openid-configuration" >/dev/null
```

After the `fluxnova` realm imports, create a dedicated seed account in that realm, assign it to `fluxnova-admin`, and set a permanent password. Then create the Secret consumed by the engine's post-install authorization-seed Job:

```bash
kubectl create secret generic fluxnova-seed-user -n "$NAMESPACE" \
  --from-literal=username='<seed-account-username>' \
  --from-literal=password='<seed-account-password>'
```

The job also requires the `FXN_SEED_CLIENT_SECRET` key in `fluxnova-oidc-clients`.

## 4. Install the engine

Override the public Keycloak authorization URL and JWT issuer. The token, user-info, and JWKS URLs remain internal service URLs (`http://keycloak:8080`) by default.

```bash
helm upgrade --install fluxnova ./helm-charts-engine/fluxnova \
  --namespace "$NAMESPACE" \
  --set-string image.tag="$ENGINE_TAG" \
  --set-string auth.authorizationUri="${REALM_URL}/protocol/openid-connect/auth" \
  --set-string auth.jwt.issuer="$REALM_URL" \
  --set-string auth.seedAuthorizations.image.tag="$UI_TAG" \
  --set-json 'imagePullSecrets=[]'

kubectl rollout status deployment/fluxnova-engine -n "$NAMESPACE" --timeout=10m
kubectl get jobs -n "$NAMESPACE"
```

Confirm the engine is ready and the `fluxnova-engine-seed-auth` Job completes successfully before proceeding.

## 5. Install the Control Center and app ingress

The UI chart creates the combined demo ingress: specific engine paths route to the engine, and `/` routes to the Control Center. This is the current routing model; do not apply the legacy standalone engine ingress manifests alongside it.

```bash
helm upgrade --install fluxnova-ui ./helm-charts-ui/fluxnova-ui \
  --namespace "$NAMESPACE" \
  --set-string image.tag="$UI_TAG" \
  --set-string env.FLUXNOVA_UI_HOST="$DEMO_HOST" \
  --set-string auth.issuer="$REALM_URL" \
  --set-string auth.authority="$REALM_URL" \
  --set-string auth.authUrl="${REALM_URL}/protocol/openid-connect/auth" \
  --set-string auth.appUrl="$DEMO_URL" \
  --set-string ingress.host="$DEMO_HOST"

kubectl rollout status deployment/fluxnova-ui -n "$NAMESPACE" --timeout=5m
kubectl get ingress,certificates,pods -n "$NAMESPACE"
```

The Keycloak and demo ingresses request separate TLS certificates through their configured cert-manager annotations. Check that both certificates become `Ready` before testing browser login.

## 6. Verify the deployment

- Open `https://$DEMO_HOST`, register a user, and sign in to both the Control Center and engine monitoring UI.
- Confirm a regular user gets the seeded `fluxnova-users` access but not Admin; confirm the seed/admin account has administrator access.
- Confirm anonymous `GET https://$DEMO_HOST/engine-rest/task` returns `401` and authenticated Modeler deployment works.
- Restart the Keycloak and engine pods; confirm accounts, processes, and authorizations persist from their databases.
- Review pod and seed-job logs, ingress events, and certificate status; record results and resolve failures before merging.

Realm import only runs when the realm does not already exist. For subsequent deployments, apply realm changes through Keycloak administration or use a deliberate realm re-import procedure; do not expect a Helm upgrade alone to update an existing realm.

For chart-specific configuration and troubleshooting, see the [engine](helm-charts-engine/README.MD), [Keycloak](helm-charts-keycloak/README.MD), and [Control Center](helm-charts-ui/README.MD) guides.