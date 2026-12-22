#!/usr/bin/env bash
# ==============================================================================
# scripts/check_security_invariants.sh: Static Security & Supply-Chain Guardrails
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

FAIL=0

err() {
    echo "FAIL: $1" >&2
    FAIL=1
}

echo "=== Checking zero ':latest' image tags across compose files and Dockerfiles ==="
if grep -rnE 'image:.*:latest|FROM .*:latest' docker-compose*.yml docker/*/Dockerfile 2>/dev/null; then
    err "Found floating ':latest' image tag"
else
    echo "✓ No ':latest' tags found."
fi

echo "=== Checking zero hardcoded fallback encryption keys or SQL passwords ==="
if grep -rn "ThisIsA32ByteLongEncryptionKey123!" docker-compose.cloud.yml docker-compose.prod.yml 2>/dev/null; then
    err "Found hardcoded fallback Lakekeeper encryption key in prod/cloud compose"
fi
if grep -rnE "PASSWORD 'context_engine_(rw|ro)'" docker/postgres/init-context-engine.sql 2>/dev/null; then
    err "Found hardcoded Context Engine role password in SQL"
fi
if grep -rnE "password = 'postgres'|s3\.(access|secret)\.key = 'minioadmin'" sql/01_telemetry_streaming_pipeline.sql 2>/dev/null; then
    err "Found hardcoded credentials in sql/01_telemetry_streaming_pipeline.sql"
fi
echo "✓ No forbidden hardcoded secrets found."

echo "=== Checking zero 0.0.0.0 host port exposure in prod and cloud compose ==="
if grep -nE '^[[:space:]]*ports:[[:space:]]*$' docker-compose.prod.yml >/dev/null 2>&1; then
    err "docker-compose.prod.yml must not publish any host ports"
fi
while IFS= read -r line; do
    if [[ ! "${line}" =~ 127\.0\.0\.1: ]]; then
        err "Non-loopback port binding in docker-compose.cloud.yml: ${line}"
    fi
done < <(awk '
    /^[[:space:]]*ports:[[:space:]]*$/ { in_ports=1; next }
    in_ports && /^[[:space:]]*-[[:space:]]*/ { print; next }
    in_ports && !/^[[:space:]]*$/ { in_ports=0 }
' docker-compose.cloud.yml)
echo "✓ Prod/cloud port isolation verified."

echo "=== Checking non-root USER directives in custom Dockerfiles ==="
for df in docker/compactor/Dockerfile docker/minio-init/Dockerfile docker/backup/Dockerfile; do
    if ! grep -qE '^USER[[:space:]]+([^[:space:]]+)' "${df}"; then
        err "Missing USER directive in ${df}"
    elif grep -qE '^USER[[:space:]]+(root|0)([[:space:]]|$)' "${df}"; then
        err "Root USER directive found in ${df}"
    fi
done
echo "✓ All custom Dockerfiles specify non-root USER."

echo "=== Checking exact version pinning in docker/compactor/requirements.txt ==="
if [ ! -f docker/compactor/requirements.txt ]; then
    err "Missing docker/compactor/requirements.txt"
else
    while IFS= read -r req; do
        req="${req%%#*}"
        req="$(echo "${req}" | xargs)"
        [ -n "${req}" ] || continue
        if [[ "${req}" != *"=="* ]]; then
            err "Unpinned Python requirement: ${req}"
        fi
    done < docker/compactor/requirements.txt
    echo "✓ All Python dependencies pinned with '=='."
fi

if [ "${FAIL}" -ne 0 ]; then
    echo "Security invariant checks FAILED." >&2
    exit 1
fi
echo "✓ All static security invariants PASSED."
