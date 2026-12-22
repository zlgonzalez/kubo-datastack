#!/usr/bin/env bash
# ==============================================================================
# scripts/verify_restore.sh: Download, Decrypt, Restore & Verify R2 PG Backup
# ==============================================================================
# Usage:
#   ./scripts/verify_restore.sh [--backup-key <s3-key>] [--db <dbname>]
#
# Required env vars:
#   BACKUP_R2_ENDPOINT, BACKUP_R2_BUCKET (default: kubo-backups),
#   BACKUP_R2_ACCESS_KEY_ID, BACKUP_R2_SECRET_ACCESS_KEY,
#   BACKUP_AGE_IDENTITY_FILE (or BACKUP_AGE_IDENTITY) for .age archives
# ==============================================================================
set -euo pipefail

BACKUP_KEY=""
TARGET_DB="oltp"

while [ $# -gt 0 ]; do
    case "$1" in
        --backup-key)
            [ $# -ge 2 ] || { echo "ERROR: --backup-key requires a value" >&2; exit 2; }
            BACKUP_KEY="$2"
            shift 2
            ;;
        --db)
            [ $# -ge 2 ] || { echo "ERROR: --db requires a value" >&2; exit 2; }
            TARGET_DB="$2"
            shift 2
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if ! [[ "${TARGET_DB}" =~ ^[a-zA-Z_][a-zA-Z0-9_]{0,62}$ ]]; then
    echo "ERROR: Invalid --db identifier '${TARGET_DB}'" >&2
    exit 2
fi

for req_var in BACKUP_R2_ENDPOINT BACKUP_R2_ACCESS_KEY_ID BACKUP_R2_SECRET_ACCESS_KEY; do
    [ -n "${!req_var:-}" ] || { echo "ERROR: ${req_var} is required" >&2; exit 2; }
done
BACKUP_R2_BUCKET="${BACKUP_R2_BUCKET:-kubo-backups}"

case "${BACKUP_R2_ENDPOINT}" in
    https://*) ;;
    *) echo "ERROR: BACKUP_R2_ENDPOINT must use https://" >&2; exit 2 ;;
esac

export AWS_ACCESS_KEY_ID="${BACKUP_R2_ACCESS_KEY_ID}"
export AWS_SECRET_ACCESS_KEY="${BACKUP_R2_SECRET_ACCESS_KEY}"
export AWS_DEFAULT_REGION="auto"
export AWS_EC2_METADATA_DISABLED="true"

umask 077
TMP_DIR="$(mktemp -d)"
chmod 0700 "${TMP_DIR}"
VERIFY_CONTAINER="kubo-restore-verify-$$"

