import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/master_change_cursor_repository.dart';

void main() {
  late AppDatabase database;
  late MasterChangeCursorRepository cursors;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    cursors = MasterChangeCursorRepository(database);
  });

  tearDown(() async => database.close());

  test('starts at zero and advances monotonically per master', () async {
    expect(await cursors.read('master-A'), 0);
    await cursors.advance(
      masterDeviceId: 'master-A',
      expectedCurrent: 0,
      nextSequence: 12,
    );
    expect(await cursors.read('master-A'), 12);
    expect(await cursors.read('master-B'), 0);
  });

  test('rejects stale concurrent cursor advancement', () async {
    await cursors.advance(
      masterDeviceId: 'master-A',
      expectedCurrent: 0,
      nextSequence: 5,
    );
    await expectLater(
      cursors.advance(
        masterDeviceId: 'master-A',
        expectedCurrent: 0,
        nextSequence: 9,
      ),
      throwsA(isA<StateError>()),
    );
    expect(await cursors.read('master-A'), 5);
  });

  test('does not allow a cursor to move backwards', () async {
    await cursors.advance(
      masterDeviceId: 'master-A',
      expectedCurrent: 0,
      nextSequence: 5,
    );
    await expectLater(
      cursors.advance(
        masterDeviceId: 'master-A',
        expectedCurrent: 5,
        nextSequence: 4,
      ),
      throwsArgumentError,
    );
    expect(await cursors.read('master-A'), 5);
  });
}
