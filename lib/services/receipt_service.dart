import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

class ReceiptService {
  static String money(Object? value) {
    final paise = value is int ? value : 0;
    return 'INR ${(paise / 100).toStringAsFixed(2)}';
  }

  static String _quantity(Object? value) {
    final milli = value is int ? value : 0;
    var formatted = (milli / 1000).toStringAsFixed(3);
    while (formatted.endsWith('0')) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    if (formatted.endsWith('.')) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    return formatted;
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
          pw.Center(child: pw.Text('KUSHIGRAND',
              style: const pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold))),
          pw.Center(child: pw.Text('RESTAURANT BILL',
              style: const pw.TextStyle(fontSize: 9))),
          pw.SizedBox(height: 8),
          pw.Divider(),
          pw.Text('Order: ${order['order_number'] ?? '-'}'),
          if (order['kiosk_token'] != null) pw.Text('KIOSK TOKEN: ${order['kiosk_token']}', style: const pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          pw.Text('Date: $dateText'),
          pw.Text('Type: ${(order['order_type'] as String? ?? '').replaceAll('_', ' ').toUpperCase()}'),
          if (order['table_name'] != null) pw.Text('Table: ${order['table_name']}'),
          if ((order['customer_name'] as String?)?.isNotEmpty ?? false)
            pw.Text('Customer: ${order['customer_name']}'),
          pw.Divider(),
          pw.Row(children: [
            pw.Expanded(flex: 5, child: pw.Text('ITEM',
                style: const pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
            pw.Expanded(child: pw.Text('QTY', textAlign: pw.TextAlign.right,
                style: const pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
            pw.Expanded(flex: 2, child: pw.Text('AMOUNT', textAlign: pw.TextAlign.right,
                style: const pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8))),
          ]),
          pw.SizedBox(height: 4),
          for (final item in items)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 3),
              child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Expanded(flex: 5, child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(item['item_name_snapshot'] as String? ?? 'Item',
                        style: const pw.TextStyle(fontSize: 8)),
                    if (item['modifiers'] is List)
                      for (final modifier in item['modifiers'] as List)
                        if (modifier is Map)
                          pw.Text('  + ${modifier['group_name_snapshot'] ?? ''}: ${modifier['option_name_snapshot'] ?? ''}',
                              style: const pw.TextStyle(fontSize: 7)),
                    if ((item['notes'] as String?)?.trim().isNotEmpty ?? false)
                      pw.Text('  Note: ${item['notes']}', style: const pw.TextStyle(fontSize: 7)),
                  ],
                )),
                pw.Expanded(child: pw.Text(_quantity(item['quantity_milli']),
                    textAlign: pw.TextAlign.right,
                    style: const pw.TextStyle(fontSize: 8))),
                pw.Expanded(flex: 2, child: pw.Text(money(item['line_total_paise']),
                    textAlign: pw.TextAlign.right,
                    style: const pw.TextStyle(fontSize: 8))),
              ]),
            ),
          pw.Divider(),
          _total('Subtotal', order['subtotal_paise']),
          _total('Discount', order['discount_paise']),
          _total('GST', order['tax_paise']),
          _total('Service charge', order['service_charge_paise']),
          pw.Divider(),
          _total('TOTAL', total, bold: true),
          pw.SizedBox(height: 5),
          pw.Text('PAYMENTS',
              style: const pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
          if (payments.isEmpty)
            pw.Text('No payment recorded', style: const pw.TextStyle(fontSize: 8)),
          for (final payment in payments)
            if (payment['status'] == 'captured')
              pw.Row(children: [
                pw.Expanded(child: pw.Text(
                    payment['payment_provider'] == 'razorpay' ? 'RAZORPAY' :
                    (payment['payment_method'] as String? ?? '').toUpperCase(),
                    style: const pw.TextStyle(fontSize: 8))),
                pw.Text(money(payment['amount_paise']),
                    style: const pw.TextStyle(fontSize: 8)),
              ]),
          pw.Divider(),
          _total('Paid', paid),
          _total('Balance', total - paid, bold: true),
          pw.SizedBox(height: 12),
          pw.Center(child: pw.Text('Thank you! Visit again.',
              style: const pw.TextStyle(fontSize: 9))),
        ],
      ),
    ));
    return pdf.save();
  }


  Future<Uint8List> buildSplitBillReceiptPdf({
    required Map<String, Object?> order,
    required Map<String, Object?> bill,
    required List<Map<String, Object?>> items,
    required List<Map<String, Object?>> payments,
  }) async {
    final pdf = pw.Document();
    final total = bill['total_paise'] as int? ?? 0;
    final paid = payments.where((p) => p['status'] == 'captured')
      .fold<int>(0, (sum, p) => sum + (p['amount_paise'] as int? ?? 0));
    var taxableGross = 0;
    var grossTax = 0;
    for (final item in items) {
      final quantity = item['quantity_milli'] as int? ?? 0;
      final unitPrice = item['unit_price_paise'] as int? ?? 0;
      final base = (unitPrice * quantity + 500) ~/ 1000;
      final lineTotal = item['line_total_paise'] as int? ?? 0;
      taxableGross += base;
      // Use the allocated line amount as the source of truth so rounding
      // across split quantities reconciles exactly to the parent order.
      grossTax += lineTotal - base;
    }
    final discount = bill['discount_paise'] as int? ?? 0;
    final taxDiscount = bill['tax_adjustment_paise'] as int? ?? 0;
    final netTax = grossTax - taxDiscount;
    pdf.addPage(pw.Page(
      pageFormat: PdfPageFormat.roll80,
      margin: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(child: pw.Text('KUSHIGRAND',
            style: const pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold))),
          pw.Center(child: pw.Text('SPLIT BILL',
            style: const pw.TextStyle(fontSize: 10))),
          pw.Divider(),
          pw.Text('Order: ${order['order_number'] ?? '-'}'),
          pw.Text('Bill: ${bill['bill_number'] ?? '-'}'),
          pw.Text('Date: ${DateTime.now().toLocal()}'),
          pw.Divider(),
          for (final item in items)
            pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 2),
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Row(children: [
                  pw.Expanded(child: pw.Text(
                    '${item['item_name_snapshot']} × ${_quantity(item['quantity_milli'])}',
                    style: const pw.TextStyle(fontSize: 8))),
                  pw.Text(money(item['line_total_paise']),
                    style: const pw.TextStyle(fontSize: 8)),
                ]),
                if (item['modifiers'] is List)
                  for (final modifier in item['modifiers'] as List)
                    if (modifier is Map)
                      pw.Text('  + ${modifier['group_name_snapshot'] ?? ''}: ${modifier['option_name_snapshot'] ?? ''}',
                        style: const pw.TextStyle(fontSize: 7)),
                if ((item['notes'] as String?)?.trim().isNotEmpty ?? false)
                  pw.Text('  Note: ${item['notes']}', style: const pw.TextStyle(fontSize: 7)),
              ])),
          pw.Divider(),
          _total('Taxable value', taxableGross - discount),
          _total('GST', grossTax),
          _total('GST discount', taxDiscount),
          _total('Net GST', netTax, bold: true),
          _total('Service charge', bill['service_charge_paise']),
          _total('TOTAL', total, bold: true),
          pw.SizedBox(height: 6),
          pw.Text('PAYMENTS', style: const pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
          for (final payment in payments)
            if (payment['status'] == 'captured')
              pw.Row(children: [
                pw.Expanded(child: pw.Text(
                  (payment['payment_method'] as String? ?? '').toUpperCase(),
                  style: const pw.TextStyle(fontSize: 8))),
                pw.Text(money(payment['amount_paise']), style: const pw.TextStyle(fontSize: 8)),
              ]),
          pw.Divider(),
          _total('Paid', paid),
          _total('Balance', total - paid, bold: true),
          pw.SizedBox(height: 10),
          pw.Center(child: pw.Text('Thank you! Visit again.',
            style: const pw.TextStyle(fontSize: 9))),
        ],
      ),
    ));
    return pdf.save();
  }

  /// Builds a kitchen-only ticket. No prices or payment details are included.
  /// The page width can be selected for common 58mm and 80mm thermal rolls.
  Future<Uint8List> buildKotPdf({
    required Map<String, Object?> ticket,
    required List<Map<String, Object?>> items,
    double paperWidthMm = 80,
  }) async {
    if (paperWidthMm != 58 && paperWidthMm != 80) {
      throw ArgumentError.value(paperWidthMm, 'paperWidthMm',
          'Only 58mm and 80mm paper widths are supported.');
    }
    final pdf = pw.Document();
    final pageFormat = PdfPageFormat(
      paperWidthMm * PdfPageFormat.mm,
      200 * PdfPageFormat.mm,
    );
    final createdAt = ticket['created_at_utc_ms'] as int? ?? 0;
    final created = DateTime.fromMillisecondsSinceEpoch(createdAt).toLocal();
    final dateText =
        '${created.day.toString().padLeft(2, '0')}/${created.month.toString().padLeft(2, '0')}/${created.year} '
        '${created.hour.toString().padLeft(2, '0')}:${created.minute.toString().padLeft(2, '0')}';
    pdf.addPage(pw.MultiPage(
      pageFormat: pageFormat,
      margin: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      build: (context) => [
        pw.Center(child: pw.Text('KITCHEN ORDER',
            style: const pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold))),
        pw.Center(child: pw.Text(ticket['ticket_number'] as String? ?? '-',
            style: const pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold))),
        pw.Divider(thickness: 1.5),
        pw.Text('Order: ${ticket['order_number'] ?? '-'}',
            style: const pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
        if (ticket['source_channel'] == 'kiosk' && ticket['kiosk_token'] != null)
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pw.Center(child: pw.Text('CUSTOMER TOKEN  ${ticket['kiosk_token']}',
              style: const pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold))),
          ),
        pw.Text('Time: $dateText', style: const pw.TextStyle(fontSize: 8)),
        pw.Text('Type: ${(ticket['order_type'] as String? ?? '').replaceAll('_', ' ').toUpperCase()}',
            style: const pw.TextStyle(fontSize: 9)),
        if (ticket['table_name'] != null)
          pw.Text('TABLE: ${ticket['table_name']}',
              style: const pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
        if ((ticket['order_notes'] as String?)?.trim().isNotEmpty ?? false)
          pw.Text('ORDER NOTE: ${ticket['order_notes']}',
              style: const pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
        if ((ticket['kitchen_note'] as String?)?.trim().isNotEmpty ?? false)
          pw.Text('KITCHEN NOTE: ${ticket['kitchen_note']}',
              style: const pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
        pw.Divider(thickness: 1.5),
        for (final item in items)
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  '${_quantity(item['quantity_milli'])} x  ${item['item_name_snapshot'] ?? 'Item'}',
                  style: const pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
                ),
                if ((item['notes'] as String?)?.trim().isNotEmpty ?? false)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(left: 8, top: 2),
                    child: pw.Text('NOTE: ${item['notes']}',
                        style: const pw.TextStyle(fontSize: 9)),
                  ),
              ],
            ),
          ),
        if (items.isEmpty)
          pw.Text('No items on this ticket.', style: const pw.TextStyle(fontSize: 9)),
        pw.Divider(thickness: 1.5),
        pw.Center(child: pw.Text('--- END OF TICKET ---',
            style: const pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold))),
      ],
    ));
    return pdf.save();
  }

  static pw.Widget _total(String title, Object? amount, {bool bold = false}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(children: [
          pw.Expanded(child: pw.Text(title, style: pw.TextStyle(
              fontSize: bold ? 10 : 8,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal))),
          pw.Text(money(amount), style: pw.TextStyle(
              fontSize: bold ? 10 : 8,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        ]),
      );
}
