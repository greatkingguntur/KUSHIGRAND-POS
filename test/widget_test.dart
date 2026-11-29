import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:kushigrand_pos/main.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    sqflite.databaseFactory = databaseFactoryFfi;
  });

  testWidgets('requires owner setup before entering the POS', (tester) async {
    await tester.pumpWidget(const KushiGrandPosApp());
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Set up restaurant owner'), findsOneWidget);
    expect(find.text('Create owner account'), findsOneWidget);
    expect(find.text('Staff sign in'), findsNothing);
  });
}
