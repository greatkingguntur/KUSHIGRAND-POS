// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:kushigrand_pos/main.dart';

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    sqflite.databaseFactory = databaseFactoryFfi;
    // AuthGate subscribes to Supabase auth state even when no user is signed in.
    // Initialize the client with in-memory preferences so widget tests exercise
    // the anonymous login screen without requiring native platform plugins.
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'sb_publishable_test_key',
    );
  });

  testWidgets('authentication gate renders without entering POS anonymously', (tester) async {
    await tester.pumpWidget(const KushiGrandPosApp());
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(Scaffold), findsOneWidget);
    expect(find.text('KUSHIGRAND POS'), findsNothing);
  });
}
