// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/hotel_workspace_repository.dart';
import 'package:kushigrand_pos/pages/hotel_management_page.dart';
import 'package:kushigrand_pos/pages/hotel_native_workspace_page.dart';

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int maxPumps = 120,
}) async {
  for (var attempt = 0; attempt < maxPumps && finder.evaluate().isEmpty; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    finder,
    findsOneWidget,
    reason: 'The expected Hotel POS editor did not appear after waiting for asynchronous local data reads.',
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const restaurantId = 'a1000000-0000-4000-8000-000000000001';
  const hotelId = 'a2000000-0000-4000-8000-000000000001';
  const buildingId = 'a3000000-0000-4000-8000-000000000001';
  const floorId = 'a4000000-0000-4000-8000-000000000001';
  const roomTypeId = 'a5000000-0000-4000-8000-000000000001';
  const roomId = 'a6000000-0000-4000-8000-000000000001';
  const guestId = 'a7000000-0000-4000-8000-000000000001';
  const reservationId = 'a8000000-0000-4000-8000-000000000001';
  const checkoutReservationId = 'a8100000-0000-4000-8000-000000000001';

  late HotelWorkspaceRepository repository;
  late AuthSession owner;

  setUpAll(() async {
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'sb_publishable_android_integration_test',
    );
    final database = AppDatabase.instance;
    await database.useWorkspace(restaurantId);
    final db = await database.database;
    await db.delete('sync_queue');
    await db.delete('hotel_sync_entities');
    repository = HotelWorkspaceRepository(database);
    owner = AuthSession(
      const AuthenticatedUser(
        id: 'a9000000-0000-4000-8000-000000000001',
        displayName: 'Release Test Owner',
        role: 'owner',
        permissions: {},
      ),
      restaurantId: restaurantId,
      restaurantName: 'PR15 Hotel Test',
    );

    await repository.save(
      entityType: 'hotel_property',
      entityId: hotelId,
      hotelId: hotelId,
      payload: {
        'id': hotelId,
        'hotel_id': hotelId,
        'restaurant_id': restaurantId,
        'display_name': 'PR15 Android Test Hotel',
        'name': 'PR15 Android Test Hotel',
      },
    );
    await repository.save(
      entityType: 'hotel_building',
      entityId: buildingId,
      hotelId: hotelId,
      payload: {'id': buildingId, 'hotel_id': hotelId, 'name': 'Main Building'},
    );
    await repository.save(
      entityType: 'hotel_floor',
      entityId: floorId,
      hotelId: hotelId,
      payload: {
        'id': floorId,
        'hotel_id': hotelId,
        'building_id': buildingId,
        'name': 'Ground Floor',
        'floor_number': 0,
      },
    );
    await repository.save(
      entityType: 'hotel_room_type',
      entityId: roomTypeId,
      hotelId: hotelId,
      payload: {
        'id': roomTypeId,
        'hotel_id': hotelId,
        'name': 'Standard',
        'code': 'STD',
        'max_adults': 2,
        'max_children': 1,
        'base_occupancy': 2,
      },
    );
    await repository.save(
      entityType: 'hotel_room',
      entityId: roomId,
      hotelId: hotelId,
      payload: {
        'id': roomId,
        'hotel_id': hotelId,
        'room_number': '101',
        'building_id': buildingId,
        'floor_id': floorId,
        'room_type_id': roomTypeId,
        'operational_status': 'available',
        'housekeeping_status': 'clean',
        'is_active': true,
        'capacity': 2,
      },
    );
    await repository.save(
      entityType: 'hotel_guest',
      entityId: guestId,
      hotelId: hotelId,
      payload: {
        'id': guestId,
        'hotel_id': hotelId,
        'restaurant_id': restaurantId,
        'full_name': 'PR15 Test Guest',
      },
    );
    await repository.save(
      entityType: 'hotel_reservation',
      entityId: reservationId,
      hotelId: hotelId,
      payload: {
        'id': reservationId,
        'hotel_id': hotelId,
        'restaurant_id': restaurantId,
        'guest_id': guestId,
        'room_type_id': roomTypeId,
        'check_in_date': DateTime.now().subtract(const Duration(days: 1)).toIso8601String(),
        'check_out_date': DateTime.now().add(const Duration(days: 1)).toIso8601String(),
        'status': 'confirmed',
        'source': 'walk_in',
        'rooms_count': 1,
        'adults': 1,
        'children': 0,
      },
    );
    await repository.save(
      entityType: 'hotel_reservation',
      entityId: checkoutReservationId,
      hotelId: hotelId,
      payload: {
        'id': checkoutReservationId,
        'hotel_id': hotelId,
        'restaurant_id': restaurantId,
        'guest_id': guestId,
        'room_type_id': roomTypeId,
        'room_id': roomId,
        'check_in_date': DateTime.now().subtract(const Duration(days: 1)).toIso8601String(),
        'check_out_date': DateTime.now().add(const Duration(days: 1)).toIso8601String(),
        'status': 'confirmed',
        'source': 'walk_in',
        'rooms_count': 1,
        'adults': 1,
        'children': 0,
      },
    );
  });

  tearDownAll(() async {
    await AppDatabase.instance.close();
  });

  testWidgets(
    'native Hotel Dashboard opens a room and safely cancels room and reservation edits',
    (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: HotelManagementPage(actor: owner),
      ));
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.text('Hotel Dashboard'), findsOneWidget);
      expect(find.text('PR15 Android Test Hotel'), findsOneWidget);

      // The Dashboard is a long scrollable page. The room grid is below the
      // operational cards and is lazily built only when it enters the viewport.
      // Scroll the outer Dashboard list before looking up or tapping the room.
      await tester.scrollUntilVisible(
        find.text('Room 101'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Room 101'), findsOneWidget);
      await tester.tap(find.text('Room 101').first);
      await tester.pumpAndSettle();
      // Opening a preselected room requires asynchronous local SQLite reads.
      // pumpAndSettle alone can return before those futures complete.
      await _pumpUntilFound(tester, find.text('Edit Room management'));
      expect(find.textContaining('Unable to open room:'), findsNothing);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(find.text('Edit Room management'), findsNothing);
      expect(tester.takeException(), isNull);

      final room = await repository.get(
        entityType: 'hotel_room',
        entityId: roomId,
        hotelId: hotelId,
      );
      expect(room?['room_number'], '101');

      // The widget receives runtime fixture IDs, so these constructors cannot be const.
      // ignore: prefer_const_constructors
      await tester.pumpWidget(MaterialApp(
        // ignore: prefer_const_constructors
        home: HotelNativeWorkspacePage(
          title: 'Reservations',
          hotelId: hotelId,
          restaurantId: restaurantId,
          entityType: 'hotel_reservation',
        ),
      ));
      await tester.pumpAndSettle();
      // Exercise the normal native app workflow: open the reservation from
      // the list and invoke its editor, rather than relying on initialRecordId.
      await _pumpUntilFound(tester, find.text(reservationId), maxPumps: 300);
      final editReservationAction = find.byTooltip('Edit reservation');
      expect(editReservationAction, findsOneWidget);
      await tester.tap(editReservationAction);
      await tester.pumpAndSettle();
      // The editor loads six local collections before showing its dialog.
      await _pumpUntilFound(
        tester,
        find.text('Edit reservation'),
        maxPumps: 300,
      );
      expect(find.textContaining('Unable to save reservation:'), findsNothing);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(find.text('Edit reservation'), findsNothing);
      expect(tester.takeException(), isNull);

      final reservation = await repository.get(
        entityType: 'hotel_reservation',
        entityId: reservationId,
        hotelId: hotelId,
      );
      expect(reservation?['status'], 'confirmed');

      // Runtime hotel and restaurant IDs make these widget constructors non-constant.
      // ignore: prefer_const_constructors
      await tester.pumpWidget(MaterialApp(
        // ignore: prefer_const_constructors
        home: HotelNativeWorkspacePage(
          title: 'Reservations',
          hotelId: hotelId,
          restaurantId: restaurantId,
          entityType: 'hotel_reservation',
        ),
      ));
      await tester.pumpAndSettle();
      final cancelRow = find.ancestor(
        of: find.text(reservationId),
        matching: find.byType(ListTile),
      );
      await tester.tap(find.descendant(
        of: cancelRow,
        matching: find.byType(PopupMenuButton<String>),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel reservation').last);
      await tester.pumpAndSettle();
      expect(find.text('Cancel reservation'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'PR15 integration test cancellation');
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();

      final cancelled = await repository.get(
        entityType: 'hotel_reservation',
        entityId: reservationId,
        hotelId: hotelId,
      );
      expect(cancelled?['status'], 'cancelled');
      expect(cancelled?['cancellation_reason'], 'PR15 integration test cancellation');

      final checkInRow = find.ancestor(
        of: find.text(checkoutReservationId),
        matching: find.byType(ListTile),
      );
      await tester.tap(find.descendant(
        of: checkInRow,
        matching: find.byType(PopupMenuButton<String>),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check in guest').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Check in'));
      await tester.pumpAndSettle();

      final checkedIn = await repository.get(
        entityType: 'hotel_reservation',
        entityId: checkoutReservationId,
        hotelId: hotelId,
      );
      expect(checkedIn?['status'], 'checked_in');

      final checkedInRow = find.ancestor(
        of: find.text(checkoutReservationId),
        matching: find.byType(ListTile),
      );
      await tester.tap(find.descendant(
        of: checkedInRow,
        matching: find.byType(PopupMenuButton<String>),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check out guest').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Check out'));
      await tester.pumpAndSettle();

      final checkedOut = await repository.get(
        entityType: 'hotel_reservation',
        entityId: checkoutReservationId,
        hotelId: hotelId,
      );
      expect(checkedOut?['status'], 'checked_out');
      final checkedOutRoom = await repository.get(
        entityType: 'hotel_room',
        entityId: roomId,
        hotelId: hotelId,
      );
      expect(checkedOutRoom?['operational_status'], 'cleaning');
      expect(tester.takeException(), isNull);
    },
  );
}
