import 'dart:io';

// Flutter 3.50 deprecates the umbrella import; keep it until the Material UI migration is complete.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../services/database_backup_service.dart';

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
      final directory = Directory(p.join(databaseDirectory, 'backups'));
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
      final directory = Directory(p.join(databaseDirectory, 'backups'));
      final service = DatabaseBackupService(
        appDatabase: AppDatabase.instance,
        backupDirectory: directory,
      );
      final file = await service.createBackup();
      await _loadBackups();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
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
        backupDirectory: Directory(p.join(databaseDirectory, 'backups')),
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
        backupDirectory: Directory(p.join(databaseDirectory, 'backups')),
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
                      onPressed: creating ? null : _createBackup,
                      icon: creating
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.backup_outlined),
                      label: Text(creating ? 'Creating backup…' : 'Create backup now'),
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
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: () => _validateBackup(file),
                            child: const Text('Validate'),
                          ),
                          IconButton(
                            tooltip: 'Delete backup',
                            onPressed: () => _deleteBackup(file),
                            icon: const Icon(Icons.delete_outline),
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
                'Restore is not exposed in this screen yet. It will be enabled '
                'only after the app can safely stop active billing, master '
                'LAN sync and background database work before replacing the '
                'live database.',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
