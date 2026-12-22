import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/hotel_workspace_repository.dart';
import 'package:kushigrand_pos/data/sync_queue_repository.dart';

void main() {
  late AppDatabase database;
  late HotelWorkspaceRepository hotels;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    hotels = HotelWorkspaceRepository(database);
  });

  tearDown(() async => database.close());

  test('persists a hotel entity and atomically queues its outbound event', () async {
    const hotelId = 'hotel-1';
    const roomId = 'room-101';
    await hotels.save(
      entityType: 'hotel_room',
      entityId: roomId,
      hotelId: hotelId,
      payload: {
        'room_number': '101',
        'operational_status': 'available',
        'is_active': true,
      },
    );

    final local = await hotels.get(entityType: 'hotel_room', entityId: roomId, hotelId: hotelId);
    expect(local?['room_number'], '101');
    expect(local?['hotel_id'], hotelId);
    expect(
      await hotels.get(entityType: 'hotel_room', entityId: roomId, hotelId: 'another-hotel'),
      isNull,
      reason: 'A record from another hotel must never be returned by an ID lookup.',
    );

    final db = await database.database;
    final events = await db.query('sync_queue',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['hotel_room', roomId]);
    expect(events, hasLength(1));
    expect(events.single['operation'], 'upsert');
    expect(events.single['status'], 'pending');
    final payload = jsonDecode(events.single['payload_json'] as String);
    expect(payload['id'], roomId);
    expect(payload['hotel_id'], hotelId);

    final claimed = await SyncQueueRepository(database).claimBatch();
    expect(claimed.single['entity_type'], 'hotel_room');
    expect(claimed.single['entity_id'], roomId);
  });

  test('loads tenant-scoped hotel and room snapshots for offline dashboard', () async {
    await hotels.save(
      entityType: 'hotel_property', entityId: 'hotel-a', hotelId: 'hotel-a',
      payload: {'restaurant_id': 'restaurant-a', 'display_name': 'Offline Hotel'},
    );
    await hotels.save(
      entityType: 'hotel_room', entityId: 'room-a1', hotelId: 'hotel-a',
      payload: {'room_number': 'A1', 'operational_status': 'available'},
    );
    await hotels.save(
      entityType: 'hotel_property', entityId: 'hotel-b', hotelId: 'hotel-b',
      payload: {'restaurant_id': 'restaurant-b', 'display_name': 'Other Hotel'},
    );
    final property = await hotels.getPropertyForRestaurant('restaurant-a');
    expect(property?['id'], 'hotel-a');
    expect(property?['display_name'], 'Offline Hotel');
    final rooms = await hotels.listForHotel(entityType: 'hotel_room', hotelId: 'hotel-a');
    expect(rooms, hasLength(1));
    expect(rooms.single['room_number'], 'A1');
    expect(await hotels.getPropertyForRestaurant('restaurant-b'), isNotNull);
    expect(await hotels.getPropertyForRestaurant('unknown'), isNull);
  });

  test('rejects cross-hotel payloads before writing', () async {
    await expectLater(hotels.save(
      entityType: 'hotel_room',
      entityId: 'room-202',
      hotelId: 'hotel-a',
      payload: {'hotel_id': 'hotel-b', 'room_number': '202'},
    ), throwsFormatException);
    final db = await database.database;
    expect(await db.query('hotel_sync_entities'), isEmpty);
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('deactivation creates a durable delete event and local tombstone', () async {
    await hotels.save(
      entityType: 'hotel_room',
      entityId: 'room-303',
      hotelId: 'hotel-a',
      payload: {'room_number': '303', 'is_active': true},
    );
    await hotels.deactivate(
      entityType: 'hotel_room',
      entityId: 'room-303',
      hotelId: 'hotel-a',
    );
    expect(await hotels.get(entityType: 'hotel_room', entityId: 'room-303', hotelId: 'hotel-a'), isNull);
    final db = await database.database;
    final rows = await db.query('sync_queue',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['hotel_room', 'room-303'], orderBy: 'created_at_utc_ms');
    expect(rows, hasLength(2));
    expect(rows.last['operation'], 'delete');
    expect(rows.last['status'], 'pending');
  });

  test('persists complete guest profile fields and reversible archive state', () async {
    const hotelId = 'hotel-guest-a';
    const guestId = 'guest-001';
    await hotels.save(entityType: 'hotel_guest', entityId: guestId, hotelId: hotelId, payload: {
      'full_name': 'Guest Example',
      'phone': '+919876543210',
      'email': 'guest@example.com',
      'address': '12 Main Road',
      'date_of_birth': '1990-05-12',
      'nationality': 'Indian',
      'preferred_language': 'en',
      'company_name': 'Example Ltd',
      'emergency_contact_name': 'Contact Example',
      'emergency_contact_phone': '+919800000000',
      'accessibility_notes': 'Step-free access requested',
      'notes': 'Quiet room preference',
    });
    final archivedAt = DateTime.utc(2026, 12, 23).toIso8601String();
    await hotels.save(entityType: 'hotel_guest', entityId: guestId, hotelId: hotelId, payload: {
      ...(await hotels.get(entityType: 'hotel_guest', entityId: guestId, hotelId: hotelId))!,
      'archived_at': archivedAt,
    });
    final archived = await hotels.get(entityType: 'hotel_guest', entityId: guestId, hotelId: hotelId);
    expect(archived?['nationality'], 'Indian');
    expect(archived?['company_name'], 'Example Ltd');
    expect(archived?['accessibility_notes'], 'Step-free access requested');
    expect(archived?['archived_at'], archivedAt);
    await hotels.save(entityType: 'hotel_guest', entityId: guestId, hotelId: hotelId, payload: {
      ...archived!, 'archived_at': null, 'archived_by': null,
    });
    expect((await hotels.get(entityType: 'hotel_guest', entityId: guestId, hotelId: hotelId))?['archived_at'], isNull);
    final db = await database.database;
    final events = await db.query('sync_queue', where: 'entity_type = ? AND entity_id = ?', whereArgs: ['hotel_guest', guestId]);
    expect(events, hasLength(3), reason: 'Profile create, archive and restore must each be durably queued.');
  });

  test('protects hotel folio financial records from delete events', () async {
    await hotels.save(
      entityType: 'hotel_folio_payment',
      entityId: 'payment-1',
      hotelId: 'hotel-a',
      payload: {'folio_id': 'folio-1', 'amount_paise': 10000},
    );
    await expectLater(hotels.deactivate(
      entityType: 'hotel_folio_payment',
      entityId: 'payment-1',
      hotelId: 'hotel-a',
    ), throwsStateError);
  });
}
