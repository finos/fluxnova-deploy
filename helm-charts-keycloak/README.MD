# Keycloak – Identity Provider for the Fluxnova Sandbox

This directory contains the Helm chart for deploying **Keycloak** on the sandbox EKS cluster
at `auth.fluxnova.finos.org`. Keycloak is the identity provider for the whole demo site:

For a complete isolated dev deployment, including dev host overrides and the required chart
order, follow the repository's [dev environment runbook](../DEV_ENVIRONMENT.md). This page
contains Keycloak-specific secrets, realm, and identity-provider configuration.

- **Self-registration** – visitors sign up with email/password (with email verification once
  SMTP is configured) or via GitHub/Google social login (once FINOS-owned OAuth apps exist).
- **OIDC SSO across both UIs** – the engine webapp (`/fluxnova-monitoring`) and the Control
  Center UI share one Keycloak realm: one registration, one SSO session.
- **Permission scoping & attribution** – self-registered users land in the `fluxnova-users`
  group (seeded, limited authorizations); members of `fluxnova-admin` get full admin rights
  via the engine's built-in admin-auth mapping. Every session and action is tied to a
  registered identity.

| Component | Host | Chart |
|-----------|------|-------|
| Keycloak | `auth.fluxnova.finos.org` | `helm-charts-keycloak/keycloak` |
| Engine (OIDC client `fluxnova-engine`) | `demo.fluxnova.finos.org` | `helm-charts-engine/fluxnova` |
| Control Center (OIDC client `fluxnova-control-center`) | `demo.fluxnova.finos.org` | `helm-charts-ui/fluxnova-ui` |

---

## Prerequisites

- `kubectl` configured against the cluster, `helm` ≥ 3
- nginx Ingress controller and cert-manager + `ClusterIssuer` already installed
  (see `../helm-charts-engine/cluster-issuer.yaml`)
- A DNS record for `auth.fluxnova.finos.org` pointing at the nginx ingress load balancer
  (same target as `demo.fluxnova.finos.org`)
- A PostgreSQL database (or schema) for Keycloak — do **not** share the engine's database

---

## 1. Create the required Secrets

### Keycloak bootstrap admin (master realm)

```bash
kubectl create secret generic keycloak-admin \
  --from-literal=KC_BOOTSTRAP_ADMIN_USERNAME='<admin-username>' \
  --from-literal=KC_BOOTSTRAP_ADMIN_PASSWORD='<strong-password>' \
  -n fluxnova-ns
```

### Keycloak database

```bash
kubectl create secret generic keycloak-db \
  --from-literal=KC_DB_URL='jdbc:postgresql://<db-host>:5432/<keycloak-db-name>' \
  --from-literal=KC_DB_USERNAME='<db-username>' \
  --from-literal=KC_DB_PASSWORD='<db-password>' \
  -n fluxnova-ns
```

### OIDC client secrets (shared with the engine and Control Center charts)

This single Secret feeds the Keycloak realm import **and** both application charts, so the
values always agree. Generate strong random values:

```bash
kubectl create secret generic fluxnova-oidc-clients \
  --from-literal=FXN_ENGINE_OIDC_CLIENT_SECRET="$(openssl rand -hex 32)" \
  --from-literal=FXN_CONTROL_CENTER_OIDC_CLIENT_SECRET="$(openssl rand -hex 32)" \
  --from-literal=FXN_SESSION_SECRET="$(openssl rand -hex 32)" \
  --from-literal=FXN_CSRF_KEY="$(openssl rand -hex 32)" \
  --from-literal=FXN_COOKIE_KEYS="$(openssl rand -hex 32)" \
  --from-literal=FXN_SEED_CLIENT_SECRET="$(openssl rand -hex 32)" \
  -n fluxnova-ns
```

Optional keys in the same Secret (add with `kubectl patch` or recreate):

| Key | Needed when |
|-----|-------------|
| `FXN_SMTP_PASSWORD` | `realm.smtp.enabled=true` (email verification / password reset) |
| `FXN_GITHUB_CLIENT_ID`, `FXN_GITHUB_CLIENT_SECRET` | `realm.identityProviders.github.enabled=true` |
| `FXN_GOOGLE_CLIENT_ID`, `FXN_GOOGLE_CLIENT_SECRET` | `realm.identityProviders.google.enabled=true` |

