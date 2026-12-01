import 'dart:async';
import 'dart:io';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:print_bluetooth_thermal_plus/print_bluetooth_thermal.dart';
import 'package:permission_handler/permission_handler.dart';

enum ThermalPrinterConnection { bluetooth, network }

/// Persists printer settings and sends ESC/POS bytes to a paired Bluetooth
/// printer or a private-LAN printer listening on raw TCP (normally port 9100).
class ThermalPrintService {
  ThermalPrintService({
    FlutterSecureStorage? storage,
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _connectionKey = 'thermal_printer_connection';
  static const _bluetoothMacKey = 'thermal_printer_bluetooth_mac';
  static const _bluetoothNameKey = 'thermal_printer_bluetooth_name';
  static const _hostKey = 'thermal_printer_network_host';
  static const _portKey = 'thermal_printer_network_port';
  static const _paperWidthKey = 'thermal_printer_paper_width';

  Future<Map<String, String>> readSettings() async {
    final values = await _storage.readAll();
    return {
      'connection': values[_connectionKey] ?? 'bluetooth',
      'bluetoothMac': values[_bluetoothMacKey] ?? '',
      'bluetoothName': values[_bluetoothNameKey] ?? '',
      'host': values[_hostKey] ?? '',
      'port': values[_portKey] ?? '9100',
      'paperWidth': values[_paperWidthKey] ?? '80',
    };
  }

  Future<void> saveBluetooth({
    required String macAddress,
    required String name,
    required int paperWidthMm,
  }) async {
    _validatePaperWidth(paperWidthMm);
    if (macAddress.trim().isEmpty) {
      throw ArgumentError.value(macAddress, 'macAddress');
    }
    await _storage.write(key: _connectionKey, value: 'bluetooth');
    await _storage.write(key: _bluetoothMacKey, value: macAddress.trim());
    await _storage.write(key: _bluetoothNameKey, value: name.trim());
    await _storage.write(key: _paperWidthKey, value: '$paperWidthMm');
  }

  Future<void> saveNetwork({
    required String host,
    required int port,
    required int paperWidthMm,
  }) async {
    validatePrivatePrinterAddress(host);
    if (port < 1 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'Must be between 1 and 65535.');
    }
    _validatePaperWidth(paperWidthMm);
    await _storage.write(key: _connectionKey, value: 'network');
    await _storage.write(key: _hostKey, value: host.trim());
    await _storage.write(key: _portKey, value: '$port');
    await _storage.write(key: _paperWidthKey, value: '$paperWidthMm');
  }

  static void _validatePaperWidth(int width) {
    if (width != 58 && width != 80) {
      throw ArgumentError.value(width, 'paperWidthMm',
          'Only 58mm and 80mm rolls are supported.');
    }
  }

  /// Only private IPv4 addresses are accepted for LAN printer destinations.
  /// This prevents accidental sending of POS data to a public host.
  static void validatePrivatePrinterAddress(String host) {
    final address = InternetAddress.tryParse(host.trim());
    if (address == null || address.type != InternetAddressType.IPv4) {
      throw ArgumentError.value(host, 'host', 'Enter a valid private IPv4 address.');
    }
    final octets = address.rawAddress;
    final privateAddress = octets[0] == 10 ||
        (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
        (octets[0] == 192 && octets[1] == 168);
    if (!privateAddress) {
      throw ArgumentError.value(host, 'host',
          'Use a private LAN address (10.x, 172.16–31.x or 192.168.x).');
    }
  }

  Future<bool> _requestBluetoothPermission() async {
    final status = await Permission.bluetoothConnect.request();
    return status.isGranted;
  }

  Future<List<BluetoothInfo>> getPairedBluetoothPrinters() async {
    final runtimePermission = await _requestBluetoothPermission();
    final permitted = runtimePermission &&
        await PrintBluetoothThermal.isPermissionBluetoothGranted;
    if (!permitted) {
      throw StateError(
        'Bluetooth permission is not granted. Allow Nearby devices for '
        'KUSHIGRAND POS in Android Settings, then scan again.',
      );
    }
    final enabled = await PrintBluetoothThermal.bluetoothEnabled;
    if (!enabled) {
      throw StateError('Turn on Bluetooth and pair the printer in Android Settings first.');
    }
    return PrintBluetoothThermal.pairedBluetooths;
  }

  Future<void> connectBluetooth(String macAddress) async {
    final runtimePermission = await _requestBluetoothPermission();
    final permitted = runtimePermission &&
        await PrintBluetoothThermal.isPermissionBluetoothGranted;
    if (!permitted) {
      throw StateError('Grant Nearby devices permission to KUSHIGRAND POS in Android Settings.');
    }
    final enabled = await PrintBluetoothThermal.bluetoothEnabled;
    if (!enabled) throw StateError('Bluetooth is turned off.');
    final connected = await PrintBluetoothThermal.connect(
      macPrinterAddress: macAddress,
    );
    if (!connected) {
      throw StateError('Could not connect to the selected printer. Check that it is paired, powered on and in range.');
    }
  }

  Future<void> printConfigured(List<int> bytes) async {
    if (bytes.isEmpty) throw ArgumentError('There is no print data.');
    final settings = await readSettings();
    if (settings['connection'] == 'network') {
      final host = settings['host'] ?? '';
      final port = int.tryParse(settings['port'] ?? '') ?? 9100;
      validatePrivatePrinterAddress(host);
      if (port < 1 || port > 65535) {
        throw StateError('The saved network printer port is invalid.');
      }
      Socket? socket;
      try {
        socket = await Socket.connect(
          host,
          port,
          timeout: const Duration(seconds: 5),
        );
        socket.add(bytes);
        await socket.flush().timeout(const Duration(seconds: 10));
        await socket.close().timeout(const Duration(seconds: 3));
      } on SocketException catch (error) {
        throw StateError('Cannot reach printer at $host:$port: ${error.message}');
      } on TimeoutException {
        throw StateError('Printer at $host:$port did not respond in time.');
      } finally {
        socket?.destroy();
      }
      return;
    }

    final mac = settings['bluetoothMac'] ?? '';
    if (mac.isEmpty) {
      throw StateError('Select and save a paired Bluetooth printer in Printer Settings first.');
    }
    var connected = await PrintBluetoothThermal.connectionStatus;
    if (!connected) {
      await connectBluetooth(mac);
      connected = await PrintBluetoothThermal.connectionStatus;
    }
    if (!connected) throw StateError('Bluetooth printer is not connected.');
    final sent = await PrintBluetoothThermal.writeBytes(bytes);
    if (!sent) throw StateError('Bluetooth printer did not accept the print data.');
  }

  Future<List<int>> buildTestTicket({int paperWidthMm = 80}) async {
    _validatePaperWidth(paperWidthMm);
    final profile = await CapabilityProfile.load();
    final generator = Generator(
      paperWidthMm == 58 ? PaperSize.mm58 : PaperSize.mm80,
      profile,
    );
    final bytes = <int>[];
    bytes.addAll(generator.reset());
    bytes.addAll(generator.text(
      'KUSHIGRAND POS',
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    ));
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('THERMAL PRINTER TEST',
        styles: const PosStyles(align: PosAlign.center, bold: true)));
    bytes.addAll(generator.text('Bluetooth / LAN ESC-POS'));
    bytes.addAll(generator.text(DateTime.now().toLocal().toString()));
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('If this text is readable, the printer is connected.'));
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.cut());
    return bytes;
  }

  Future<List<int>> buildReceipt({
    required Map<String, Object?> order,
    required List<Map<String, Object?>> items,
    required List<Map<String, Object?>> payments,
    int paperWidthMm = 80,
  }) async {
    _validatePaperWidth(paperWidthMm);
    final profile = await CapabilityProfile.load();
    final generator = Generator(
      paperWidthMm == 58 ? PaperSize.mm58 : PaperSize.mm80,
      profile,
    );
    final bytes = <int>[];
    final total = order['total_paise'] as int? ?? 0;
    final paid = payments.where((p) => p['status'] == 'captured')
        .fold<int>(0, (sum, p) => sum + (p['amount_paise'] as int? ?? 0));
    final createdAt = order['created_at_utc_ms'] as int? ?? 0;
    final created = DateTime.fromMillisecondsSinceEpoch(createdAt).toLocal();
    final date = '${created.day.toString().padLeft(2, '0')}/'
        '${created.month.toString().padLeft(2, '0')}/${created.year} '
        '${created.hour.toString().padLeft(2, '0')}:'
        '${created.minute.toString().padLeft(2, '0')}';

    bytes.addAll(generator.reset());
    bytes.addAll(generator.text('KUSHIGRAND',
        styles: const PosStyles(align: PosAlign.center, bold: true,
            height: PosTextSize.size2, width: PosTextSize.size2)));
    bytes.addAll(generator.text('RESTAURANT BILL',
        styles: const PosStyles(align: PosAlign.center)));
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('Order: ${order['order_number'] ?? '-'}'));
    bytes.addAll(generator.text('Date: $date'));
    bytes.addAll(generator.text('Type: ${order['order_type'] ?? '-'}'));
    if (order['table_name'] != null) {
      bytes.addAll(generator.text('Table: ${order['table_name']}'));
    }
    bytes.addAll(generator.hr());
    for (final item in items) {
      final quantity = _formatQuantity(item['quantity_milli']);
      final name = (item['item_name_snapshot'] as String? ?? 'Item').trim();
      final line = item['line_total_paise'] as int? ?? 0;
      bytes.addAll(generator.text('$quantity x $name'));
      final modifiers = item['modifiers'];
      if (modifiers is List) {
        for (final rawModifier in modifiers) {
          if (rawModifier is Map) {
            bytes.addAll(generator.text(
              '  + ${rawModifier['group_name_snapshot'] ?? ''}: ${rawModifier['option_name_snapshot'] ?? ''}'));
          }
        }
      }
      final itemNote = (item['notes'] as String? ?? '').trim();
      if (itemNote.isNotEmpty) bytes.addAll(generator.text('  Note: $itemNote'));
      bytes.addAll(generator.text('  Rs ${_money(line)}',
          styles: const PosStyles(align: PosAlign.right)));
    }
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('Subtotal: Rs ${_money(order['subtotal_paise'])}'));
    bytes.addAll(generator.text('Discount: Rs ${_money(order['discount_paise'])}'));
    bytes.addAll(generator.text('GST: Rs ${_money(order['tax_paise'])}'));
    bytes.addAll(generator.text('Service charge: Rs ${_money(order['service_charge_paise'])}'));
    bytes.addAll(generator.text('TOTAL: Rs ${_money(total)}',
        styles: const PosStyles(bold: true, height: PosTextSize.size2)));
    bytes.addAll(generator.hr());
    for (final payment in payments.where((p) => p['status'] == 'captured')) {
      bytes.addAll(generator.text(
        '${(payment['payment_method'] as String? ?? '').toUpperCase()}: '
        'Rs ${_money(payment['amount_paise'])}',
      ));
    }
    bytes.addAll(generator.text('PAID: Rs ${_money(paid)}'));
    bytes.addAll(generator.text('BALANCE: Rs ${_money(total - paid)}',
        styles: const PosStyles(bold: true)));
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.text('Thank you! Visit again.',
        styles: const PosStyles(align: PosAlign.center)));
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.cut());
    return bytes;
  }

  Future<List<int>> buildSplitBillReceipt({
    required Map<String, Object?> order,
    required Map<String, Object?> bill,
    required List<Map<String, Object?>> items,
    required List<Map<String, Object?>> payments,
    int paperWidthMm = 80,
  }) async {
    _validatePaperWidth(paperWidthMm);
    final profile = await CapabilityProfile.load();
    final generator = Generator(
      paperWidthMm == 58 ? PaperSize.mm58 : PaperSize.mm80,
      profile,
    );
    final bytes = <int>[];
    final total = bill['total_paise'] as int? ?? 0;
    final paid = payments.where((p) => p['status'] == 'captured')
        .fold<int>(0, (sum, p) => sum + (p['amount_paise'] as int? ?? 0));
    var taxableGross = 0;
    var grossTax = 0;
    for (final item in items) {
      final quantity = item['quantity_milli'] as int? ?? 0;
      final unitPrice = item['unit_price_paise'] as int? ?? 0;
      final base = (unitPrice * quantity + 500) ~/ 1000;
      taxableGross += base;
      grossTax += (item['line_total_paise'] as int? ?? 0) - base;
    }
    final discount = bill['discount_paise'] as int? ?? 0;
    final taxDiscount = bill['tax_adjustment_paise'] as int? ?? 0;
    final netTax = grossTax - taxDiscount;
    bytes.addAll(generator.reset());
    bytes.addAll(generator.text('KUSHIGRAND',
        styles: const PosStyles(align: PosAlign.center, bold: true,
            height: PosTextSize.size2, width: PosTextSize.size2)));
    bytes.addAll(generator.text('SPLIT BILL',
        styles: const PosStyles(align: PosAlign.center, bold: true)));
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('Order: ${order['order_number'] ?? '-'}'));
    bytes.addAll(generator.text('Bill: ${bill['bill_number'] ?? '-'}'));
    for (final item in items) {
      final quantity = _formatQuantity(item['quantity_milli']);
      final name = (item['item_name_snapshot'] as String? ?? 'Item').trim();
      bytes.addAll(generator.text('$quantity x $name'));
      final modifiers = item['modifiers'];
      if (modifiers is List) {
        for (final rawModifier in modifiers) {
          if (rawModifier is Map) {
            bytes.addAll(generator.text(
              '  + ${rawModifier['group_name_snapshot'] ?? ''}: ${rawModifier['option_name_snapshot'] ?? ''}'));
          }
        }
      }
      final itemNote = (item['notes'] as String? ?? '').trim();
      if (itemNote.isNotEmpty) bytes.addAll(generator.text('  Note: $itemNote'));
      bytes.addAll(generator.text(
        '  Rs ${_money(item['line_total_paise'])}',
        styles: const PosStyles(align: PosAlign.right),
      ));
    }
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('Taxable value: Rs ${_money(taxableGross - discount)}'));
    bytes.addAll(generator.text('GST: Rs ${_money(grossTax)}'));
    bytes.addAll(generator.text('GST discount: Rs ${_money(taxDiscount)}'));
    bytes.addAll(generator.text('Net GST: Rs ${_money(netTax)}'));
    bytes.addAll(generator.text('Service charge: Rs ${_money(bill['service_charge_paise'])}'));
    bytes.addAll(generator.text('TOTAL: Rs ${_money(total)}',
        styles: const PosStyles(bold: true, height: PosTextSize.size2)));
    bytes.addAll(generator.hr());
    for (final payment in payments.where((p) => p['status'] == 'captured')) {
      bytes.addAll(generator.text(
        '${(payment['payment_method'] as String? ?? '').toUpperCase()}: Rs ${_money(payment['amount_paise'])}',
      ));
    }
    bytes.addAll(generator.text('PAID: Rs ${_money(paid)}'));
    bytes.addAll(generator.text('BALANCE: Rs ${_money(total - paid)}',
        styles: const PosStyles(bold: true)));
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.text('Thank you! Visit again.',
        styles: const PosStyles(align: PosAlign.center)));
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.cut());
    return bytes;
  }

  Future<List<int>> buildKot({
    required Map<String, Object?> ticket,
    required List<Map<String, Object?>> items,
    int paperWidthMm = 80,
  }) async {
    _validatePaperWidth(paperWidthMm);
    final profile = await CapabilityProfile.load();
    final generator = Generator(
      paperWidthMm == 58 ? PaperSize.mm58 : PaperSize.mm80,
      profile,
    );
    final bytes = <int>[];
    final createdAt = ticket['created_at_utc_ms'] as int? ?? 0;
    final created = DateTime.fromMillisecondsSinceEpoch(createdAt).toLocal();
    bytes.addAll(generator.reset());
    bytes.addAll(generator.text('KITCHEN ORDER',
        styles: const PosStyles(align: PosAlign.center, bold: true,
            height: PosTextSize.size2, width: PosTextSize.size2)));
    bytes.addAll(generator.text(ticket['ticket_number'] as String? ?? '-',
        styles: const PosStyles(align: PosAlign.center, bold: true,
            height: PosTextSize.size2)));
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('Order: ${ticket['order_number'] ?? '-'}',
        styles: const PosStyles(bold: true)));
    bytes.addAll(generator.text(
        'Time: ${created.day.toString().padLeft(2, '0')}/'
        '${created.month.toString().padLeft(2, '0')}/${created.year} '
        '${created.hour.toString().padLeft(2, '0')}:'
        '${created.minute.toString().padLeft(2, '0')}'));
    bytes.addAll(generator.text('Type: ${ticket['order_type'] ?? '-'}'));
    if (ticket['table_name'] != null) {
      bytes.addAll(generator.text('TABLE: ${ticket['table_name']}',
          styles: const PosStyles(bold: true, height: PosTextSize.size2)));
    }
    for (final key in ['order_notes', 'kitchen_note']) {
      final note = (ticket[key] as String? ?? '').trim();
      if (note.isNotEmpty) bytes.addAll(generator.text('${key == 'order_notes' ? 'ORDER' : 'KITCHEN'} NOTE: $note'));
    }
    bytes.addAll(generator.hr());
    for (final item in items) {
      bytes.addAll(generator.text(
        '${_formatQuantity(item['quantity_milli'])} x '
        '${item['item_name_snapshot'] ?? 'Item'}',
        styles: const PosStyles(bold: true, height: PosTextSize.size2),
      ));
      final modifiers = item['modifiers'];
      if (modifiers is List) {
        for (final rawModifier in modifiers) {
          if (rawModifier is Map) {
            final group = (rawModifier['group_name_snapshot'] as String? ?? '').trim();
            final option = (rawModifier['option_name_snapshot'] as String? ?? '').trim();
            final label = [group, option].where((part) => part.isNotEmpty).join(': ');
            if (label.isNotEmpty) {
              bytes.addAll(generator.text('  MODIFIER: $label',
                  styles: const PosStyles(bold: true)));
            }
          }
        }
      }
      final note = (item['notes'] as String? ?? '').trim();
      if (note.isNotEmpty) bytes.addAll(generator.text('  NOTE: $note'));
    }
    if (items.isEmpty) bytes.addAll(generator.text('No items on this ticket.'));
    bytes.addAll(generator.hr());
    bytes.addAll(generator.text('--- END OF TICKET ---',
        styles: const PosStyles(align: PosAlign.center, bold: true)));
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.cut());
    return bytes;
  }

  static String _money(Object? value) {
    final paise = value is int ? value : 0;
    return (paise / 100).toStringAsFixed(2);
  }

  static String _formatQuantity(Object? value) {
    final milli = value is int ? value : 0;
    var result = (milli / 1000).toStringAsFixed(3);
    while (result.endsWith('0')) {
      result = result.substring(0, result.length - 1);
    }
    if (result.endsWith('.')) result = result.substring(0, result.length - 1);
    return result;
  }
}
