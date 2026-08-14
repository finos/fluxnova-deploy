#!/bin/sh
# Seeds engine authorizations for the self-registered "fluxnova-users" group
# (idempotent - safe to run again on every `docker compose up`).
#
# Grants:
#   - Webapp ACCESS to tasklist, monitoring, welcome (NOT admin)
#   - ALL permissions on process definitions, process instances and tasks
#
# The fluxnova-admin group needs no seeding here: it already gets full access
# via the engine's built-in admin-auth property (FLUXNOVA_BPM_RUN_ADMIN_AUTH_*).
set -eu

ENGINE_URL="${ENGINE_REST_URL:-http://engine:8080/engine-rest}"
GROUP_ID="${SEED_GROUP_ID:-fluxnova-users}"

echo "Waiting for $ENGINE_URL to become available..."
until curl -sf "$ENGINE_URL/engine" > /dev/null; do
  sleep 2
done

# resourceType ids per org.finos.fluxnova.bpm.engine.authorization.Resources
APPLICATION=0
PROCESS_DEFINITION=6
TASK=7
PROCESS_INSTANCE=8

grant_if_missing() {
  resourceType="$1"
  resourceId="$2"
  permissionsJson="$3"
  label="$4"

  existing=$(curl -sf "$ENGINE_URL/authorization?groupIdIn=$GROUP_ID&resourceType=$resourceType&resourceId=$resourceId")
  if printf '%s' "$existing" | grep -q '"id"'; then
    echo "Already granted: $label"
    return
  fi

  curl -sf -X POST "$ENGINE_URL/authorization/create" \
    -H "Content-Type: application/json" \
    -d "{\"type\":1,\"permissions\":$permissionsJson,\"groupId\":\"$GROUP_ID\",\"resourceType\":$resourceType,\"resourceId\":\"$resourceId\"}" \
    > /dev/null
  echo "Granted: $label"
}

# Webapp access - tasklist, monitoring, welcome. Admin webapp deliberately excluded.
grant_if_missing "$APPLICATION" "tasklist"   '["ACCESS"]' "tasklist webapp access"
grant_if_missing "$APPLICATION" "monitoring" '["ACCESS"]' "monitoring webapp access"
grant_if_missing "$APPLICATION" "welcome"    '["ACCESS"]' "welcome webapp access"

# Full permissions on process definitions, process instances and tasks.
grant_if_missing "$PROCESS_DEFINITION" "*" '["ALL"]' "ALL on process definitions"
grant_if_missing "$PROCESS_INSTANCE"   "*" '["ALL"]' "ALL on process instances"
grant_if_missing "$TASK"               "*" '["ALL"]' "ALL on tasks"

echo "Seeding complete."
