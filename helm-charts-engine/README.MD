## Deploying the sandbox

Use the repository's [dev environment runbook](../DEV_ENVIRONMENT.md) for the full, ordered deployment. It covers PostgreSQL, required Secrets, dev hostname overrides, Keycloak setup, the seed account, and the engine/UI Helm commands. Do not install the engine before Keycloak: the engine chart runs an authorization-seed hook that depends on Keycloak and its seed account.

This chart assumes PostgreSQL and the required Kubernetes Secrets already exist. Its defaults point at the production OIDC hostnames; use the runbook's dev overrides for a separate environment.

For a chart-only preview:

```bash
helm lint ./helm-charts-engine/fluxnova
helm template fluxnova ./helm-charts-engine/fluxnova --namespace fluxnova-dev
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