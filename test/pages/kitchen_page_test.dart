// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/pages/kitchen_page.dart';

class _FakeKitchenRepository extends OrderRepository {
  _FakeKitchenRepository() : super(AppDatabase(databasePath: ':memory:'));

  final List<Map<String, Object?>> tickets = [];
  final Map<String, List<Map<String, Object?>>> ticketItems = {};

  @override
  Future<List<Map<String, Object?>>> getKitchenStations() async => [];

  @override
  Future<List<Map<String, Object?>>> getKitchenTickets({
    bool activeOnly = true,
    String? stationId,
  }) async =>
      tickets
          .where((ticket) =>
              !activeOnly ||
              !['served', 'cancelled'].contains(ticket['kot_status']))
          .toList(growable: false);

  @override
  Future<List<Map<String, Object?>>> getKitchenTicketItems(
    String ticketId,
  ) async =>
      ticketItems[ticketId] ?? const [];
}

AuthSession _testOwner() => AuthSession(const AuthenticatedUser(
      id: 'test-owner',
      displayName: 'Owner',
      role: 'owner',
      permissions: {},
    ));

Map<String, Object?> _ticket(String id, String orderNumber) => {
      'id': id,
      'ticket_number': 'KOT-$id',
      'kot_status': 'queued',
      'order_number': orderNumber,
      'order_type': 'takeaway',
      'table_name': null,
      'order_notes': null,
      'fired_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
      'prep_target_minutes': 15,
    };

Map<String, Object?> _item(String id) => {
      'id': id,
      'quantity_milli': 1000,
      'status': 'queued',
      'item_name_snapshot': 'Tea',
      'notes': null,
      'modifiers': null,
      'last_change_reason': null,
      'last_change_type': null,
      'last_change_note': null,
    };

void main() {
  final owner = _testOwner();

  testWidgets(
    'kitchen display reloads when a new order arrives',
    (tester) async {
      final repository = _FakeKitchenRepository()
        ..tickets.add(_ticket('first', 'ORDER-001'))
        ..ticketItems['first'] = [_item('first-item')];
      final pageKey = GlobalKey();

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KitchenPage(
            key: pageKey,
            actor: owner,
            repository: repository,
            enableAutoRefresh: false,
          ),
        ),
      ));
      await tester.pump();

      expect(find.textContaining('ORDER-001'), findsOneWidget);

      repository.tickets.add(_ticket('second', 'ORDER-002'));
      repository.ticketItems['second'] = [_item('second-item')];

      await (pageKey.currentState as dynamic).refresh(showLoading: false);
      await tester.pump();

      expect(find.textContaining('ORDER-002'), findsOneWidget);
      expect(find.text('Tea'), findsNWidgets(2));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'kitchen display shows elapsed preparation time and target',
    (tester) async {
      final repository = _FakeKitchenRepository()
        ..tickets.add(_ticket('prep', 'ORDER-PREP'))
        ..ticketItems['prep'] = [_item('prep-item')];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KitchenPage(
            actor: owner,
            repository: repository,
            enableAutoRefresh: false,
          ),
        ),
      ));
      await tester.pump();

      expect(find.textContaining('Prep '), findsOneWidget);
      expect(find.textContaining('target'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
