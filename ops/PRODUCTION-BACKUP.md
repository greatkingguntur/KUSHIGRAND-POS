# Production database backups on the Supabase Free plan

The production release workflow creates a full PostgreSQL custom-format dump before any production migration or function deployment. It encrypts the dump with [age](https://age-encryption.org/) and uploads only the encrypted archive and its SHA-256 checksum as a private GitHub Actions artifact with a seven-day retention period.

## One-time repository environment configuration

In GitHub, open **Settings → Environments → production → Environment variables** and add:

- `PRODUCTION_BACKUP_AGE_RECIPIENT`: the public age recipient (starts with `age1`).
- `SUPABASE_POOLER_HOST`: the **Session Pooler** hostname from Supabase Dashboard → Project Settings → Database → Connection string → Session pooler. It should look like `aws-0-<region>.pooler.supabase.com`. Do not use the direct database hostname or the transaction pooler.

Generate a key pair on a trusted machine with the age CLI:

```sh
age-keygen -o production-backup-identity.txt
```

Keep `production-backup-identity.txt` offline in a secure location and never commit or upload it. The command prints the matching public recipient; add only that public recipient to the GitHub environment variable above. Losing the private identity means the encrypted backup cannot be decrypted.

## Backup verification and retention

For production `release` and `rollback` operations, the workflow:

1. Dumps the complete PostgreSQL database using a PostgreSQL 18 client.
2. Checks that PostgreSQL can read the dump archive.
3. Encrypts it for the configured age recipient.
4. Calculates a SHA-256 checksum of the encrypted archive.
5. Uploads the encrypted archive and checksum as a GitHub Actions artifact (7-day retention).
6. Verifies the checksum before allowing the release script to continue.

The workflow fails closed if the recipient is missing, the dump is empty or unreadable, encryption fails, or the checksum does not match. Monitoring does not require a backup and does not modify the database. Production monitoring and backups use the Session Pooler on port 5432 because GitHub-hosted runners may not have IPv6 connectivity to the direct database endpoint. The workflow fails early when `SUPABASE_POOLER_HOST` is missing or malformed.

## Recovery

Download the `production-db-backup-<run id>` artifact from the successful or failed deployment run while it is retained. Verify its checksum, then decrypt it on the trusted machine that holds the private identity:

```sh
sha256sum -c production-db-backup.age.sha256
age --decrypt --identity production-backup-identity.txt --output production.dump production-db-backup.age
pg_restore --list production.dump
```

Restore only into a separately prepared recovery project after reviewing Supabase-managed schemas, extensions, roles, and project-specific configuration. Do not restore over the live production project as an unreviewed action.

The GitHub artifact is encrypted, but repository access still controls who can download it. The private age identity must remain outside GitHub.
