#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"
ENV_FILE="${SCRIPT_DIR}/.env"
BACKUP_DIR="${BACKUP_DIR:-${SCRIPT_DIR}/backups}"
RETENTION_DAYS=14

if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

PG_USER="${POSTGRES_USER:-contabilidad}"
PG_DB="${POSTGRES_DB:-contabilidad}"

mkdir -p "${BACKUP_DIR}"

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_FILE="${BACKUP_DIR}/contabilidad-${TIMESTAMP}.sql.gz"
TMP_FILE="${BACKUP_FILE}.tmp"

cleanup() {
  rm -f "${TMP_FILE}"
}
trap cleanup ERR EXIT

docker compose -f "${COMPOSE_FILE}" exec -T postgres \
  pg_dump -U "${PG_USER}" -d "${PG_DB}" --no-owner --no-acl \
  | gzip -9 > "${TMP_FILE}"

if [[ ! -s "${TMP_FILE}" ]]; then
  echo "Error: generated backup file is empty." >&2
  exit 1
fi

mv "${TMP_FILE}" "${BACKUP_FILE}"
trap - ERR EXIT

find "${BACKUP_DIR}" -maxdepth 1 -type f -name 'contabilidad-*.sql.gz' -mtime "+${RETENTION_DAYS}" -delete

echo "Backup created: ${BACKUP_FILE} ($(du -h "${BACKUP_FILE}" | cut -f1))"
