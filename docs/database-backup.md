## Database backup and recovery

`DatabaseBackupService` creates consistent SQLite snapshots with SQLite
`VACUUM INTO`, rather than copying a live database file (which could miss
committed WAL data). Each backup is checked with `PRAGMA integrity_check`
and its schema version must match the app before restore is allowed.

The service requires an app-private backup directory. Backup files contain
restaurant, staff, customer, order and payment data: do not put them in public
shared storage or upload them unencrypted. This is a local backup/restore
foundation; scheduled retention, encrypted off-device export, cloud backup,
and a user-facing restore workflow are not yet included. Keep a separate
protected copy before relying on device replacement or disaster recovery.
Restore takes a rollback snapshot, replaces the database, validates the
result, and reopens the prior database if replacement validation fails.
