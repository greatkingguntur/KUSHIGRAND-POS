import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/restaurant_profile_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_processor.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';

void main() {
 late AppDatabase database;
 setUpAll(() { sqfliteFfiInit(); databaseFactory=sqfliteFfiInit as dynamic; });
 setUp(() async { database=AppDatabase(databasePath:inMemoryDatabasePath); await database.database; });
 tearDown(() async { await database.close(); });

 test('Web profile event applies to the native profile and tenant workspace', () async {
  const tenant='11111111-1111-4111-8111-111111111111';
  final db=await database.database;
  await db.insert('restaurants',{'id':tenant,'name':'Old','currency_code':'INR','created_at_utc_ms':1,'updated_at_utc_ms':1});
  await SyncInboxRepository(database).receiveCloud(
   sourceDeviceId:'22222222-2222-4222-8222-222222222222',sequenceId:1,
   entityType:'restaurant_profile',entityId:tenant,operation:'upsert',
   payload:{'id':tenant,'restaurant_id':tenant,'display_name':'Cloud Restaurant',
    'business_type':'cafe','currency_code':'INR','tax_mode':'inclusive',
    'gst_treatment':'not_registered','gst_supply_type':'inter_state',
    'enabled_order_types':['pickup'],'enabled_modules':['billing','orders'],
    'phone':'+91 9876543210','email':'ops@example.test','address':'Vijayawada'});
  final result=await SyncInboxProcessor(database).processReceived();
  expect(result.processed,1); expect(result.rejected,0);
  final row=(await db.query('restaurant_profile',where:"id='default'")).single;
  expect(row['restaurant_id'],tenant); expect(row['restaurant_name'],'Cloud Restaurant');
  expect(row['business_type'],'cafe'); expect(row['tax_mode'],'inclusive');
  expect(row['gst_supply_type'],'inter_state'); expect(row['phone'],'+91 9876543210');
  expect(jsonDecode(row['enabled_order_types_json'] as String),['pickup']);
  expect((await db.query('restaurants',where:'id=?',whereArgs:[tenant])).single['name'],'Cloud Restaurant');
 });

 test('profile event with a different tenant identity is rejected', () async {
  const tenant='33333333-3333-4333-8333-333333333333';
  await SyncInboxRepository(database).receiveCloud(
   sourceDeviceId:'44444444-4444-4444-8444-444444444444',sequenceId:2,
   entityType:'restaurant_profile',entityId:tenant,operation:'upsert',
   payload:{'id':'55555555-5555-4555-8555-555555555555','restaurant_id':'55555555-5555-4555-8555-555555555555','display_name':'Wrong tenant'});
  final result=await SyncInboxProcessor(database).processReceived();
  expect(result.rejected,1); expect(await (await database.database).query('restaurant_profile'),isEmpty);
 });

 test('Android profile save writes local profile and tenant-scoped outbox atomically', () async {
  const tenant='66666666-6666-4666-8666-666666666666';
  final db=await database.database;
  await db.insert('restaurants',{'id':tenant,'name':'Old Restaurant','currency_code':'INR','created_at_utc_ms':1,'updated_at_utc_ms':1});
  await db.insert('users',{'id':'owner-1','display_name':'Owner','pin_hash':'unused','role':'owner','is_active':1,'created_at_utc_ms':1,'updated_at_utc_ms':1});
  final actor=AuthSession(const AuthenticatedUser(id:'owner-1',displayName:'Owner',role:'owner',permissions:{}),restaurantId:tenant,restaurantName:'Old Restaurant');
  await RestaurantProfileRepository(database).saveProfile(actor:actor,
   restaurantName:'Updated Restaurant',businessType:'cafe',taxMode:'exclusive',
   gstin:null,gstTreatment:'not_registered',gstSupplyType:'intra_state',
   enabledOrderTypes:{'dine_in','pickup'},enabledModules:{'billing','orders','menu'});
  final profile=(await db.query('restaurant_profile')).single;
  final outbox=(await db.query('sync_queue')).single;
  final payload=jsonDecode(outbox['payload_json'] as String) as Map<String,dynamic>;
  expect(profile['restaurant_id'],tenant); expect(profile['restaurant_name'],'Updated Restaurant');
  expect((await db.query('restaurants',where:'id=?',whereArgs:[tenant])).single['name'],'Updated Restaurant');
  expect(outbox['entity_type'],'restaurant_profile'); expect(outbox['entity_id'],tenant);
  expect(outbox['status'],'pending'); expect(payload['id'],tenant);
  expect(payload['display_name'],'Updated Restaurant');
 });
}
