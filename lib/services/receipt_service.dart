import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Creates a printable receipt from immutable order snapshots and captured
/// payment records. All amounts are integer paise in storage.
class ReceiptService {
  static String money(Object? value) {
    final paise = value is int ? value : 0;
    return 'INR ${(paise / 100).toStringAsFixed(2)}';
  }

  static String _quantity(Object? value) {
    final milli = value is int ? value : 0;
    final formatted = (milli / 1000).toStringAsFixed(3);
    return formatted.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\., '');
  }

  Future<Uint8List> buildReceiptPdf({
    required Map<String, Object?> order,
    required List<Map<String, Object?>> items,
    required List<Map<String, Object?>> payments,
  }) async {
    final pdf = pw.Document();
    final total = order['total_paise'] as int? ?? 0;
    final paid = payments.where((p) => p['status'] == 'captured')
      .fold<int>(0, (sum, p) => sum + (p['amount_paise'] as int? ?? 0));
    final dateMs = order['created_at_utc_ms'] as int? ?? 0;
    final placed = DateTime.fromMillisecondsSinceEpoch(dateMs).toLocal();
    final dateText = '${placed.day.toString().padLeft(2, '0')}/${placed.month.toString().padLeft(2, '0')}/${placed.year} '
      '${placed.hour.toString().padLeft(2, '0')}:${placed.minute.toString().padLeft(2, '0')}';

    pdf.addPage(pw.Page(
      pageFormat: PdfPageFormat.roll80,
      margin: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(child: pw.Text('KUSHIGRAND', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold))),
          pw.Center(child: pw.Text('RESTAURANT BILL', style: const pw.TextStyle(fontSize: 9))),
          pw.SizedBox(height: 8),
          pw.Divider(),
          pw.Text('Order: ${order['order_number'] ?? '-'}'),
          pw.Text('Date: $dateText'),
          pw.Text('Type: ${(order['order_type'] as String? ?? '').replaceAll('_', ' ').toUpperCase()}'),
          if (order['table_name'] != null) pw.Text('Table: ${order['table_name']}'),
          if ((order['customer_name'] as String?)?.isNotEmpty ?? false)
            pw.Text('Customer: ${order['customer_name']}'),
          pw.Divider(),
          pw.Row(children: [
            pw.Expanded(flex: 5, child: pw.Text('ITEM', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
            pw.Expanded(child: pw.Text('QTY', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
            pw.Expanded(flex: 2, child: pw.Text('AMOUNT', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
          ]),
          pw.SizedBox(height: 4),
          for (final item in items)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 3),
              child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Expanded(flex: 5, child: pw.Text('${item['item_name_snapshot'] ?? 'Item'}', style: const pw.TextStyle(fontSize: 8))),
                pw.Expanded(child: pw.Text(_quantity(item['quantity_milli']), textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8))),
                pw.Expanded(flex: 2, child: pw.Text(money(item['line_total_paise']), textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8))),
              ]),
            ),
          pw.Divider(),
          _total('Subtotal', order['subtotal_paise']),
          _total('Discount', order['discount_paise']),
          _total('GST', order['tax_paise']),
          pw.Divider(),
          _total('TOTAL', total, bold: true),
          pw.SizedBox(height: 5),
          pw.Text('PAYMENTS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
          if (payments.isEmpty) pw.Text('No payment recorded', style: const pw.TextStyle(fontSize: 8)),
          for (final payment in payments)
            if (payment['status'] == 'captured')
              pw.Row(children: [
                pw.Expanded(child: pw.Text('${(payment['payment_method'] as String? ?? '').toUpperCase()}', style: const pw.TextStyle(fontSize: 8))),
                pw.Text(money(payment['amount_paise']), style: const pw.TextStyle(fontSize: 8)),
              ]),
          pw.Divider(),
          _total('Paid', paid),
          _total('Balance', total - paid, bold: true),
          pw.SizedBox(height: 12),
          pw.Center(child: pw.Text('Thank you! Visit again.', style: const pw.TextStyle(fontSize: 9))),
        ],
      ),
    ));
    return pdf.save();
  }

  static pw.Widget _total(String title, Object? amount, {bool bold = false}) =>
    pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(children: [
        pw.Expanded(child: pw.Text(title, style: pw.TextStyle(fontSize: bold ? 10 : 8, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal))),
        pw.Text(money(amount), style: pw.TextStyle(fontSize: bold ? 10 : 8, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
      ]),
    );
}
), '');
  }

  Future<Uint8List> buildReceiptPdf({
    required Map<String, Object?> order,
    required List<Map<String, Object?>> items,
    required List<Map<String, Object?>> payments,
  }) async {
    final pdf = pw.Document();
    final total = order['total_paise'] as int? ?? 0;
    final paid = payments.where((p) => p['status'] == 'captured')
      .fold<int>(0, (sum, p) => sum + (p['amount_paise'] as int? ?? 0));
    final dateMs = order['created_at_utc_ms'] as int? ?? 0;
    final placed = DateTime.fromMillisecondsSinceEpoch(dateMs).toLocal();
    final dateText = '${placed.day.toString().padLeft(2, '0')}/${placed.month.toString().padLeft(2, '0')}/${placed.year} '
      '${placed.hour.toString().padLeft(2, '0')}:${placed.minute.toString().padLeft(2, '0')}';

    pdf.addPage(pw.Page(
      pageFormat: PdfPageFormat.roll80,
      margin: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(child: pw.Text('KUSHIGRAND', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold))),
          pw.Center(child: pw.Text('RESTAURANT BILL', style: const pw.TextStyle(fontSize: 9))),
          pw.SizedBox(height: 8),
          pw.Divider(),
          pw.Text('Order: ${order['order_number'] ?? '-'}'),
          pw.Text('Date: $dateText'),
          pw.Text('Type: ${(order['order_type'] as String? ?? '').replaceAll('_', ' ').toUpperCase()}'),
          if (order['table_name'] != null) pw.Text('Table: ${order['table_name']}'),
          if ((order['customer_name'] as String?)?.isNotEmpty ?? false)
            pw.Text('Customer: ${order['customer_name']}'),
          pw.Divider(),
          pw.Row(children: [
            pw.Expanded(flex: 5, child: pw.Text('ITEM', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
            pw.Expanded(child: pw.Text('QTY', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
            pw.Expanded(flex: 2, child: pw.Text('AMOUNT', textAlign: pw.TextAlign.right, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
          ]),
          pw.SizedBox(height: 4),
          for (final item in items)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 3),
              child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Expanded(flex: 5, child: pw.Text('${item['item_name_snapshot'] ?? 'Item'}', style: const pw.TextStyle(fontSize: 8))),
                pw.Expanded(child: pw.Text(_quantity(item['quantity_milli']), textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8))),
                pw.Expanded(flex: 2, child: pw.Text(money(item['line_total_paise']), textAlign: pw.TextAlign.right, style: const pw.TextStyle(fontSize: 8))),
              ]),
            ),
          pw.Divider(),
          _total('Subtotal', order['subtotal_paise']),
          _total('Discount', order['discount_paise']),
          _total('GST', order['tax_paise']),
          pw.Divider(),
          _total('TOTAL', total, bold: true),
          pw.SizedBox(height: 5),
          pw.Text('PAYMENTS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
          if (payments.isEmpty) pw.Text('No payment recorded', style: const pw.TextStyle(fontSize: 8)),
          for (final payment in payments)
            if (payment['status'] == 'captured')
              pw.Row(children: [
                pw.Expanded(child: pw.Text('${(payment['payment_method'] as String? ?? '').toUpperCase()}', style: const pw.TextStyle(fontSize: 8))),
                pw.Text(money(payment['amount_paise']), style: const pw.TextStyle(fontSize: 8)),
              ]),
          pw.Divider(),
          _total('Paid', paid),
          _total('Balance', total - paid, bold: true),
          pw.SizedBox(height: 12),
          pw.Center(child: pw.Text('Thank you! Visit again.', style: const pw.TextStyle(fontSize: 9))),
        ],
      ),
    ));
    return pdf.save();
  }

  static pw.Widget _total(String title, Object? amount, {bool bold = false}) =>
    pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(children: [
        pw.Expanded(child: pw.Text(title, style: pw.TextStyle(fontSize: bold ? 10 : 8, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal))),
        pw.Text(money(amount), style: pw.TextStyle(fontSize: bold ? 10 : 8, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
      ]),
    );
}
