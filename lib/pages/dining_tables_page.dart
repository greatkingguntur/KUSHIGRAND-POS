// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/dining_table_repository.dart';

class DiningTablesPage extends StatefulWidget {
  const DiningTablesPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<DiningTablesPage> createState() => _DiningTablesPageState();
}

class _DiningTablesPageState extends State<DiningTablesPage> {
  final repository = DiningTableRepository(AppDatabase.instance);
  List<Map<String, Object?>> tables = [];
  bool loading = true;
  String? error;

  @override
  void initState() { super.initState(); refresh(); }

  Future<void> refresh() async {
    setState(() { loading = true; error = null; });
    try {
      final result = await repository.getTables();
      if (mounted) setState(() { tables = result; loading = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> editTable({Map<String, Object?>? table}) async {
    final result = await showDialog<(String, int)>(
      context: context,
      builder: (_) => _DiningTableEditorDialog(table: table),
    );
    if (!mounted || result == null) return;
    try {
      await repository.saveTable(
        actor: widget.actor,
        id: table?['id'] as String?,
        name: result.$1,
        capacity: result.$2,
      );
      await refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.viewTables)) {
      return const Center(child: Text('You do not have permission to view dining tables.'));
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: widget.actor.can(PosPermission.manageTables)
          ? FloatingActionButton.extended(
              onPressed: () => editTable(), icon: const Icon(Icons.add), label: const Text('Add table'))
          : null,
      body: loading ? const Center(child: CircularProgressIndicator())
        : error != null ? Center(child: Text(error!))
        : RefreshIndicator(
          onRefresh: refresh,
          child: tables.isEmpty
            ? ListView(children: const [SizedBox(height: 150), Icon(Icons.table_restaurant, size: 52),
                Center(child: Text('No tables configured. Add your first table.'))])
            : ListView.separated(
              padding: EdgeInsets.all(PosResponsive.pagePadding(context)), itemCount: tables.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final table = tables[index];
                final occupied = table['active_order_id'] != null;
                final active = table['is_active'] == 1;
                return Card(child: ListTile(
                  leading: CircleAvatar(child: Icon(occupied ? Icons.person : Icons.table_restaurant)),
                  title: Text(table['name'] as String),
                  subtitle: Text('${table['capacity']} seats • ${!active ? 'Inactive' : occupied ? 'Occupied • ${table['active_order_number']}' : 'Available'}'),
                  trailing: widget.actor.can(PosPermission.manageTables) ? PopupMenuButton<String>(
                    onSelected: (value) async {
                      if (value == 'edit') { await editTable(table: table); return; }
                      final messenger = ScaffoldMessenger.of(context);
                      try {
                        await repository.setTableActive(actor: widget.actor,
                          tableId: table['id'] as String, active: value == 'activate');
                        await refresh();
                      } catch (e) {
                        if (mounted) messenger.showSnackBar(SnackBar(content: Text(e.toString())));
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'edit', child: Text('Edit')),
                      PopupMenuItem(value: active ? 'deactivate' : 'activate',
                        child: Text(active ? 'Deactivate' : 'Activate')),
                    ],
                  ) : null,
                ));
              },
            ),
        ),
    );
  }
}


class _DiningTableEditorDialog extends StatefulWidget {
  const _DiningTableEditorDialog({this.table});

  final Map<String, Object?>? table;

  @override
  State<_DiningTableEditorDialog> createState() => _DiningTableEditorDialogState();
}

class _DiningTableEditorDialogState extends State<_DiningTableEditorDialog> {
  late final TextEditingController nameController;
  late final TextEditingController capacityController;

  @override
  void initState() {
    super.initState();
    nameController = TextEditingController(
      text: widget.table?['name'] as String? ?? '',
    );
    capacityController = TextEditingController(
      text: (widget.table?['capacity'] as int? ?? 2).toString(),
    );
  }

  @override
  void dispose() {
    nameController.dispose();
    capacityController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.table == null ? 'Add dining table' : 'Edit dining table'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: nameController,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Table name'),
          ),
          TextField(
            controller: capacityController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Seating capacity'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final name = nameController.text.trim();
            final capacity = int.tryParse(capacityController.text);
            if (name.isNotEmpty && capacity != null && capacity > 0) {
              Navigator.pop(context, (name, capacity));
            }
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