cleanup() {
    docker rm -f "${VERIFY_CONTAINER}" >/dev/null 2>&1 || true
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT INT TERM

if [ -z "${BACKUP_KEY}" ]; then
    echo "[*] Resolving latest backup for database '${TARGET_DB}' in s3://${BACKUP_R2_BUCKET}/postgres/..."
    LIST_JSON="${TMP_DIR}/objects.json"
    aws s3api list-objects-v2 \
        --bucket "${BACKUP_R2_BUCKET}" \
        --prefix "postgres/" \
        --endpoint-url "${BACKUP_R2_ENDPOINT}" \
        --output json > "${LIST_JSON}"

    BACKUP_KEY="$(python3 -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
needle = f"kubo-pg-{sys.argv[2]}-"
objs = [
    o for o in (data.get("Contents") or [])
    if needle in o.get("Key", "") and not o.get("Key", "").endswith(".sha256")
]
objs.sort(key=lambda o: o.get("LastModified", ""))
print(objs[-1]["Key"] if objs else "")
' "${LIST_JSON}" "${TARGET_DB}")"
fi

if [ -z "${BACKUP_KEY}" ]; then
    echo "ERROR: No backup artifact found for database '${TARGET_DB}' in s3://${BACKUP_R2_BUCKET}/postgres/" >&2
    exit 1
fi

ARCHIVE_FILE="${TMP_DIR}/backup.enc"
SHA_FILE="${TMP_DIR}/backup.enc.sha256"
DECRYPTED_DUMP="${TMP_DIR}/backup.dump"

echo "[*] Downloading s3://${BACKUP_R2_BUCKET}/${BACKUP_KEY}..."
aws s3 cp "s3://${BACKUP_R2_BUCKET}/${BACKUP_KEY}" "${ARCHIVE_FILE}" \
    --endpoint-url "${BACKUP_R2_ENDPOINT}" --no-progress
aws s3 cp "s3://${BACKUP_R2_BUCKET}/${BACKUP_KEY}.sha256" "${SHA_FILE}" \
    --endpoint-url "${BACKUP_R2_ENDPOINT}" --no-progress

echo "[*] Verifying SHA-256 checksum..."
EXPECTED_SHA="$(tr -d '[:space:]' < "${SHA_FILE}")"
ACTUAL_SHA="$(sha256sum "${ARCHIVE_FILE}" | awk '{print $1}')"
if [ "${EXPECTED_SHA}" != "${ACTUAL_SHA}" ]; then
    echo "ERROR: SHA-256 mismatch (expected=${EXPECTED_SHA}, actual=${ACTUAL_SHA})" >&2
    exit 1
fi
echo "✓ SHA-256 verified (${ACTUAL_SHA})."

echo "[*] Decrypting archive..."
case "${BACKUP_KEY}" in
    *.age)
        IDENTITY_FILE="${BACKUP_AGE_IDENTITY_FILE:-}"
        if [ -z "${IDENTITY_FILE}" ] && [ -n "${BACKUP_AGE_IDENTITY:-}" ]; then
            IDENTITY_FILE="${TMP_DIR}/age.key"
            printf '%s\n' "${BACKUP_AGE_IDENTITY}" > "${IDENTITY_FILE}"
            chmod 0600 "${IDENTITY_FILE}"
        fi
        [ -n "${IDENTITY_FILE}" ] || { echo "ERROR: BACKUP_AGE_IDENTITY_FILE or BACKUP_AGE_IDENTITY is required" >&2; exit 2; }
        age --decrypt -i "${IDENTITY_FILE}" -o "${DECRYPTED_DUMP}" "${ARCHIVE_FILE}"
        ;;
    *.gpg)
        gpg --batch --yes --decrypt -o "${DECRYPTED_DUMP}" "${ARCHIVE_FILE}"
        ;;
    *)
        echo "ERROR: Unsupported archive extension in '${BACKUP_KEY}'" >&2
        exit 2
        ;;
esac
[ -s "${DECRYPTED_DUMP}" ] || { echo "ERROR: Decrypted dump is empty" >&2; exit 1; }
echo "✓ Archive decrypted cleanly."

echo "[*] Starting isolated verification PostgreSQL 16 + Apache AGE container..."
docker run -d --name "${VERIFY_CONTAINER}" \
    -e POSTGRES_USER=postgres \
    -e POSTGRES_PASSWORD=verify_ephemeral_pw \
    -e POSTGRES_DB=restore_verify \
    apache/age:release_PG16_1.5.0 >/dev/null

READY=0
for _ in $(seq 1 30); do
    if docker exec "${VERIFY_CONTAINER}" pg_isready -h 127.0.0.1 -p 5432 -U postgres -d restore_verify >/dev/null 2>&1; then
        READY=1
        break
    fi
    sleep 1
done
if [ "${READY}" -ne 1 ]; then
    echo "ERROR: Verification PostgreSQL container did not become ready on TCP 127.0.0.1:5432 within 30s" >&2
    exit 1
fi

echo "[*] Restoring backup into isolated verification database..."
docker cp "${DECRYPTED_DUMP}" "${VERIFY_CONTAINER}:/tmp/backup.dump"
docker exec -e PGPASSWORD=verify_ephemeral_pw "${VERIFY_CONTAINER}" \
    pg_restore -U postgres -d restore_verify --no-owner --no-privileges --exit-on-error /tmp/backup.dump

echo "[*] Running post-restore schema & table integrity check..."
TABLE_SUMMARY="$(docker exec -e PGPASSWORD=verify_ephemeral_pw "${VERIFY_CONTAINER}" \
    psql -U postgres -d restore_verify -tA -c "
        SELECT schemaname || '.' || tablename || '=' || n_live_tup
        FROM pg_stat_user_tables
        ORDER BY schemaname, tablename;
    ")"

echo "Restored user tables:"
if [ -n "${TABLE_SUMMARY}" ]; then
    echo "${TABLE_SUMMARY}"
else
    echo "  (0 user tables — empty database restored cleanly)"
fi

echo "✓ Restore verification PASSED for ${BACKUP_KEY}."