The realm import file references these values as `${FXN_...}` placeholders, so no secret
material is ever stored in the ConfigMap or in git.

## 2. Apply the TLS certificate

```bash
kubectl apply -f certificate.yaml -n fluxnova-ns
```

## 3. Install / upgrade the chart

```bash
cd helm-charts-keycloak

helm upgrade --install keycloak --namespace fluxnova-ns --create-namespace ./keycloak
```

Or trigger the `Deploy Keycloak to EKS` GitHub Actions workflow (`workflow_dispatch`).

## 4. Verify

```bash
kubectl get pods -n fluxnova-ns -l app=keycloak
kubectl logs -n fluxnova-ns -l app=keycloak --tail=50   # look for "Imported realm fluxnova"
curl -s https://auth.fluxnova.finos.org/realms/fluxnova/.well-known/openid-configuration | head
```

After Keycloak is healthy, create the dedicated seed account described in the engine chart
guide before installing the engine. Then deploy the engine followed by the Control Center
using the [dev environment runbook](../DEV_ENVIRONMENT.md). The charts default to the
production hostnames, so override them for a separate dev environment.

---

## Realm import behaviour

The `fluxnova` realm is imported from a ConfigMap on **first startup only**
(`start --import-realm` skips realms that already exist). After the first deployment,
realm changes must be made in the Keycloak admin console at
`https://auth.fluxnova.finos.org/admin/` — or by deleting the realm and re-importing.

What the imported realm contains:

- Self-registration enabled, email as username, brute-force protection on
  (10 failures → incremental lockout)
- Email verification and password reset — active only once `realm.smtp.enabled=true`
- Groups `fluxnova-users` (default for every new registration) and `fluxnova-admin`
- Confidential OIDC clients `fluxnova-engine` and `fluxnova-control-center`, each with a
  `groups` claim mapper so the applications can authorize by group membership

## Promoting an administrator

1. Log in to the admin console with the bootstrap admin (master realm).
2. Switch to the **fluxnova** realm → **Users** → select the user.
3. **Groups** → **Join Group** → `fluxnova-admin`.

The engine maps this group to full admin authorizations via its admin-auth setting
(`auth.adminAuth.groupName` in `helm-charts-engine/fluxnova/values.yaml`).

## Enabling SMTP (email verification)

1. Add `FXN_SMTP_PASSWORD` to the `fluxnova-oidc-clients` Secret.
2. Set in `keycloak/values.yaml`: `realm.smtp.enabled=true`, `host`, `user`, `from`.
3. For an already-imported realm, configure the same values under
   **Realm settings → Email** in the admin console instead.

## Enabling GitHub / Google social login

1. Create a FINOS-owned OAuth app:
   - GitHub: callback URL `https://auth.fluxnova.finos.org/realms/fluxnova/broker/github/endpoint`
   - Google: redirect URI `https://auth.fluxnova.finos.org/realms/fluxnova/broker/google/endpoint`
2. Add the client id/secret keys to the `fluxnova-oidc-clients` Secret.
3. Set `realm.identityProviders.<provider>.enabled=true` (fresh import) or add the
   identity provider in the admin console (existing realm).

## Anti-abuse posture

- Brute-force protection is enabled in the realm import.
- Email verification (once SMTP is on) gates throwaway registrations.
- Recommended follow-ups for the public signup page: enable **reCAPTCHA** on the
  registration flow (Authentication → Flows → registration → reCAPTCHA, requires site/secret
  keys) and consider rate limiting `/realms/fluxnova/login-actions/*` at the nginx ingress.
  A periodic sandbox reset (drop and re-import the realm plus engine DB) keeps the demo clean.

## Known issues

- **SSO logout**: the platform's SSO logout handler has a known one-line bug (upstream fix
  identified). Until the fix ships in the Run image, logging out of the engine webapp may
  not fully end the Keycloak session; users can end it at
  `https://auth.fluxnova.finos.org/realms/fluxnova/account/`.
- Engine REST now requires a Keycloak JWT in the `x-fxn-identity-token` header.
  The realm import supplies `groups` and the `fluxnova-engine` audience to the
  Modeler and Control Center clients. The Modeler client uses PKCE and permits
  loopback redirects for the desktop application.
- The authorization-seed Job uses the dedicated `fluxnova-seed` client and an
  account in `fluxnova-admin`; configure its credentials in `fluxnova-seed-user`.
