#!/bin/sh
# Seeds engine authorizations for the self-registered "fluxnova-users" group
# (idempotent - safe to run again on every `docker compose up`).
#
# Grants:
#   - Webapp ACCESS to tasklist, monitoring, welcome (NOT admin)
#   - CREATE on all deployments
#   - ALL permissions on process definitions, process instances and tasks
#
# The fluxnova-admin group needs no seeding here: it already gets full access
# via the engine's built-in admin-auth property (FLUXNOVA_BPM_RUN_ADMIN_AUTH_*).
set -eu

node <<'NODE'
const engineUrl = process.env.ENGINE_REST_URL || 'http://engine:8080/engine-rest';
const groupId = process.env.SEED_GROUP_ID || 'fluxnova-users';

async function request(url, options) {
  const response = await fetch(url, options);
  if (!response.ok) throw new Error(`${url}: HTTP ${response.status} ${await response.text()}`);
  return response;
}

async function grantIfMissing(token, resourceType, resourceId, permissions, label) {
  const headers = { 'x-fxn-identity-token': token };
  const query = new URLSearchParams({ groupIdIn: groupId, resourceType, resourceId });
  const existing = await (await request(`${engineUrl}/authorization?${query}`, { headers })).json();
  if (existing.some(authorization => authorization.id)) {
    console.log(`Already granted: ${label}`);
    return;
  }

  await request(`${engineUrl}/authorization/create`, {
    method: 'POST',
    headers: { ...headers, 'Content-Type': 'application/json' },
    body: JSON.stringify({ type: 1, permissions, groupId, resourceType, resourceId })
  });
  console.log(`Granted: ${label}`);
}

(async () => {
  console.log(`Waiting for ${engineUrl} to require authentication...`);
  while (true) {
    try {
      const response = await fetch(`${engineUrl}/task`);
      if (response.status === 401) break;
      if (response.ok) throw new Error('Engine REST is not protected by JWT');
    } catch (error) {
      if (error.message === 'Engine REST is not protected by JWT') throw error;
    }
    await new Promise(resolve => setTimeout(resolve, 2000));
  }

  const body = new URLSearchParams({
    grant_type: 'password',
    client_id: process.env.SEED_CLIENT_ID,
    client_secret: process.env.SEED_CLIENT_SECRET,
    username: process.env.SEED_USERNAME,
    password: process.env.SEED_PASSWORD
  });
  const tokenResponse = await request('http://keycloak:8080/realms/fluxnova/protocol/openid-connect/token', {
    method: 'POST',
    body
  });
  const { access_token: token } = await tokenResponse.json();
  if (!token) throw new Error('Keycloak did not return an access token');

  await grantIfMissing(token, 0, 'tasklist', ['ACCESS'], 'tasklist webapp access');
  await grantIfMissing(token, 0, 'monitoring', ['ACCESS'], 'monitoring webapp access');
  await grantIfMissing(token, 0, 'welcome', ['ACCESS'], 'welcome webapp access');
  await grantIfMissing(token, 9, '*', ['CREATE'], 'CREATE on all deployments');
  await grantIfMissing(token, 6, '*', ['ALL'], 'ALL on process definitions');
  await grantIfMissing(token, 8, '*', ['ALL'], 'ALL on process instances');
  await grantIfMissing(token, 7, '*', ['ALL'], 'ALL on tasks');
  console.log('Seeding complete.');
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
NODE
