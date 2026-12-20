import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/domain/financial_calculations.dart';
void main(){
 final fixture=jsonDecode(File('web/pos/tests/fixtures/financial-certification.json').readAsStringSync()) as Map<String,dynamic>;
 group('shared integer-paise certification fixtures',(){
  for(final c in fixture['rounding'] as List){test(c['name'] as String,(){expect(roundRatioHalfUpPaise(c['numerator'] as int,c['denominator'] as int),c['expectedPaise']);});}
  for(final c in fixture['gst'] as List){test(c['name'] as String,(){final tax=calculateTaxPaise(basePaise:c['basePaise'] as int,rateBasisPoints:c['rateBasisPoints'] as int,taxInclusive:c['taxInclusive'] as bool);expect(tax,c['taxPaise']);final split=allocateGstPaise(tax!,c['supplyType'] as String)!;expect(split.cgstPaise,c['components']['cgstPaise']);expect(split.sgstPaise,c['components']['sgstPaise']);expect(split.igstPaise,c['components']['igstPaise']);});}
  for(final c in fixture['settlement'] as List){test(c['name'] as String,(){final result=calculateOutstandingPaise(c['totalPaise'] as int,c['capturedPaise'] as int,refundedPaise:c['refundedPaise'] as int)!;expect(result.netCapturedPaise,c['expected']['netCapturedPaise']);expect(result.outstandingPaise,c['expected']['outstandingPaise']);expect(result.overpaidPaise,c['expected']['overpaidPaise']);});}
  test('double-entry journal balances only when debit equals credit',(){expect(isBalancedJournalPaise(debitsPaise:1250,creditsPaise:1250),isTrue);expect(isBalancedJournalPaise(debitsPaise:1250,creditsPaise:1249),isFalse);});
 });
}
