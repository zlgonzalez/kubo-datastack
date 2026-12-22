#!/usr/bin/env bash
# ==============================================================================
# scripts/backup_postgres.sh: Automated Encrypted Nightly PostgreSQL -> R2 Backup
# ==============================================================================
# Streams `pg_dump --format=custom --compress=6` directly into `age` (default,
# asymmetric public key) or `gpg`, writes only ciphertext to a 0700 temp dir,
# uploads to Cloudflare R2 (`kubo-backups`) with a .sha256 sidecar, prunes
# remote backups older than BACKUP_RETENTION_DAYS (default 14) ONLY after
# successful upload, and unconditionally cleans up temp files via `trap`.
#
# Exit codes: 0 = success, 2 = invalid/missing config, 1 = runtime failure
# ==============================================================================
set -euo pipefail

fail_config() {
    echo "CONFIG ERROR: $1" >&2
    exit 2
}

for req_var in POSTGRES_USER POSTGRES_PASSWORD BACKUP_R2_ENDPOINT BACKUP_R2_ACCESS_KEY_ID BACKUP_R2_SECRET_ACCESS_KEY; do
    [ -n "${!req_var:-}" ] || fail_config "${req_var} is required"
done

POSTGRES_HOST="${POSTGRES_HOST:-postgres}"
POSTGRES_PORT="${POSTGRES_PORT:-5432}"
BACKUP_DATABASES="${BACKUP_DATABASES:-oltp,context_engine}"
BACKUP_R2_BUCKET="${BACKUP_R2_BUCKET:-kubo-backups}"
BACKUP_ENCRYPTION_METHOD="${BACKUP_ENCRYPTION_METHOD:-age}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
LANCEDB_BUCKET="${LANCEDB_BUCKET:-kubo-lancedb}"
S3_BUCKET="${S3_BUCKET:-}"

# Validate HTTPS endpoint, bucket isolation, and positive integer retention
case "${BACKUP_R2_ENDPOINT}" in
    https://*) ;;
    *) fail_config "BACKUP_R2_ENDPOINT must use https:// (got '${BACKUP_R2_ENDPOINT}')" ;;
esac

if [ "${BACKUP_R2_BUCKET}" = "${LANCEDB_BUCKET}" ] || { [ -n "${S3_BUCKET}" ] && [ "${BACKUP_R2_BUCKET}" = "${S3_BUCKET}" ]; }; then
    fail_config "BACKUP_R2_BUCKET ('${BACKUP_R2_BUCKET}') must be isolated from LANCEDB_BUCKET and S3_BUCKET"
fi

if ! [[ "${BACKUP_RETENTION_DAYS}" =~ ^[1-9][0-9]*$ ]]; then
    fail_config "BACKUP_RETENTION_DAYS must be a positive integer (got '${BACKUP_RETENTION_DAYS}')"
fi

case "${BACKUP_ENCRYPTION_METHOD}" in
    age)
        [ -n "${BACKUP_AGE_RECIPIENT:-}" ] || fail_config "BACKUP_AGE_RECIPIENT is required when BACKUP_ENCRYPTION_METHOD=age"
        case "${BACKUP_AGE_RECIPIENT}" in
            age1*) ;;
            *) fail_config "BACKUP_AGE_RECIPIENT must be a valid age public key starting with 'age1'" ;;
        esac
        EXT="age"
        ;;
    gpg)
        [ -n "${BACKUP_GPG_RECIPIENT:-}" ] || fail_config "BACKUP_GPG_RECIPIENT is required when BACKUP_ENCRYPTION_METHOD=gpg"
        EXT="gpg"
        ;;
    *)
        fail_config "Unsupported BACKUP_ENCRYPTION_METHOD '${BACKUP_ENCRYPTION_METHOD}' (expected 'age' or 'gpg')"
        ;;
esac

umask 077
TMP_DIR="$(mktemp -d)"
chmod 0700 "${TMP_DIR}"
trap 'rm -rf "${TMP_DIR}"' EXIT INT TERM

if [ "${BACKUP_ENCRYPTION_METHOD}" = "gpg" ]; then
    export GNUPGHOME="${TMP_DIR}/gnupg"
    mkdir -p "${GNUPGHOME}"
    chmod 0700 "${GNUPGHOME}"
    if [ -n "${BACKUP_GPG_PUBLIC_KEY_FILE:-}" ] && [ -f "${BACKUP_GPG_PUBLIC_KEY_FILE}" ]; then
        gpg --batch --import "${BACKUP_GPG_PUBLIC_KEY_FILE}" >/dev/null 2>&1
    elif [ -n "${BACKUP_GPG_PUBLIC_KEY:-}" ]; then
        printf '%s\n' "${BACKUP_GPG_PUBLIC_KEY}" | gpg --batch --import >/dev/null 2>&1
    else
        fail_config "BACKUP_GPG_PUBLIC_KEY or BACKUP_GPG_PUBLIC_KEY_FILE is required when BACKUP_ENCRYPTION_METHOD=gpg"
    fi
