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
    expect(stored, startsWith(r'pbkdf2_sha256);
    expect(stored, isNot(contains('1234')));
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
      'audit_logs', where: 'entity_id = ?', whereArgs: [staffId],
    );
    expect(logs.single['action'], 'staff_created');
  });

  test('non-owner cannot create staff and deactivated staff cannot sign in', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier',
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.createStaff(actor: staff, displayName: 'Nope', pin: '1111', role: 'cashier'),
      throwsA(isA<AuthException>()),
    );
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      auth.signIn(displayName: 'Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
  });
}
));
    expect(stored, isNot(contains('1234')));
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
      'audit_logs', where: 'entity_id = ?', whereArgs: [staffId],
    );
    expect(logs.single['action'], 'staff_created');
  });

  test('non-owner cannot create staff and deactivated staff cannot sign in', () async {
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Cashier', pin: '4321', role: 'cashier',
    );
    final staff = await auth.signIn(displayName: 'Cashier', pin: '4321');
    await expectLater(
      auth.createStaff(actor: staff, displayName: 'Nope', pin: '1111', role: 'cashier'),
      throwsA(isA<AuthException>()),
    );
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      auth.signIn(displayName: 'Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
  });
}
