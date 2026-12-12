// ignore_for_file: deprecated_member_use

import 'dart:async';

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
  int ticketReadCount = 0;
  bool lastKioskOnly = false;
  Completer<void>? ticketReadGate;

  @override
  Future<List<Map<String, Object?>>> getKitchenStations({required AuthSession actor}) async => [];

  @override
  Future<List<Map<String, Object?>>> getKitchenTickets({
    required AuthSession actor,
    bool activeOnly = true,
    String? stationId,
    bool kioskOnly = false,
  }) async {
    lastKioskOnly = kioskOnly;
    ticketReadCount++;
    await ticketReadGate?.future;
    return tickets
          .where((ticket) =>
              !activeOnly ||
              !['served', 'cancelled'].contains(ticket['kot_status']))
          .toList(growable: false);
  }

  @override
  Future<List<Map<String, Object?>>> getKitchenTicketItems({
    required AuthSession actor,
    required String ticketId,
  }) async => ticketItems[ticketId] ?? const [];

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
      'source_channel': 'kiosk',
      'kiosk_token': 17,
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
      expect(find.text('KIOSK'), findsOneWidget);
      expect(find.textContaining('CUSTOMER TOKEN  17'), findsOneWidget);
      await tester.tap(find.text('Kiosk orders only'));
      await tester.pump();
      expect(repository.lastKioskOnly, isTrue);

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
  testWidgets(
    'kitchen display polls for new orders every five seconds',
    (tester) async {
      final repository = _FakeKitchenRepository()
        ..tickets.add(_ticket('first', 'ORDER-001'))
        ..ticketItems['first'] = [_item('first-item')];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KitchenPage(
            actor: owner,
            repository: repository,
          ),
        ),
      ));
      await tester.pump();
      expect(repository.ticketReadCount, 1);

      repository.tickets.add(_ticket('second', 'ORDER-002'));
      repository.ticketItems['second'] = [_item('second-item')];

      await tester.pump(const Duration(seconds: 4));
      expect(repository.ticketReadCount, 1);
      expect(find.textContaining('ORDER-002'), findsNothing);

      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(repository.ticketReadCount, 2);
      expect(find.textContaining('ORDER-002'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'kitchen display pauses polling in background and refreshes on resume',
    (tester) async {
      final repository = _FakeKitchenRepository()
        ..tickets.add(_ticket('first', 'ORDER-001'))
        ..ticketItems['first'] = [_item('first-item')];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KitchenPage(
            actor: owner,
            repository: repository,
          ),
        ),
      ));
      await tester.pump();
      expect(repository.ticketReadCount, 1);

      repository.tickets.add(_ticket('second', 'ORDER-002'));
      repository.ticketItems['second'] = [_item('second-item')];

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 10));
      expect(repository.ticketReadCount, 1);
      expect(find.textContaining('ORDER-002'), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(repository.ticketReadCount, 2);
      expect(find.textContaining('ORDER-002'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'kitchen display does not start overlapping automatic refreshes',
    (tester) async {
      final gate = Completer<void>();
      final repository = _FakeKitchenRepository()
        ..ticketReadGate = gate
        ..tickets.add(_ticket('first', 'ORDER-001'))
        ..ticketItems['first'] = [_item('first-item')];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KitchenPage(
            actor: owner,
            repository: repository,
          ),
        ),
      ));
      await tester.pump();
      expect(repository.ticketReadCount, 1);

      await tester.pump(const Duration(seconds: 15));
      expect(repository.ticketReadCount, 1);

      gate.complete();
      await tester.pump();
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

}
