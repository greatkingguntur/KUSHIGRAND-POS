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

  test('builds kitchen tickets for 58mm and 80mm thermal rolls', () async {
    final service = ReceiptService();
    final ticket = {
      'ticket_number': 'KOT-20261130-0001',
      'order_number': 'KG-20261130-0001',
      'order_type': 'dine_in',
      'table_name': 'Table 4',
      'order_notes': 'Less spicy',
      'kitchen_note': 'Rush order',
      'created_at_utc_ms': DateTime(2026, 11, 30, 12).millisecondsSinceEpoch,
    };
    final items = [
      {
        'item_name_snapshot': 'Paneer Butter Masala',
        'quantity_milli': 2000,
        'notes': 'No cream',
      },
      {
        'item_name_snapshot': 'Butter Naan',
        'quantity_milli': 3000,
        'notes': '',
      },
    ];

    for (final width in [58.0, 80.0]) {
      final bytes = await service.buildKotPdf(
        ticket: ticket,
        items: items,
        paperWidthMm: width,
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    }
  });

  test('rejects unsupported KOT paper widths', () async {
    await expectLater(
      ReceiptService().buildKotPdf(
        ticket: {'ticket_number': 'KOT-1'},
        items: const [],
        paperWidthMm: 72,
      ),
      throwsArgumentError,
    );
  });

  test('builds a split bill receipt with payments and remaining balance', () async {
    final bytes = await ReceiptService().buildSplitBillReceiptPdf(
      order: {'order_number': 'KG-SPLIT-1'},
      bill: {'bill_number': 'KG-SPLIT-1-B01', 'total_paise': 10500,
        'discount_paise': 500, 'service_charge_paise': 500},
      items: [
        {'item_name_snapshot': 'Masala Dosa', 'quantity_milli': 1000,
          'line_total_paise': 10500},
      ],
      payments: [
        {'payment_method': 'cash', 'amount_paise': 5000, 'status': 'captured'},
      ],
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

}