fi

export PGPASSWORD="${POSTGRES_PASSWORD}"
export PGSSLMODE="${PGSSLMODE:-require}"
export AWS_ACCESS_KEY_ID="${BACKUP_R2_ACCESS_KEY_ID}"
export AWS_SECRET_ACCESS_KEY="${BACKUP_R2_SECRET_ACCESS_KEY}"
export AWS_DEFAULT_REGION="auto"
export AWS_EC2_METADATA_DISABLED="true"

DATE_PREFIX="$(date -u +%Y-%m-%d)"
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"

encrypt_stream() {
    local output_file="$1"
    if [ "${BACKUP_ENCRYPTION_METHOD}" = "age" ]; then
        age -r "${BACKUP_AGE_RECIPIENT}" -o "${output_file}"
    else
        gpg --batch --yes --trust-model always --encrypt --recipient "${BACKUP_GPG_RECIPIENT}" -o "${output_file}"
    fi
}

upload_with_checksum() {
    local local_file="$1"
    local remote_key="$2"
    local sha_file="${local_file}.sha256"

    sha256sum "${local_file}" | awk '{print $1}' > "${sha_file}"
    aws s3 cp "${local_file}" "s3://${BACKUP_R2_BUCKET}/${remote_key}" \
        --endpoint-url "${BACKUP_R2_ENDPOINT}" --no-progress
    aws s3 cp "${sha_file}" "s3://${BACKUP_R2_BUCKET}/${remote_key}.sha256" \
        --endpoint-url "${BACKUP_R2_ENDPOINT}" --no-progress
}

echo "=== Starting encrypted PostgreSQL backup (${TIMESTAMP}, method=${BACKUP_ENCRYPTION_METHOD}) ==="

IFS=',' read -r -a DB_LIST <<< "${BACKUP_DATABASES}"
for raw_db in "${DB_LIST[@]}"; do
    db="${raw_db#"${raw_db%%[![:space:]]*}"}"
    db="${db%"${db##*[![:space:]]}"}"
    [ -n "${db}" ] || continue
    if ! [[ "${db}" =~ ^[a-zA-Z_][a-zA-Z0-9_]{0,62}$ ]]; then
        fail_config "Invalid database identifier in BACKUP_DATABASES: '${db}'"
    fi

    OUT_FILE="${TMP_DIR}/kubo-pg-${db}-${TIMESTAMP}.dump.${EXT}"
    REMOTE_KEY="postgres/${DATE_PREFIX}/kubo-pg-${db}-${TIMESTAMP}.dump.${EXT}"

    echo "[*] Dumping & encrypting database '${db}'..."
    pg_dump \
        --host="${POSTGRES_HOST}" \
        --port="${POSTGRES_PORT}" \
        --username="${POSTGRES_USER}" \
        --dbname="${db}" \
        --format=custom \
        --compress=6 \
        --no-owner \
        --no-privileges \
        | encrypt_stream "${OUT_FILE}"

    [ -s "${OUT_FILE}" ] || { echo "ERROR: Encrypted dump for '${db}' is empty" >&2; exit 1; }

    echo "[*] Uploading s3://${BACKUP_R2_BUCKET}/${REMOTE_KEY}..."
    upload_with_checksum "${OUT_FILE}" "${REMOTE_KEY}"
    rm -f "${OUT_FILE}" "${OUT_FILE}.sha256"
    echo "✓ Backed up '${db}'."
done

# Prune remote backups older than BACKUP_RETENTION_DAYS only after all uploads succeed
CUTOFF_DATE="$(date -u -d "${BACKUP_RETENTION_DAYS} days ago" +%Y-%m-%d 2>/dev/null || date -u -v-"${BACKUP_RETENTION_DAYS}"d +%Y-%m-%d)"
echo "[*] Pruning backups under s3://${BACKUP_R2_BUCKET}/postgres/ older than ${CUTOFF_DATE} (${BACKUP_RETENTION_DAYS} days)..."

aws s3api list-objects-v2 \
    --bucket "${BACKUP_R2_BUCKET}" \
    --prefix "postgres/" \
    --endpoint-url "${BACKUP_R2_ENDPOINT}" \
    --query 'Contents[].Key' \
    --output text | tr '\t' '\n' | while read -r key; do
        [ -n "${key}" ] && [ "${key}" != "None" ] || continue
        key_date="$(echo "${key}" | awk -F'/' '{print $2}')"
        if [[ "${key_date}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [[ "${key_date}" < "${CUTOFF_DATE}" ]]; then
            echo "    Removing expired object: ${key}"
            aws s3 rm "s3://${BACKUP_R2_BUCKET}/${key}" --endpoint-url "${BACKUP_R2_ENDPOINT}" >/dev/null
        fi
    done

echo "✓ Encrypted nightly PostgreSQL backup complete."
