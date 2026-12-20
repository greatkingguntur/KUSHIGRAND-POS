#!/usr/bin/env bash
# Disposable local CI stack only. Verify a backup can actually be read back.
set -euo pipefail
db=supabase_db_funtastik-pos
docker exec -i "$db" psql -X -U postgres -d postgres < ops/health.sql
docker exec -i "$db" bash -se <<'EOF'
set -euo pipefail
psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA recovery_probe;
CREATE TABLE recovery_probe.events(id bigint primary key, total bigint not null);
INSERT INTO recovery_probe.events VALUES (1,135), (2,240);
SQL
createdb -U postgres recovery_test
pg_dump -U postgres -Fc -n recovery_probe postgres | pg_restore -U postgres --exit-on-error -d recovery_test
test "$(psql -X -U postgres -d recovery_test -Atc 'select count(*),sum(total) from recovery_probe.events')" = '2|375'
EOF
