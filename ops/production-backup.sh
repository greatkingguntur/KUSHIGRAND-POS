#!/usr/bin/env bash
# Create an encrypted logical backup before any production database change.
set -euo pipefail
: "${SUPABASE_PROJECT_REF:?Missing SUPABASE_PROJECT_REF}"
: "${SUPABASE_DB_PASSWORD:?Missing SUPABASE_DB_PASSWORD}"
: "${PRODUCTION_BACKUP_AGE_RECIPIENT:?Set the production age public recipient as an environment variable}"

if [[ ! "$PRODUCTION_BACKUP_AGE_RECIPIENT" =~ ^age1[0-9a-z]+$ ]]; then
  echo "PRODUCTION_BACKUP_AGE_RECIPIENT is not a valid age recipient." >&2
  exit 1
fi
if [[ -z "${POOLER_HOST:-}" ]]; then
  echo "SUPABASE_POOLER_HOST is required for production backups. Configure the Supabase Session Pooler host in the production GitHub environment." >&2
  exit 1
fi
if [[ ! "$POOLER_HOST" =~ ^aws-[0-9]+-[a-z0-9-]+\.pooler\.supabase\.com$ ]]; then
  echo "SUPABASE_POOLER_HOST must be the Supabase Session Pooler hostname." >&2
  exit 1
fi

mkdir -p "${BACKUP_DIR:-artifacts}"
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
export PGPASSWORD="$SUPABASE_DB_PASSWORD"
dump="$workdir/production.dump"
archive="${BACKUP_DIR:-artifacts}/production-db-backup.age"
pg_host="$POOLER_HOST"
pg_user="postgres.$SUPABASE_PROJECT_REF"

# Use a bounded connection timeout and report connectivity separately from dump failures.
echo "Checking PostgreSQL Session Pooler connectivity (hostname only; credentials are never logged)."
docker run --rm --network host \
  -e PGHOST="$pg_host" -e PGPORT=5432 -e PGUSER="$pg_user" \
  -e PGPASSWORD -e PGDATABASE=postgres -e PGSSLMODE=require \
  -e PGCONNECT_TIMEOUT=15 postgres:18-alpine \
  pg_isready --timeout=15
echo "Session Pooler is accepting connections. Starting custom-format logical dump."

# Write the archive into a bind-mounted directory instead of piping binary
# data through docker stdout, which previously left the host-side dump empty.
set +e
timeout --signal=TERM --kill-after=30s 20m docker run --rm --network host \
  --user "$(id -u):$(id -g)" \
  --mount "type=bind,source=$workdir,target=/backup" \
  -e PGHOST="$pg_host" -e PGPORT=5432 -e PGUSER="$pg_user" \
  -e PGPASSWORD -e PGDATABASE=postgres -e PGSSLMODE=require \
  -e PGCONNECT_TIMEOUT=30 postgres:18-alpine \
  pg_dump --verbose --no-owner --no-acl --format=custom --compress=6 --file=/backup/production.dump
status=$?
set -e
if [[ "$status" -ne 0 ]]; then
  echo "PostgreSQL logical dump failed (exit $status). Check the preceding pg_dump diagnostic; no deployment will proceed." >&2
  exit "$status"
fi

if [[ ! -s "$dump" ]]; then
  echo "PostgreSQL dump completed without producing data; refusing to continue." >&2
  exit 1
fi
echo "Validating PostgreSQL dump archive."
docker run --rm --mount "type=bind,source=$workdir,target=/backup,readonly" postgres:18-alpine pg_restore --list /backup/production.dump > "$workdir/archive-list.txt"
if ! grep -q "Dumped from database version" "$workdir/archive-list.txt"; then
  echo "PostgreSQL dump archive validation failed; refusing to encrypt or deploy." >&2
  exit 1
fi

echo "Encrypting validated database dump."
age -r "$PRODUCTION_BACKUP_AGE_RECIPIENT" --output "$archive" "$dump"
if [[ ! -s "$archive" ]]; then
  echo "Encrypted backup is empty; refusing to continue." >&2
  exit 1
fi
sha256sum "$archive" > "$archive.sha256"
sha256sum --check "$archive.sha256"
echo "Encrypted production backup created and checksum-verified."
echo "Encrypted size: $(du -h "$archive" | cut -f1)"
echo "SHA-256: $(cut -d' ' -f1 "$archive.sha256")"
