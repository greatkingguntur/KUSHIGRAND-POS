// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';
import 'package:print_bluetooth_thermal_plus/print_bluetooth_thermal.dart';

import '../data/auth_repository.dart';
import '../services/thermal_print_service.dart';

class PrinterSettingsPage extends StatefulWidget {
  const PrinterSettingsPage({super.key, required this.actor});

  final AuthSession actor;

  @override
  State<PrinterSettingsPage> createState() => _PrinterSettingsPageState();
}

class _PrinterSettingsPageState extends State<PrinterSettingsPage> {
  final service = ThermalPrintService();
  final hostController = TextEditingController();
  final portController = TextEditingController(text: '9100');
  List<BluetoothInfo> pairedPrinters = [];
  String connection = 'bluetooth';
  String? selectedMac;
  String selectedName = '';
  int paperWidth = 80;
  bool loading = true;
  bool scanning = false;
  bool saving = false;
  bool testing = false;
  String? error;

  bool get canManage => ['owner', 'manager'].contains(widget.actor.user.role);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    hostController.dispose();
    portController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final settings = await service.readSettings();
      if (!mounted) return;
      setState(() {
        connection = settings['connection'] ?? 'bluetooth';
        selectedMac = (settings['bluetoothMac'] ?? '').isEmpty
            ? null
            : settings['bluetoothMac'];
        selectedName = settings['bluetoothName'] ?? '';
        hostController.text = settings['host'] ?? '';
        portController.text = settings['port'] ?? '9100';
        paperWidth = int.tryParse(settings['paperWidth'] ?? '') ?? 80;
        loading = false;
      });
      if (connection == 'bluetooth') await _scanPairedPrinters();
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> _scanPairedPrinters() async {
    if (scanning) return;
    setState(() { scanning = true; error = null; });
    try {
      final devices = await service.getPairedBluetoothPrinters();
      if (!mounted) return;
      setState(() {
        pairedPrinters = devices;
        if (selectedMac == null && devices.isNotEmpty) {
          selectedMac = devices.first.macAdress;
          selectedName = devices.first.name;
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => scanning = false);
    }
  }

  Future<void> _save() async {
    if (!canManage || saving) return;
    setState(() { saving = true; error = null; });
    try {
      if (connection == 'bluetooth') {
        final mac = selectedMac;
        if (mac == null || mac.isEmpty) {
          throw StateError('Pair a Bluetooth printer in Android Settings and select it here.');
        }
        await service.saveBluetooth(
          macAddress: mac,
          name: selectedName,
          paperWidthMm: paperWidth,
        );
        await service.connectBluetooth(mac);
      } else {
        final port = int.tryParse(portController.text.trim());
        if (port == null) throw const FormatException('Enter a valid printer port.');
        await service.saveNetwork(
          host: hostController.text,
          port: port,
          paperWidthMm: paperWidth,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Printer settings saved.')),
      );
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _testPrint() async {
    if (!canManage || testing) return;
    setState(() { testing = true; error = null; });
    try {
      final bytes = await service.buildTestTicket(paperWidthMm: paperWidth);
      await service.printConfigured(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Test data sent to the configured printer. Check the paper output.')),
      );
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!canManage) {
      return const Center(child: Text('Only owners and managers can configure printers.'));
    }
    if (loading) return const Center(child: CircularProgressIndicator());
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Thermal printers',
            style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        const Text(
          'Connect a paired Bluetooth printer or a network printer on the restaurant LAN. '
          'Use ESC/POS-compatible 58mm or 80mm printers.',
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Connection type', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'bluetooth', label: Text('Bluetooth'), icon: Icon(Icons.bluetooth)),
                    ButtonSegment(value: 'network', label: Text('LAN / Wi-Fi'), icon: Icon(Icons.wifi)),
                  ],
                  selected: {connection},
                  onSelectionChanged: (value) => setState(() {
                    connection = value.first;
                    error = null;
                  }),
                ),
                const SizedBox(height: 16),
                if (connection == 'bluetooth') ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text('Paired Bluetooth devices',
                            style: Theme.of(context).textTheme.titleSmall),
                      ),
                      IconButton(
                        tooltip: 'Refresh paired devices',
                        onPressed: scanning ? null : _scanPairedPrinters,
                        icon: scanning
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                  if (pairedPrinters.isEmpty && !scanning)
                    const Text('No paired devices found. Pair the printer in Android Bluetooth settings first.'),
                  RadioGroup<String>(
                    groupValue: selectedMac,
                    onChanged: (value) {
                      final selected = pairedPrinters.where(
                        (printer) => printer.macAdress == value,
                      );
                      setState(() {
                        selectedMac = value;
                        selectedName = selected.isEmpty ? '' : selected.first.name;
                      });
                    },
                    child: Column(
                      children: [
                        for (final printer in pairedPrinters)
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.zero,
                            value: printer.macAdress,
                            title: Text(printer.name),
                            subtitle: Text(printer.macAdress),
                          ),
                      ],
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: hostController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Printer private IPv4 address',
                      hintText: '192.168.1.100',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: portController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'TCP port',
                      helperText: 'Most ESC/POS network printers use port 9100.',
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: paperWidth,
                  decoration: const InputDecoration(
                    labelText: 'Thermal paper width',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 58, child: Text('58 mm')),
                    DropdownMenuItem(value: 80, child: Text('80 mm')),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => paperWidth = value);
                  },
                ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: saving ? null : _save,
                  icon: saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_outlined),
                  label: Text(saving ? 'Saving…' : 'Save and connect'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: testing ? null : _testPrint,
                  icon: testing
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.print_outlined),
                  label: Text(testing ? 'Sending test…' : 'Print test ticket'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'Bluetooth printers must first be paired in Android Settings. '
              'On Android 12 and later, allow Nearby devices permission. '
              'For LAN printing, the POS device and printer must be on the same network. '
              'A successful send means the device accepted the data; always verify the physical print.',
            ),
          ),
        ),
      ],
    );
  }
}
