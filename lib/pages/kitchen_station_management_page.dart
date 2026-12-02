// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/kitchen_station_repository.dart';

class KitchenStationManagementPage extends StatefulWidget {
  const KitchenStationManagementPage({super.key, required this.actor});
  final AuthSession actor;
  @override
  State<KitchenStationManagementPage> createState() => _KitchenStationManagementPageState();
}

class _KitchenStationManagementPageState extends State<KitchenStationManagementPage> {
  final repository = KitchenStationRepository(AppDatabase.instance);
  List<KitchenStation> stations = [];
  List<Map<String, Object?>> menuItems = [];
  Map<String, String> assignments = {};
  bool loading = true;
  String? error;

  @override
  void initState() { super.initState(); refresh(); }

  Future<void> refresh() async {
    setState(() { loading = true; error = null; });
    try {
      final db = await AppDatabase.instance.database;
      final loadedStations = await repository.getStations();
      final loadedMenu = await db.query('menu_items', columns: ['id', 'name', 'sku'],
        where: 'needs_review = 0', orderBy: 'name COLLATE NOCASE ASC');
      final rows = await db.query('menu_item_kitchen_stations');
      if (!mounted) return;
      setState(() {
        stations = loadedStations;
        menuItems = loadedMenu;
        assignments = {for (final row in rows)
          row['menu_item_id'] as String: row['station_id'] as String};
        loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> editStation([KitchenStation? station]) async {
    final name = TextEditingController(text: station?.name ?? '');
    final sort = TextEditingController(text: '${station?.sortOrder ?? stations.length}');
    var active = station?.isActive ?? true;
    final result = await showDialog<List<Object?>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, update) =>
        AlertDialog(
          title: Text(station == null ? 'Add kitchen station' : 'Edit kitchen station'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, autofocus: true,
              decoration: const InputDecoration(labelText: 'Station name')),
            TextField(controller: sort, keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Display order')),
            SwitchListTile(title: const Text('Active'), value: active,
              onChanged: (value) => update(() => active = value)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext,
              [name.text, int.tryParse(sort.text) ?? 0, active]),
              child: const Text('Save')),
          ],
        )),
    );
    name.dispose(); sort.dispose();
    if (result == null) return;
    try {
      await repository.saveStation(actor: widget.actor, id: station?.id,
        name: result[0] as String, sortOrder: result[1] as int,
        isActive: result[2] as bool);
      await refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> assign(String menuItemId, String? stationId) async {
    if (stationId == null) return;
    try {
      await repository.assignMenuItem(actor: widget.actor,
        menuItemId: menuItemId, stationId: stationId);
      await refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      appBar: AppBar(title: const Text('Kitchen stations')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => editStation(), icon: const Icon(Icons.add),
        label: const Text('Add station')),
      body: error != null ? Center(child: Text(error!))
        : RefreshIndicator(onRefresh: refresh,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Text('Stations', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            for (final station in stations)
              Card(child: ListTile(
                leading: Icon(station.isActive ? Icons.soup_kitchen : Icons.pause_circle_outline),
                title: Text(station.name),
                subtitle: Text(station.isActive ? 'Active' : 'Inactive'),
                trailing: IconButton(icon: const Icon(Icons.edit_outlined),
                  tooltip: 'Edit station', onPressed: () => editStation(station)),
              )),
            const SizedBox(height: 20),
            Text('Menu item routing', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            const Text('Each menu item is sent to its assigned active station when an order is fired.'),
            const SizedBox(height: 8),
            for (final item in menuItems)
              Card(child: ListTile(
                title: Text(item['name'] as String),
                subtitle: Text(item['sku'] as String? ?? 'Add a shared SKU to synchronize this route across terminals'),
                trailing: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width < 360 ? 104 : MediaQuery.sizeOf(context).width < 600 ? 124 : 180,
                  ),
                  child: DropdownButton<String>(
                  isExpanded: true,
                  value: stations.any((s) => s.id == assignments[item['id']] && s.isActive)
                    ? assignments[item['id']] : null,
                  hint: const Text('Select station'),
                  items: stations.where((s) => s.isActive).map((s) =>
                    DropdownMenuItem(value: s.id, child: Text(s.name,
                      overflow: TextOverflow.ellipsis))).toList(),
                  onChanged: item['sku'] == null ? null
                    : (value) => assign(item['id'] as String, value),
                  ),
                ),
              )),
          ]),
        ),
    );
  }
}
