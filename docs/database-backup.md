## Database backup and recovery

`DatabaseBackupService` creates consistent SQLite snapshots with SQLite
`VACUUM INTO`, rather than copying a live database file (which could miss
committed WAL data). Each backup is checked with `PRAGMA integrity_check`
and its schema version must match the app before it is accepted.

After a new backup passes validation, automatic local retention keeps the
10 most recent managed backups by default. The service supports an explicit
retention count from 1 to 100 for controlled use and never prunes older
backups until the newly created snapshot has passed validation. The newest
backup from the current operation is always retained.

The service requires an app-private backup directory. Backup files contain
restaurant, staff, customer, order and payment data: do not put them in public
shared storage or upload them unencrypted. The owner-facing restore workflow validates the selected snapshot before
asking for confirmation. It warns that local data created after the snapshot,
including queued synchronization events, will be replaced. During restore the
app pauses foreground terminal sync, cancels scheduled background sync, and
stops the master listener before replacing the database. The service takes a
rollback snapshot and validates the restored database; if replacement fails,
it reopens the previous database. Connected terminals must be synchronized
before restoring, because restoring one device does not change other devices.

Restore takes a rollback snapshot, replaces the database, validates the
result, and reopens the prior database if replacement validation fails.
