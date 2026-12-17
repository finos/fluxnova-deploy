# Fluxnova Control Center UI Helm Chart

This chart deploys the Control Center and owns the combined demo Ingress for the engine and UI. For a full dev deployment, follow the repository's [dev environment runbook](../DEV_ENVIRONMENT.md); install Keycloak and the engine first.

## Deploy

The namespace, PostgreSQL, OIDC Secrets, ingress-nginx, cert-manager, and ClusterIssuer must already be configured. In particular, create `fluxnova-oidc-clients` with the Control Center client, session, CSRF, and cookie secrets. See the [Keycloak guide](../helm-charts-keycloak/README.MD) for secret keys.

```bash
helm upgrade --install fluxnova-ui ./helm-charts-ui/fluxnova-ui \
  --namespace fluxnova-ns \
  --set-string image.tag=<tested-control-center-tag>

kubectl rollout status deployment/fluxnova-ui -n fluxnova-ns --timeout=5m
kubectl get ingress,certificates,pods -n fluxnova-ns
```

The chart creates its Ingress and requests the demo TLS certificate using the configured cert-manager issuer. Do not separately apply the legacy `helm-charts-engine/ingress-tls.yaml` or this chart's standalone `ingress-tls.yaml`; the chart-managed Ingress is the current combined route configuration.

## Routing

The paths below use the default demo host. The chart forwards paths unchanged:

| Path | Backend |
|------|---------|
| `/fluxnova-monitoring` | Engine UI, port 8080 |
| `/engine-rest` | Engine REST API, port 8080 |
| `/oauth2`, `/login/oauth2`, `/logout` | Engine OIDC endpoints, port 8080 |
| `/` and other unmatched paths | Control Center, port 4000 |

Keycloak is exposed separately at `auth.fluxnova.finos.org`. For a dev environment, override the public host and OIDC URLs consistently in all three charts; the runbook provides the complete commands.

## Configuration and troubleshooting

Relevant values are in `fluxnova-ui/values.yaml`:

- `image.tag`: Control Center image version; use a tested tag rather than `latest` for deployment.
- `auth.issuer`, `auth.authority`, `auth.authUrl`, `auth.appUrl`: public Keycloak and demo URLs.
- `ingress.host`: public demo hostname; `ingress.tls.secretName` names the TLS Secret.
- `env.FXN_REST_API_URL`: internal engine REST service URL, normally `http://fluxnova-engine:8080/engine-rest`.
- `imagePullSecrets`: set only when the image registry requires authentication.

For startup or 502 errors, check pod logs, events, and Service endpoints:

```bash
kubectl get pods,svc,endpoints -n fluxnova-ns
kubectl logs -n fluxnova-ns deployment/fluxnova-ui --tail=100
kubectl describe pod -n fluxnova-ns -l app=fluxnova-ui
```

