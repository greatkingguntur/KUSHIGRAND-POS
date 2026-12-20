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

mkdir -p "${BACKUP_DIR:-artifacts}"
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
export PGPASSWORD="$SUPABASE_DB_PASSWORD"
dump="$workdir/production.dump"
archive="${BACKUP_DIR:-artifacts}/production-db-backup.age"

if [[ -n "${POOLER_HOST:-}" ]]; then
  pg_host="$POOLER_HOST"
  pg_user="postgres.$SUPABASE_PROJECT_REF"
else
  pg_host="db.$SUPABASE_PROJECT_REF.supabase.co"
  pg_user="postgres"
fi

# PostgreSQL 18 client can dump supported older PostgreSQL servers as well.
docker run --rm --network host \
  -e PGHOST="$pg_host" -e PGPORT=5432 -e PGUSER="$pg_user" \
  -e PGPASSWORD -e PGDATABASE=postgres \
  -e PGSSLMODE=require postgres:18-alpine \
  pg_dump --no-owner --no-acl --format=custom --compress=6 --file=- > "$dump"

test -s "$dump"
docker run --rm -i postgres:18-alpine pg_restore --list - < "$dump" > "$workdir/archive-list.txt"
grep -q "Dumped from database version" "$workdir/archive-list.txt"

age -r "$PRODUCTION_BACKUP_AGE_RECIPIENT" --output "$archive" "$dump"
test -s "$archive"
sha256sum "$archive" > "$archive.sha256"
echo "Encrypted production backup created and archive-verified."
echo "Encrypted size: $(du -h "$archive" | cut -f1)"
echo "SHA-256: $(cut -d' ' -f1 "$archive.sha256")"
