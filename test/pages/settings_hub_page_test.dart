// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/pages/settings_hub_page.dart';

AuthSession sessionFor(String role) => AuthSession(
      AuthenticatedUser(
        id: 'user-$role',
        displayName: role,
        role: role,
        permissions: const {},
      ),
    );

ListTile tileFor(WidgetTester tester, String title) {
  final titleFinder = find.text(title);
  expect(titleFinder, findsOneWidget);
  return tester.widget<ListTile>(
    find.ancestor(of: titleFinder, matching: find.byType(ListTile)),
  );
}

void main() {
  testWidgets('owner can access both staff and printer settings', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsHubPage(actor: sessionFor('owner'))),
    );

    await tester.scrollUntilVisible(
      find.text('Staff and terminals'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tileFor(tester, 'Staff and terminals').enabled, isTrue);
    await tester.scrollUntilVisible(
      find.text('Thermal printers'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tileFor(tester, 'Thermal printers').enabled, isTrue);
    expect(find.text('Only owners and managers can open these settings.'),
        findsNothing);
  });

  testWidgets('manager can access both staff and printer settings',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsHubPage(actor: sessionFor('manager'))),
    );

    await tester.scrollUntilVisible(
      find.text('Staff and terminals'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tileFor(tester, 'Staff and terminals').enabled, isTrue);
    await tester.scrollUntilVisible(
      find.text('Thermal printers'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tileFor(tester, 'Thermal printers').enabled, isTrue);
  });

  testWidgets('cashier sees settings but cannot open management screens',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsHubPage(actor: sessionFor('cashier'))),
    );

    await tester.scrollUntilVisible(
      find.text('Staff and terminals'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final staffTile = tileFor(tester, 'Staff and terminals');
    expect(staffTile.enabled, isFalse);
    expect(staffTile.onTap, isNull);
    await tester.scrollUntilVisible(
      find.text('Thermal printers'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final printerTile = tileFor(tester, 'Thermal printers');
    expect(printerTile.enabled, isFalse);
    expect(printerTile.onTap, isNull);
    expect(find.text('Only owners and managers can open these settings.'),
        findsOneWidget);
  });
}
