import 'package:flutter_test/flutter_test.dart';

import 'package:kushigrand_pos/services/receipt_service.dart';

void main() {
  test('builds a receipt PDF using captured payments only', () async {
    final service = ReceiptService();
    final bytes = await service.buildReceiptPdf(
      order: {
        'order_number': 'KG-20261130-123456',
        'order_type': 'takeaway',
        'status': 'placed',
        'payment_status': 'partial',
        'subtotal_paise': 10000,
        'discount_paise': 0,
        'tax_paise': 500,
        'total_paise': 10500,
        'created_at_utc_ms': DateTime(2026, 11, 30, 12).millisecondsSinceEpoch,
      },
      items: [
        {
          'item_name_snapshot': 'Masala Dosa',
          'quantity_milli': 1000,
          'line_total_paise': 10500,
        },
      ],
      payments: [
        {'payment_method': 'cash', 'amount_paise': 5000, 'status': 'captured'},
        {'payment_method': 'upi', 'amount_paise': 5500, 'status': 'pending'},
        {'payment_method': 'card', 'amount_paise': 1000, 'status': 'failed'},
      ],
    );

    expect(bytes, isNotEmpty);
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('builds a receipt when no items or payments exist', () async {
    final bytes = await ReceiptService().buildReceiptPdf(
      order: {
        'order_number': 'KG-EMPTY',
        'order_type': 'dine_in',
        'subtotal_paise': 0,
        'discount_paise': 0,
        'tax_paise': 0,
        'total_paise': 0,
        'created_at_utc_ms': DateTime.now().millisecondsSinceEpoch,
      },
      items: [],
      payments: [],
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });
}
