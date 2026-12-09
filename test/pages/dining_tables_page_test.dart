// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/dining_table_repository.dart';
import 'package:kushigrand_pos/pages/dining_tables_page.dart';

class _FakeDiningTableRepository extends DiningTableRepository {
  _FakeDiningTableRepository() : super(AppDatabase(databasePath: ':memory:'));

  String? lastSectionId;

  @override
  Future<List<Map<String, Object?>>> getSections({required AuthSession actor}) async => [
        {'id': 'floor-main', 'name': 'Main Floor', 'sort_order': 0},
        {'id': 'floor-upper', 'name': 'Upper Floor', 'sort_order': 1},
      ];

  @override
  Future<List<Map<String, Object?>>> getTables({required AuthSession actor, String? sectionId}) async {
    lastSectionId = sectionId;
    return [];
  }

  @override
  Future<List<Map<String, Object?>>> getReservations({required AuthSession actor, DateTime? from, DateTime? to}) async => [];

  @override
  Future<List<Map<String, Object?>>> getAssignableServers({required AuthSession actor}) async => [];
}

AuthSession _owner() => AuthSession(const AuthenticatedUser(
      id: 'test-owner',
      displayName: 'Owner',
      role: 'owner',
      permissions: {PosPermission.manageTables},
    ));

void main() {
  testWidgets('changing floor keeps the selector mounted without a framework exception',
      (tester) async {
    final repository = _FakeDiningTableRepository();

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 900,
          child: DiningTablesPage(actor: _owner(), repository: repository),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final selector = find.byWidgetPredicate(
      (widget) => widget is DropdownButtonFormField<String?>,
    );
    expect(selector, findsOneWidget);

    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(find.text('Upper Floor'), findsOneWidget);

    await tester.tap(find.text('Upper Floor'));
    await tester.pumpAndSettle();

    expect(repository.lastSectionId, 'floor-upper');
    expect(selector, findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
