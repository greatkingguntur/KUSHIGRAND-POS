import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// Builds and presents a payslip using the authoritative PR4 salary calculation
/// and PR6 payment ledger values supplied by the payroll screen/repository.
class PayrollPayslipPdf {
  static Future<Uint8List> build({
    required String businessName,
    required String employeeName,
    required String employeeCode,
    required DateTime periodStart,
    required DateTime periodEnd,
    required String currencyCode,
    required double grossPay,
    required double deductions,
    required double netPay,
    required double paidAmount,
    required double pendingAmount,
    required List<Map<String, Object?>> paymentEntries,
    String? designation,
    String? department,
    String? payslipNumber,
  }) async {
    final doc = pw.Document();
    final money = (double value) => '$currencyCode ${value.toStringAsFixed(2)}';
    final fmtDate = (DateTime value) =>
        '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';
    final rows = <List<String>>[
      ['Gross earnings', money(grossPay)],
      ['Total deductions', money(deductions)],
      ['Net salary', money(netPay)],
      ['Paid to date', money(paidAmount)],
      ['Pending balance', money(pendingAmount)],
    ];
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      build: (context) => [
        pw.Text(businessName, style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 6),
        pw.Text('SALARY PAYSLIP', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
        pw.Text('Period: ${fmtDate(periodStart)} - ${fmtDate(periodEnd)}'),
        if (payslipNumber != null) pw.Text('Payslip: $payslipNumber'),
        pw.Divider(),
        pw.Text(employeeName, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
        pw.Text('Employee code: $employeeCode'),
        if (designation != null) pw.Text('Designation: $designation'),
        if (department != null) pw.Text('Department: $department'),
        pw.SizedBox(height: 16),
        pw.TableHelper.fromTextArray(
          headers: const ['Salary breakdown', 'Amount'],
          data: rows,
          cellAlignment: pw.Alignment.centerLeft,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 16),
        pw.Text('Payment history', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
        if (paymentEntries.isEmpty)
          pw.Text('No salary payments recorded for this period.')
        else
          pw.TableHelper.fromTextArray(
            headers: const ['Date', 'Method', 'Reference', 'Amount'],
            data: paymentEntries.map((entry) => [
              entry['paid_on']?.toString() ?? '',
              entry['payment_method']?.toString().toUpperCase() ?? '',
              entry['payment_reference']?.toString() ?? '-',
              money((entry['amount'] as num?)?.toDouble() ?? 0),
            ]).toList(),
          ),
        pw.SizedBox(height: 20),
        pw.Text('This payslip reflects recorded payroll calculations and payments.'),
      ],
    ));
    return doc.save();
  }

  static Future<void> print(Uint8List bytes, {String? name}) =>
      Printing.layoutPdf(
        name: name ?? 'salary-payslip.pdf',
        onLayout: (_) async => bytes,
      );

  static Future<void> shareOrDownload(Uint8List bytes, {String? name}) =>
      Printing.sharePdf(bytes: bytes, filename: name ?? 'salary-payslip.pdf');
}
