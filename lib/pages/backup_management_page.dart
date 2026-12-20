import 'dart:io';

// Flutter 3.50 deprecates the umbrella import; keep it until the Material UI migration is complete.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../services/database_backup_service.dart';
import '../services/database_maintenance_lock.dart';
import '../services/master_sync_runtime.dart';
import '../services/terminal_background_sync.dart';
import '../services/terminal_sync_runtime.dart';

class BackupManagementPage extends StatefulWidget {
  const BackupManagementPage({super.key, required this.actor});

  final AuthSession actor;

  @override
  State<BackupManagementPage> createState() => _BackupManagementPageState();
}

class _BackupManagementPageState extends State<BackupManagementPage> {
  List<File> backups = [];
  bool loading = true;
  bool creating = false;
  bool restoring = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _loadBackups();
  }

  Future<void> _loadBackups() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final databaseDirectory = await getDatabasesPath();
      final directory = Directory(p.join(databaseDirectory, AppDatabase.instance.backupFolder));
      await directory.create(recursive: true);
      final files = await directory
          .list(followLinks: false)
          .where((entity) => entity is File &&
              p.basename(entity.path).startsWith('kushigrand-') &&
              p.extension(entity.path) == '.db')
          .cast<File>()
          .toList();
      files.sort((a, b) => b.path.compareTo(a.path));
      if (!mounted) return;
      setState(() {
        backups = files;
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = e.toString();
        loading = false;
      });
    }
  }

  Future<void> _createBackup() async {
    if (creating) return;
    setState(() {
      creating = true;
      error = null;
    });
    try {
      final databaseDirectory = await getDatabasesPath();
      final directory = Directory(p.join(databaseDirectory, AppDatabase.instance.backupFolder));
      final service = DatabaseBackupService(
        appDatabase: AppDatabase.instance,
        backupDirectory: directory,
      );
      await service.createBackup();
      await _loadBackups();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Backup created and verified. Keeping the latest '
            '${DatabaseBackupService.defaultBackupRetentionCount} backups.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        await _loadBackups();
        if (mounted) setState(() => error = 'Backup/retention operation failed: $e');
      }
    } finally {
      if (mounted) setState(() => creating = false);
    }
  }

  Future<void> _validateBackup(File file) async {
    try {
      final databaseDirectory = await getDatabasesPath();
      final service = DatabaseBackupService(
        appDatabase: AppDatabase.instance,
        backupDirectory: Directory(p.join(databaseDirectory, AppDatabase.instance.backupFolder)),
      );
      final result = await service.validateBackup(file);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(result.isValid ? 'Backup is valid' : 'Backup validation failed'),
          content: Text(result.isValid
              ? 'SQLite integrity check passed. Schema version: ${result.schemaVersion}.'
              : result.error ?? 'The backup could not be validated.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not validate backup: $e')),
      );
    }
  }

  Future<void> _restoreBackup(File file) async {
    if (restoring || creating) return;
    final databaseDirectory = await getDatabasesPath();
    final service = DatabaseBackupService(
      appDatabase: AppDatabase.instance,
      backupDirectory: Directory(p.join(databaseDirectory, AppDatabase.instance.backupFolder)),
    );

    final validation = await service.validateBackup(file);
    if (!mounted) return;
    if (!validation.isValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'This backup cannot be restored: '
            '${validation.error ?? 'validation failed.'}',
          ),
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Replace this device’s POS database?'),
        content: Text(
          'Restore ${p.basename(file.path)}? This replaces all local data '
          'with the selected snapshot, including orders, payments, inventory, '
          'staff changes and queued sync events created after the backup. '
          'Changes on other devices are not changed. Make sure all terminals '
          'have synchronized before continuing.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Restore database'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      restoring = true;
      error = null;
    });
    final master = MasterSyncRuntime.instance;
    final wasMasterRunning = master.isRunning;
    final masterPort = master.port ?? 8765;
    try {
      // Stop all app-owned database activity before replacing the live file.
      await master.stop();
      await TerminalSyncRuntime.instance.stopAndWait();
      await TerminalBackgroundSyncScheduler.instance.cancel();
      final maintenanceLock =
          await DatabaseMaintenanceLock.forApplicationDatabase();
      await maintenanceLock.synchronized(() => service.restoreBackup(file));

      if (!mounted) return;
      await _loadBackups();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Database restored and integrity-checked successfully.'),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => error = 'Database restore failed: $e');
      }
    } finally {
      // Restore the synchronization state that was active before the operation.
      try {
        TerminalSyncRuntime.instance.start();
        await TerminalBackgroundSyncScheduler.instance.ensureScheduledIfPaired();
        if (wasMasterRunning) await master.start(port: masterPort);
      } catch (restartError) {
        if (mounted) {
          setState(() {
            error = '${error == null ? '' : '$error\n'}'
                'Database was restored, but synchronization could not restart: '
                '$restartError';
          });
        }
      }
      if (mounted) setState(() => restoring = false);
    }
  }

  Future<void> _deleteBackup(File file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this backup?'),
        content: Text(
          'This permanently deletes ${p.basename(file.path)} from this device. '
          'It does not delete the live POS database.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete backup'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final databaseDirectory = await getDatabasesPath();
      final service = DatabaseBackupService(
        appDatabase: AppDatabase.instance,
        backupDirectory: Directory(p.join(databaseDirectory, AppDatabase.instance.backupFolder)),
      );
      await service.deleteBackup(file);
      await _loadBackups();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Backup deleted.')),
      );
    } catch (e) {
      if (mounted) setState(() => error = 'Could not delete backup: $e');
    }
  }

  String _fileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.isOwner) {
      return const Center(
        child: Text('Database backups are restricted to the restaurant owner.'),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadBackups,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Text('Database backups',
              style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          const Text(
            'Create a verified snapshot of this device’s local POS database. '
            'Backups are stored in this app’s private storage and are not '
            'automatically copied to another device.',
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.shield_outlined),
                      SizedBox(width: 8),
                      Expanded(child: Text('Local backup protection')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Each backup is checked for SQLite integrity and the '
                    'current schema version before it is retained. The app '
                    'automatically keeps the 10 most recent verified backups. '
                    'Backup files contain sensitive restaurant, staff, '
                    'customer, order and payment data. Do not share them '
                    'through public storage or unencrypted channels.',
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: creating || restoring ? null : _createBackup,
                      icon: creating
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.backup_outlined),
                      label: Text(restoring ? 'Restoring…' : creating ? 'Creating backup…' : 'Create backup now'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text('Saved backups',
                    style: Theme.of(context).textTheme.titleLarge),
              ),
              IconButton(
                tooltip: 'Refresh backups',
                onPressed: loading ? null : _loadBackups,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (error != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            ),
          if (loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (backups.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text('No local backups found on this device.'),
              ),
            )
          else
            ...backups.map((file) => FutureBuilder<int>(
                  future: file.length(),
                  builder: (context, snapshot) => Card(
                    child: ListTile(
                      leading: const Icon(Icons.insert_drive_file_outlined),
                      title: Text(p.basename(file.path)),
                      subtitle: Text(snapshot.hasData
                          ? _fileSize(snapshot.data!)
                          : 'Reading file size…'),
                      trailing: PopupMenuButton<String>(
                        enabled: !restoring && !creating,
                        onSelected: (action) {
                          switch (action) {
                            case 'validate':
                              _validateBackup(file);
                              break;
                            case 'restore':
                              _restoreBackup(file);
                              break;
                            case 'delete':
                              _deleteBackup(file);
                              break;
                          }
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(
                            value: 'validate',
                            child: ListTile(
                              leading: Icon(Icons.verified_outlined),
                              title: Text('Validate'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'restore',
                            child: ListTile(
                              leading: Icon(Icons.settings_backup_restore),
                              title: Text('Restore'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: ListTile(
                              leading: Icon(Icons.delete_outline),
                              title: Text('Delete'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )),
          const SizedBox(height: 12),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Restore replaces this device’s entire local database. '
                'The app pauses master and terminal synchronization while '
                'restoring. Always synchronize connected terminals first; '
                'unsynchronized events created after the selected backup '
                'will not be present in the restored database.',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
