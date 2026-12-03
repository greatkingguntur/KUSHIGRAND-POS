import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    auth = AuthRepository(database);
  });

  tearDown(() async => database.close());

  test('owner bootstrap is one-time and stores a salted password hash', () async {
    expect(await auth.needsOwnerSetup(), isTrue);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    expect(await auth.needsOwnerSetup(), isFalse);

    final db = await database.database;
    final users = await db.query('users');
    final stored = users.single['pin_hash'] as String;
    final hashParts = stored.split(r'
    await expectLater(
      auth.bootstrapOwner(displayName: 'Another', pin: '5678'),
      throwsA(isA<StateError>()),
    );
  });

  test('valid PIN signs in and invalid PIN is rejected', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final session = await auth.signIn(displayName: 'owner', pin: '1234');
    expect(session.isOwner, isTrue);
    expect(session.can(PosPermission.manageStaff), isTrue);
    await expectLater(
      auth.signIn(displayName: 'Owner', pin: '9999'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can create staff and permission grants are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    expect(staff.user.role, 'cashier');
    expect(staff.can(PosPermission.managePricesAndTax), isTrue);
    final logs = await (await database.database).query(
      'audit_logs',
      where: 'entity_id = ?',
      whereArgs: [staffId],
    );
    expect(logs.single['action'], 'staff_created');
  });

  test('owner can create and sign in a server account', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final serverId = await auth.createStaff(
      actor: owner,
      displayName: 'Server One',
      pin: '5678',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(server.user.id, serverId);
    expect(server.user.role, 'server');
    expect(server.can(PosPermission.takeOrders), isTrue);
    expect(server.can(PosPermission.viewTables), isTrue);
    final stored = await (await database.database).query(
      'users', columns: ['role'], where: 'id = ?', whereArgs: [serverId],
    );
    expect(stored.single['role'], 'cashier');
    final override = await (await database.database).query(
      'staff_role_overrides', where: 'user_id = ?', whereArgs: [serverId],
    );
    expect(override.single['role'], 'server');
  });

  test('cashier role receives billing permissions by default', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Cashier One', pin: '4321', role: 'cashier');
    final cashier = await auth.signIn(displayName: 'Cashier One', pin: '4321');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isFalse);
  });

  test('custom permissions are added to the selected role defaults', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(
      actor: owner,
      displayName: 'Custom Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final cashier = await auth.signIn(displayName: 'Custom Cashier', pin: '4321');
    expect(cashier.user.role, 'cashier');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isTrue);
  });

  test('kitchen role can update kitchen status but server role cannot', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Kitchen One', pin: '4321', role: 'kitchen');
    await auth.createStaff(actor: owner, displayName: 'Server One', pin: '5678', role: 'server');
    final kitchen = await auth.signIn(displayName: 'Kitchen One', pin: '4321');
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(kitchen.can(PosPermission.updateKitchenStatus), isTrue);
    expect(server.can(PosPermission.updateKitchenStatus), isFalse);
  });

  test('owner can update existing staff permissions and changes are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Manager', pin: '4321', role: 'manager');
    await auth.updateStaffPermissions(
      actor: owner,
      userId: staffId,
      permissions: {PosPermission.manageMenu, PosPermission.approveMenuItems},
    );
    final staff = await auth.signIn(displayName: 'Manager', pin: '4321');
    expect(staff.can(PosPermission.manageMenu), isTrue);
    expect(staff.can(PosPermission.approveMenuItems), isTrue);
    expect(staff.can(PosPermission.managePricesAndTax), isFalse);
    final logs = await (await database.database).query('audit_logs',
      where: "entity_id = ? AND action = 'staff_permissions_updated'",
      whereArgs: [staffId]);
    expect(logs, hasLength(1));
  });

  test('staff cannot grant owner-only staff management permission', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    await expectLater(
      auth.updateStaffPermissions(
        actor: owner, userId: staffId, permissions: {PosPermission.manageStaff}),
      throwsArgumentError,
    );
  });

  test('non-owner cannot create staff and deactivated staff cannot sign in', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.createStaff(
        actor: staff,
        displayName: 'Nope',
        pin: '1111',
        role: 'cashier',
      ),
      throwsA(isA<AuthException>()),
    );
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      auth.signIn(displayName: 'Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can delete staff while retaining a deletion audit record', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Temporary Staff',
      pin: '4321',
      role: 'server',
      permissions: {PosPermission.managePricesAndTax},
    );
    await auth.deleteStaff(actor: owner, userId: staffId);
    await expectLater(
      auth.signIn(displayName: 'Temporary Staff', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
    final db = await database.database;
    expect(await db.query('users', where: 'id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('user_permissions', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('staff_role_overrides', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    final audit = await db.query('audit_logs',
      where: "entity_id = ? AND action = 'staff_deleted'",
      whereArgs: [staffId]);
    expect(audit, hasLength(1));
  });

  test('staff deletion is owner-only and cannot delete the owner', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.deleteStaff(actor: staff, userId: staffId),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      auth.deleteStaff(actor: owner, userId: owner.user.id),
      throwsA(isA<StateError>()),
    );
  });
}
);
    expect(hashParts, hasLength(4));
    expect(hashParts[0], 'pbkdf2_sha256');
    expect(hashParts[1], '120000');
    expect(hashParts[2], matches(RegExp(r'^[0-9a-f]{32}
    await expectLater(
      auth.bootstrapOwner(displayName: 'Another', pin: '5678'),
      throwsA(isA<StateError>()),
    );
  });

  test('valid PIN signs in and invalid PIN is rejected', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final session = await auth.signIn(displayName: 'owner', pin: '1234');
    expect(session.isOwner, isTrue);
    expect(session.can(PosPermission.manageStaff), isTrue);
    await expectLater(
      auth.signIn(displayName: 'Owner', pin: '9999'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can create staff and permission grants are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    expect(staff.user.role, 'cashier');
    expect(staff.can(PosPermission.managePricesAndTax), isTrue);
    final logs = await (await database.database).query(
      'audit_logs',
      where: 'entity_id = ?',
      whereArgs: [staffId],
    );
    expect(logs.single['action'], 'staff_created');
  });

  test('owner can create and sign in a server account', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final serverId = await auth.createStaff(
      actor: owner,
      displayName: 'Server One',
      pin: '5678',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(server.user.id, serverId);
    expect(server.user.role, 'server');
    expect(server.can(PosPermission.takeOrders), isTrue);
    expect(server.can(PosPermission.viewTables), isTrue);
    final stored = await (await database.database).query(
      'users', columns: ['role'], where: 'id = ?', whereArgs: [serverId],
    );
    expect(stored.single['role'], 'cashier');
    final override = await (await database.database).query(
      'staff_role_overrides', where: 'user_id = ?', whereArgs: [serverId],
    );
    expect(override.single['role'], 'server');
  });

  test('cashier role receives billing permissions by default', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Cashier One', pin: '4321', role: 'cashier');
    final cashier = await auth.signIn(displayName: 'Cashier One', pin: '4321');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isFalse);
  });

  test('custom permissions are added to the selected role defaults', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(
      actor: owner,
      displayName: 'Custom Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final cashier = await auth.signIn(displayName: 'Custom Cashier', pin: '4321');
    expect(cashier.user.role, 'cashier');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isTrue);
  });

  test('kitchen role can update kitchen status but server role cannot', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Kitchen One', pin: '4321', role: 'kitchen');
    await auth.createStaff(actor: owner, displayName: 'Server One', pin: '5678', role: 'server');
    final kitchen = await auth.signIn(displayName: 'Kitchen One', pin: '4321');
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(kitchen.can(PosPermission.updateKitchenStatus), isTrue);
    expect(server.can(PosPermission.updateKitchenStatus), isFalse);
  });

  test('owner can update existing staff permissions and changes are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Manager', pin: '4321', role: 'manager');
    await auth.updateStaffPermissions(
      actor: owner,
      userId: staffId,
      permissions: {PosPermission.manageMenu, PosPermission.approveMenuItems},
    );
    final staff = await auth.signIn(displayName: 'Manager', pin: '4321');
    expect(staff.can(PosPermission.manageMenu), isTrue);
    expect(staff.can(PosPermission.approveMenuItems), isTrue);
    expect(staff.can(PosPermission.managePricesAndTax), isFalse);
    final logs = await (await database.database).query('audit_logs',
      where: "entity_id = ? AND action = 'staff_permissions_updated'",
      whereArgs: [staffId]);
    expect(logs, hasLength(1));
  });

  test('staff cannot grant owner-only staff management permission', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    await expectLater(
      auth.updateStaffPermissions(
        actor: owner, userId: staffId, permissions: {PosPermission.manageStaff}),
      throwsArgumentError,
    );
  });

  test('non-owner cannot create staff and deactivated staff cannot sign in', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.createStaff(
        actor: staff,
        displayName: 'Nope',
        pin: '1111',
        role: 'cashier',
      ),
      throwsA(isA<AuthException>()),
    );
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      auth.signIn(displayName: 'Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can delete staff while retaining a deletion audit record', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Temporary Staff',
      pin: '4321',
      role: 'server',
      permissions: {PosPermission.managePricesAndTax},
    );
    await auth.deleteStaff(actor: owner, userId: staffId);
    await expectLater(
      auth.signIn(displayName: 'Temporary Staff', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
    final db = await database.database;
    expect(await db.query('users', where: 'id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('user_permissions', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('staff_role_overrides', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    final audit = await db.query('audit_logs',
      where: "entity_id = ? AND action = 'staff_deleted'",
      whereArgs: [staffId]);
    expect(audit, hasLength(1));
  });

  test('staff deletion is owner-only and cannot delete the owner', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.deleteStaff(actor: staff, userId: staffId),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      auth.deleteStaff(actor: owner, userId: owner.user.id),
      throwsA(isA<StateError>()),
    );
  });
}
)));
    expect(hashParts[3], matches(RegExp(r'^[0-9a-f]{64}
    await expectLater(
      auth.bootstrapOwner(displayName: 'Another', pin: '5678'),
      throwsA(isA<StateError>()),
    );
  });

  test('valid PIN signs in and invalid PIN is rejected', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final session = await auth.signIn(displayName: 'owner', pin: '1234');
    expect(session.isOwner, isTrue);
    expect(session.can(PosPermission.manageStaff), isTrue);
    await expectLater(
      auth.signIn(displayName: 'Owner', pin: '9999'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can create staff and permission grants are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    expect(staff.user.role, 'cashier');
    expect(staff.can(PosPermission.managePricesAndTax), isTrue);
    final logs = await (await database.database).query(
      'audit_logs',
      where: 'entity_id = ?',
      whereArgs: [staffId],
    );
    expect(logs.single['action'], 'staff_created');
  });

  test('owner can create and sign in a server account', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final serverId = await auth.createStaff(
      actor: owner,
      displayName: 'Server One',
      pin: '5678',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(server.user.id, serverId);
    expect(server.user.role, 'server');
    expect(server.can(PosPermission.takeOrders), isTrue);
    expect(server.can(PosPermission.viewTables), isTrue);
    final stored = await (await database.database).query(
      'users', columns: ['role'], where: 'id = ?', whereArgs: [serverId],
    );
    expect(stored.single['role'], 'cashier');
    final override = await (await database.database).query(
      'staff_role_overrides', where: 'user_id = ?', whereArgs: [serverId],
    );
    expect(override.single['role'], 'server');
  });

  test('cashier role receives billing permissions by default', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Cashier One', pin: '4321', role: 'cashier');
    final cashier = await auth.signIn(displayName: 'Cashier One', pin: '4321');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isFalse);
  });

  test('custom permissions are added to the selected role defaults', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(
      actor: owner,
      displayName: 'Custom Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final cashier = await auth.signIn(displayName: 'Custom Cashier', pin: '4321');
    expect(cashier.user.role, 'cashier');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isTrue);
  });

  test('kitchen role can update kitchen status but server role cannot', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Kitchen One', pin: '4321', role: 'kitchen');
    await auth.createStaff(actor: owner, displayName: 'Server One', pin: '5678', role: 'server');
    final kitchen = await auth.signIn(displayName: 'Kitchen One', pin: '4321');
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(kitchen.can(PosPermission.updateKitchenStatus), isTrue);
    expect(server.can(PosPermission.updateKitchenStatus), isFalse);
  });

  test('owner can update existing staff permissions and changes are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Manager', pin: '4321', role: 'manager');
    await auth.updateStaffPermissions(
      actor: owner,
      userId: staffId,
      permissions: {PosPermission.manageMenu, PosPermission.approveMenuItems},
    );
    final staff = await auth.signIn(displayName: 'Manager', pin: '4321');
    expect(staff.can(PosPermission.manageMenu), isTrue);
    expect(staff.can(PosPermission.approveMenuItems), isTrue);
    expect(staff.can(PosPermission.managePricesAndTax), isFalse);
    final logs = await (await database.database).query('audit_logs',
      where: "entity_id = ? AND action = 'staff_permissions_updated'",
      whereArgs: [staffId]);
    expect(logs, hasLength(1));
  });

  test('staff cannot grant owner-only staff management permission', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    await expectLater(
      auth.updateStaffPermissions(
        actor: owner, userId: staffId, permissions: {PosPermission.manageStaff}),
      throwsArgumentError,
    );
  });

  test('non-owner cannot create staff and deactivated staff cannot sign in', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.createStaff(
        actor: staff,
        displayName: 'Nope',
        pin: '1111',
        role: 'cashier',
      ),
      throwsA(isA<AuthException>()),
    );
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      auth.signIn(displayName: 'Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can delete staff while retaining a deletion audit record', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Temporary Staff',
      pin: '4321',
      role: 'server',
      permissions: {PosPermission.managePricesAndTax},
    );
    await auth.deleteStaff(actor: owner, userId: staffId);
    await expectLater(
      auth.signIn(displayName: 'Temporary Staff', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
    final db = await database.database;
    expect(await db.query('users', where: 'id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('user_permissions', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('staff_role_overrides', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    final audit = await db.query('audit_logs',
      where: "entity_id = ? AND action = 'staff_deleted'",
      whereArgs: [staffId]);
    expect(audit, hasLength(1));
  });

  test('staff deletion is owner-only and cannot delete the owner', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.deleteStaff(actor: staff, userId: staffId),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      auth.deleteStaff(actor: owner, userId: owner.user.id),
      throwsA(isA<StateError>()),
    );
  });
}
)));
    expect(hashParts, isNot(contains('1234')));
    await expectLater(
      auth.bootstrapOwner(displayName: 'Another', pin: '5678'),
      throwsA(isA<StateError>()),
    );
  });

  test('valid PIN signs in and invalid PIN is rejected', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final session = await auth.signIn(displayName: 'owner', pin: '1234');
    expect(session.isOwner, isTrue);
    expect(session.can(PosPermission.manageStaff), isTrue);
    await expectLater(
      auth.signIn(displayName: 'Owner', pin: '9999'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can create staff and permission grants are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    expect(staff.user.role, 'cashier');
    expect(staff.can(PosPermission.managePricesAndTax), isTrue);
    final logs = await (await database.database).query(
      'audit_logs',
      where: 'entity_id = ?',
      whereArgs: [staffId],
    );
    expect(logs.single['action'], 'staff_created');
  });

  test('owner can create and sign in a server account', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final serverId = await auth.createStaff(
      actor: owner,
      displayName: 'Server One',
      pin: '5678',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(server.user.id, serverId);
    expect(server.user.role, 'server');
    expect(server.can(PosPermission.takeOrders), isTrue);
    expect(server.can(PosPermission.viewTables), isTrue);
    final stored = await (await database.database).query(
      'users', columns: ['role'], where: 'id = ?', whereArgs: [serverId],
    );
    expect(stored.single['role'], 'cashier');
    final override = await (await database.database).query(
      'staff_role_overrides', where: 'user_id = ?', whereArgs: [serverId],
    );
    expect(override.single['role'], 'server');
  });

  test('cashier role receives billing permissions by default', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Cashier One', pin: '4321', role: 'cashier');
    final cashier = await auth.signIn(displayName: 'Cashier One', pin: '4321');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isFalse);
  });

  test('custom permissions are added to the selected role defaults', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(
      actor: owner,
      displayName: 'Custom Cashier',
      pin: '4321',
      role: 'cashier',
      permissions: {PosPermission.managePricesAndTax},
    );
    final cashier = await auth.signIn(displayName: 'Custom Cashier', pin: '4321');
    expect(cashier.user.role, 'cashier');
    expect(cashier.can(PosPermission.collectPayments), isTrue);
    expect(cashier.can(PosPermission.viewBillAmounts), isTrue);
    expect(cashier.can(PosPermission.completeOrders), isTrue);
    expect(cashier.can(PosPermission.managePricesAndTax), isTrue);
  });

  test('kitchen role can update kitchen status but server role cannot', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await auth.createStaff(actor: owner, displayName: 'Kitchen One', pin: '4321', role: 'kitchen');
    await auth.createStaff(actor: owner, displayName: 'Server One', pin: '5678', role: 'server');
    final kitchen = await auth.signIn(displayName: 'Kitchen One', pin: '4321');
    final server = await auth.signIn(displayName: 'Server One', pin: '5678');
    expect(kitchen.can(PosPermission.updateKitchenStatus), isTrue);
    expect(server.can(PosPermission.updateKitchenStatus), isFalse);
  });

  test('owner can update existing staff permissions and changes are audited', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Manager', pin: '4321', role: 'manager');
    await auth.updateStaffPermissions(
      actor: owner,
      userId: staffId,
      permissions: {PosPermission.manageMenu, PosPermission.approveMenuItems},
    );
    final staff = await auth.signIn(displayName: 'Manager', pin: '4321');
    expect(staff.can(PosPermission.manageMenu), isTrue);
    expect(staff.can(PosPermission.approveMenuItems), isTrue);
    expect(staff.can(PosPermission.managePricesAndTax), isFalse);
    final logs = await (await database.database).query('audit_logs',
      where: "entity_id = ? AND action = 'staff_permissions_updated'",
      whereArgs: [staffId]);
    expect(logs, hasLength(1));
  });

  test('staff cannot grant owner-only staff management permission', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    await expectLater(
      auth.updateStaffPermissions(
        actor: owner, userId: staffId, permissions: {PosPermission.manageStaff}),
      throwsArgumentError,
    );
  });

  test('non-owner cannot create staff and deactivated staff cannot sign in', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '4321',
      role: 'cashier',
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.createStaff(
        actor: staff,
        displayName: 'Nope',
        pin: '1111',
        role: 'cashier',
      ),
      throwsA(isA<AuthException>()),
    );
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      auth.signIn(displayName: 'Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
  });

  test('owner can delete staff while retaining a deletion audit record', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner,
      displayName: 'Temporary Staff',
      pin: '4321',
      role: 'server',
      permissions: {PosPermission.managePricesAndTax},
    );
    await auth.deleteStaff(actor: owner, userId: staffId);
    await expectLater(
      auth.signIn(displayName: 'Temporary Staff', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
    final db = await database.database;
    expect(await db.query('users', where: 'id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('user_permissions', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    expect(await db.query('staff_role_overrides', where: 'user_id = ?', whereArgs: [staffId]), isEmpty);
    final audit = await db.query('audit_logs',
      where: "entity_id = ? AND action = 'staff_deleted'",
      whereArgs: [staffId]);
    expect(audit, hasLength(1));
  });

  test('staff deletion is owner-only and cannot delete the owner', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier');
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.deleteStaff(actor: staff, userId: staffId),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      auth.deleteStaff(actor: owner, userId: owner.user.id),
      throwsA(isA<StateError>()),
    );
  });
}
