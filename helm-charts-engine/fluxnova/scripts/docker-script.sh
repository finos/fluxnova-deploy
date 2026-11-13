#!/bin/bash
set -Eeu

if [[ -z "${DB_PASSWORD:-}" && -n "${DB_PASSWORD_FILE:-}" && -f "${DB_PASSWORD_FILE:-}" ]]; then
  export DB_PASSWORD="$(< "${DB_PASSWORD_FILE}")"
fi

if [[ -z "${SPRING_DATASOURCE_DRIVER_CLASS_NAME:-}" && -n "${DB_DRIVER:-}" ]]; then
  export SPRING_DATASOURCE_DRIVER_CLASS_NAME="${DB_DRIVER}"
fi

if [[ -z "${SPRING_DATASOURCE_PASSWORD:-}" && -n "${DB_PASSWORD:-}" ]]; then
  export SPRING_DATASOURCE_PASSWORD="${DB_PASSWORD}"
fi

if [[ -z "${SPRING_DATASOURCE_USERNAME:-}" && -n "${DB_USERNAME:-}" ]]; then
  export SPRING_DATASOURCE_USERNAME="${DB_USERNAME}"
fi

if [[ -z "${SPRING_DATASOURCE_URL:-}" && -n "${DB_URL:-}" ]]; then
  export SPRING_DATASOURCE_URL="${DB_URL}"
fi

CERT_DIR="${EXTRA_CERTS_DIR:-/fluxnova/certs}"
TRUSTSTORE="/tmp/truststore.jks"
if [ -d "${CERT_DIR}" ] && ls "${CERT_DIR}"/*.crt 1>/dev/null 2>&1; then
  DEFAULT_CACERTS="${JAVA_HOME}/lib/security/cacerts"
  cp "${DEFAULT_CACERTS}" "${TRUSTSTORE}"
  chmod 600 "${TRUSTSTORE}"
  TRUSTSTORE_PASSWORD="${TRUSTSTORE_PASSWORD:-changeit}"

  if [[ "${TRUSTSTORE_PASSWORD}" != "changeit" ]]; then
    keytool -storepasswd \
      -keystore "${TRUSTSTORE}" \
      -storepass changeit \
      -new "${TRUSTSTORE_PASSWORD}"
  fi

  for cert in "${CERT_DIR}"/*.crt; do
    alias=$(basename "${cert}" .crt)
    keytool -importcert -noprompt -trustcacerts \
      -keystore "${TRUSTSTORE}" \
      -storepass "${TRUSTSTORE_PASSWORD}" \
      -alias "${alias}" \
      -file "${cert}"
  done

  export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -Djavax.net.ssl.trustStore=${TRUSTSTORE} -Djavax.net.ssl.trustStorePassword=${TRUSTSTORE_PASSWORD}"
fi

exec sh /fluxnova/start.sh "$@"