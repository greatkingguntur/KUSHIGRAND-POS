// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/sync_recovery_repository.dart';
import '../services/cloud_sync_runtime.dart';
import '../services/terminal_sync_runtime.dart';

/// Owner/manager diagnostics and explicit recovery for durable local outbox
/// dead letters. Business payloads and idempotency keys are never edited.
class SyncHealthPage extends StatefulWidget {
  const SyncHealthPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<SyncHealthPage> createState() => _SyncHealthPageState();
}

class _SyncHealthPageState extends State<SyncHealthPage> {
  late final SyncRecoveryRepository _recovery =
      SyncRecoveryRepository(AppDatabase.instance);
  Map<String, Object?>? _diagnostics;
  bool _loading = true;
  String? _error;
  bool _syncing = false;

  bool get _canManage =>
      const ['owner', 'manager'].contains(widget.actor.user.role);

  @override
  void initState() {
    super.initState();
    TerminalSyncRuntime.instance.addListener(_runtimeChanged);
    _load();
  }

  @override
  void dispose() {
    TerminalSyncRuntime.instance.removeListener(_runtimeChanged);
    super.dispose();
  }

  void _runtimeChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    if (!_canManage) return;
    setState(() { _loading = true; _error = null; });
    try {
      final value = await _recovery.getDiagnostics(recentFailureLimit: 50);
      if (!mounted) {
        return;
      }
      setState(() { _diagnostics = value; _loading = false; });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() { _error = error.toString(); _loading = false; });
    }
  }

  Future<void> _syncNow() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final lan = TerminalSyncRuntime.instance;
      await lan.syncNow();
      final cloud = CloudSyncRuntime.instance;
      if (!cloud.isRunning) cloud.start();
      await cloud.syncNow();
      await _load();
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _retry(Map<String, Object?> event) async {
    final id = event['id']?.toString() ?? '';
    final type = event['entity_type']?.toString() ?? 'event';
    final entity = event['entity_id']?.toString() ?? '';
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Retry failed sync event?'),
        content: Text(
          'Retry $type $entity using its original payload and idempotency identity. '
          'The receiver will deduplicate an event that was already committed.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true),
            child: const Text('Retry event')),
        ],
      ),
    );
    if (approved != true) {
      return;
    }
    try {
      final changed = await _recovery.retryDeadLetterById(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(changed ? 'Event queued for safe retry.' :
          'Event is no longer failed or was already changed.'),
      ));
      if (changed) {
        await _syncNow();
      } else {
        await _load();
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Retry failed: $error')));
    }
  }

  String _time(Object? value) {
    if (value is! num) return 'Not recorded';
    return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true)
        .toLocal().toString();
  }

  @override
  Widget build(BuildContext context) {
    if (!_canManage) {
      return Scaffold(appBar: AppBar(title: const Text('Sync Health')),
        body: const Center(child: Text('Owner or manager access required.')));
    }
    final outbox = (_diagnostics?['outbox'] as Map?) ?? const {};
    final inbox = (_diagnostics?['inbox'] as Map?) ?? const {};
    final status = (_diagnostics?['sync_status'] as Map?) ?? const {};
    final deadLetters = (_diagnostics?['dead_letters'] as List?) ?? const [];
    final cloud = CloudSyncRuntime.instance;
    final lan = TerminalSyncRuntime.instance;

    return Scaffold(
      appBar: AppBar(title: const Text('Sync Health & Recovery'),
        actions: [IconButton(onPressed: _load,
          tooltip: 'Refresh diagnostics', icon: const Icon(Icons.refresh))]),
      body: _loading && _diagnostics == null
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_error != null) _notice(_error!, isError: true),
              Wrap(spacing: 10, runSpacing: 10, children: [
                _metric('Pending', outbox['pending'] ?? 0, Icons.schedule),
                _metric('In progress', outbox['in_progress'] ?? 0, Icons.sync),
                _metric('Failed', outbox['failed'] ?? 0, Icons.error_outline),
                _metric('Rejected inbox', inbox['rejected'] ?? 0, Icons.warning_amber),
              ]),
              const SizedBox(height: 12),
              Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Connectivity & retry status',
                    style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 10),
                  _line('LAN paired', lan.isPaired ? 'Yes' : 'No'),
                  _line('Master connectivity', lan.isPaired
                    ? (lan.masterReachable ? 'Reachable' : 'Unavailable') : 'Not paired'),
                  _line('Cloud sync', cloud.isBusy ? 'Syncing' :
                    cloud.isRunning ? 'Running' : 'Not started'),
                  _line('Retry due', status['retry_due'] ?? 0),
                  _line('Retry scheduled', status['retry_scheduled'] ?? 0),
                  _line('Last successful delivery', _time(status['last_successful_sync_utc_ms'])),
                  if (lan.lastError != null) _notice('LAN: ${lan.lastError}', isError: true),
                  if (cloud.lastError != null) _notice('Cloud: ${cloud.lastError}', isError: true),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _syncing ? null : _syncNow,
                    icon: _syncing ? const SizedBox(width:16,height:16,
                      child:CircularProgressIndicator(strokeWidth:2)) :
                      const Icon(Icons.sync),
                    label: Text(_syncing ? 'Synchronizing…' : 'Sync now'),
                  ),
                ],
              ))),
              const SizedBox(height: 12),
              Text('Failed events', style: Theme.of(context).textTheme.titleLarge),
              const Text('Inspect the reason before retrying. Retry preserves the original payload and idempotency key.'),
              const SizedBox(height: 8),
              if (deadLetters.isEmpty)
                const Card(child: ListTile(
                  leading: Icon(Icons.check_circle_outline),
                  title: Text('No failed outbound events'),
                ))
              else
                ...deadLetters.map((raw) {
                  final event = Map<String, Object?>.from(raw as Map);
                  return Card(child: ListTile(
                    title: Text('${event['entity_type']} · ${event['entity_id']}'),
                    subtitle: Text('${event['operation']} · attempts ${event['attempt_count']}\n${event['last_error'] ?? 'No error detail'}'),
                    isThreeLine: true,
                    trailing: IconButton(
                      tooltip: 'Retry failed event',
                      icon: const Icon(Icons.replay),
                      onPressed: () => _retry(event),
                    ),
                  ));
                }),
              const SizedBox(height: 12),
              Text('Inbound rejected events',
                style: Theme.of(context).textTheme.titleLarge),
              ...(((_diagnostics?['rejected_inbox_events'] as List?) ?? const [])
                .map((raw) {
                  final event = Map<String, Object?>.from(raw as Map);
                  return Card(child: ListTile(
                    title: Text('${event['entity_type']} · ${event['entity_id']}'),
                    subtitle: Text('${event['source_kind']} · ${event['last_error'] ?? 'Rejected'}'),
                  ));
                })),
            ],
          ),
        ),
    );
  }

  Widget _metric(String title, Object value, IconData icon) => SizedBox(
    width: 155, child: Card(child: Padding(padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon), const SizedBox(height: 8),
        Text('$value', style: Theme.of(context).textTheme.headlineMedium),
        Text(title),
      ]))),
  );

  Widget _line(String label, Object? value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [Expanded(child: Text(label)),
      Flexible(child: Text('$value', textAlign: TextAlign.end,
        style: const TextStyle(fontWeight: FontWeight.w700)))]),
  );

  Widget _notice(String message, {bool isError = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Text(message, style: TextStyle(
      color: isError ? Theme.of(context).colorScheme.error : null)),
  );
}
