import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Owns the device-local POS database.
///
/// Keep one instance per app process. All monetary values are stored as
/// integer paise, never floating-point rupees.
class AppDatabase {
  AppDatabase._({String? databasePath}) : _databasePath = databasePath;

  AppDatabase({String? databasePath}) : _databasePath = databasePath;

  static final AppDatabase instance = AppDatabase._();

  static const int schemaVersion = 34;
  static const String databaseFileName = 'kushigrand_pos.db';

  final String? _databasePath;
  Future<Database>? _databaseFuture;
  String _file = databaseFileName;
  String get backupFolder => _file == databaseFileName ? 'backups' : 'backups_$_file';

  Future<void> useWorkspace(String? restaurantId) async {
    if (restaurantId != null && !RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(restaurantId)) {
      throw ArgumentError('Invalid restaurant identifier');
    }
    final file = restaurantId == null ? databaseFileName : 'pos_$restaurantId.db';
    if (_file == file) return;
    await close();
    _file = file;
  }

  Future<Database> get database => _databaseFuture ??= _open();

  Future<Database> _open() async {
    final path = _databasePath ??
        p.join(await getDatabasesPath(), _file);

    return openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: _createSchema,
      onUpgrade: _upgradeSchema,
    );
  }

  Future<void> _createSchema(Database db, int version) async {
    // Each statement is awaited. sqflite executes onCreate in a transaction.
    for (final statement in _schemaStatements) {
      await db.execute(statement);
    }
    await _createAdvancedKitchenSchema(db, includeItemColumns: true);
    await _createStaffRoleOverrides(db);
    await _createRestaurantProfileSchema(db);
    await _upgradeRestaurantProfileSyncSchema(db);
    await _upgradeGstConfigurationSchema(db);
    await _createDiningTableManagementSchema(db);
    await _upgradeDiningTableOperationsSchema(db);
    await _upgradeReservationTableAssignmentsSchema(db);
    await _createCloudSyncSchema(db);
    await _createSyncVersionConflictSchema(db);
    await _upgradeCloudSyncOperationsSchema(db);
    await _createHotelSyncSchema(db);
    await _createPaymentRefundSchema(db);
    await _ensureMenuImageColumn(db);
    await _createKioskSchema(db);
    await _createKioskOrderingSchema(db);
    await _createKioskOperationsSchema(db);
    await _createHotelRoomServiceOutboxSchema(db);
  }

  Future<void> _upgradeSchema(Database db, int oldVersion, int newVersion) async {
    // Additive migrations preserve existing restaurant data.
    if (oldVersion < 17) {
      await _createRestaurantProfileSchema(db);
    }
    if (oldVersion < 16) {
      await _createStaffRoleOverrides(db);
    }
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE menu_items ADD COLUMN source_page INTEGER');
      await db.execute('ALTER TABLE menu_items ADD COLUMN needs_review INTEGER NOT NULL DEFAULT 0 CHECK (needs_review IN (0, 1))');
    }
    if (oldVersion < 8) {
      await db.execute('ALTER TABLE devices ADD COLUMN pairing_token_hash TEXT');
    }
    if (oldVersion < 9) {
      await db.execute('ALTER TABLE order_items ADD COLUMN sku_snapshot TEXT');
    }
    if (oldVersion < 10) {
      await _createPurchaseSchema(db);
    }
    if (oldVersion < 11) {
      await _createRecipeSchema(db);
    }
    if (oldVersion < 12) {
      await db.execute("ALTER TABLE orders ADD COLUMN service_charge_paise INTEGER NOT NULL DEFAULT 0 CHECK (service_charge_paise >= 0)");
      await _createAdvancedBillingSchema(db);
      await db.execute("ALTER TABLE payments ADD COLUMN bill_id TEXT REFERENCES split_bills(id) ON DELETE RESTRICT");
    }
    if (oldVersion < 13) {
      await _createMenuCustomizationSchema(db);
    }
    if (oldVersion < 14) {
      await _createAdvancedKitchenSchema(db);
    }
    if (oldVersion < 7) {
      await db.execute('''CREATE TABLE sync_inbox (
        id TEXT PRIMARY KEY,
        source_device_id TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        operation TEXT NOT NULL CHECK (operation IN ('upsert', 'delete', 'command')),
        payload_json TEXT NOT NULL,
        idempotency_key TEXT NOT NULL UNIQUE,
        status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'processed', 'rejected')),
        received_at_utc_ms INTEGER NOT NULL,
        processed_at_utc_ms INTEGER,
        last_error TEXT
      )''');
      await db.execute('CREATE INDEX idx_sync_inbox_status ON sync_inbox(status, received_at_utc_ms)');
    }
    if (oldVersion < 6) {
      await db.execute('ALTER TABLE menu_items ADD COLUMN inventory_enabled INTEGER NOT NULL DEFAULT 0 CHECK (inventory_enabled IN (0, 1))');
      await db.execute('ALTER TABLE menu_items ADD COLUMN stock_quantity_milli INTEGER NOT NULL DEFAULT 0 CHECK (stock_quantity_milli >= 0)');
      await db.execute('ALTER TABLE menu_items ADD COLUMN low_stock_threshold_milli INTEGER NOT NULL DEFAULT 0 CHECK (low_stock_threshold_milli >= 0)');
      await db.execute('''CREATE TABLE stock_movements (
        id TEXT PRIMARY KEY, menu_item_id TEXT NOT NULL,
        movement_type TEXT NOT NULL CHECK (movement_type IN ('opening', 'restock', 'adjustment', 'sale', 'sale_void')),
        quantity_delta_milli INTEGER NOT NULL CHECK (quantity_delta_milli != 0),
        stock_after_milli INTEGER NOT NULL CHECK (stock_after_milli >= 0),
        reference_id TEXT, idempotency_key TEXT NOT NULL UNIQUE,
        reason TEXT NOT NULL, actor_user_id TEXT,
        created_at_utc_ms INTEGER NOT NULL,
        FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE RESTRICT,
        FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
      )''');
      await db.execute('CREATE INDEX idx_stock_movements_item ON stock_movements(menu_item_id, created_at_utc_ms)');
    }
    if (oldVersion < 5) {
      await db.execute('''CREATE TABLE refunds (
        id TEXT PRIMARY KEY, payment_id TEXT NOT NULL UNIQUE, order_id TEXT NOT NULL,
        amount_paise INTEGER NOT NULL CHECK (amount_paise > 0), reason TEXT NOT NULL,
        idempotency_key TEXT NOT NULL UNIQUE, created_by_user_id TEXT,
        created_at_utc_ms INTEGER NOT NULL,
        FOREIGN KEY (payment_id) REFERENCES payments(id) ON DELETE RESTRICT,
        FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT,
        FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
      )''');
      await db.execute('CREATE INDEX idx_refunds_order ON refunds(order_id, created_at_utc_ms)');
    }
    if (oldVersion < 4) {
      await db.execute('''CREATE TABLE checkout_attempts (
        id TEXT PRIMARY KEY CHECK (id = 'active'),
        payload_json TEXT NOT NULL,
        created_at_utc_ms INTEGER NOT NULL,
        updated_at_utc_ms INTEGER NOT NULL
      )''');
    }
    if (oldVersion < 3) {
      await db.execute('''CREATE TABLE user_permissions (
        user_id TEXT NOT NULL,
        permission TEXT NOT NULL,
        granted INTEGER NOT NULL DEFAULT 0 CHECK (granted IN (0, 1)),
        updated_at_utc_ms INTEGER NOT NULL,
        PRIMARY KEY (user_id, permission),
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      )''');
      await db.execute('CREATE INDEX idx_user_permissions_user ON user_permissions(user_id)');
    }
    if (oldVersion < 18) {
      await _createDiningTableManagementSchema(db);
    }
    if (oldVersion < 19) {
      await _upgradeDiningTableOperationsSchema(db);
    }
    if (oldVersion < 20) {
      await _upgradeGstConfigurationSchema(db);
    }
    if (oldVersion < 21) {
      await _upgradeReservationTableAssignmentsSchema(db);
    }
    if (oldVersion < 22) {
      await _upgradeCloudSyncSchema(db);
    }
    if (oldVersion < 23) {
      await _upgradeCloudSyncOperationsSchema(db);
    }
    if (oldVersion < 24) {
      // Some historical upgrade fixtures/databases contain only the tables
      // relevant to that migration. Add the provider column only when the
      // payments table is present; full production databases retain it.
      final paymentsTable = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'payments'",
      );
      if (paymentsTable.isNotEmpty) {
        final columns = await db.rawQuery('PRAGMA table_info(payments)');
        if (!columns.any((column) => column['name'] == 'payment_provider')) {
          await db.execute("ALTER TABLE payments ADD COLUMN payment_provider TEXT NOT NULL DEFAULT 'manual' CHECK (payment_provider IN ('manual', 'razorpay'))");
        }
      }
    }
    if (oldVersion < 25) {
      final paymentsTable = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'payments'",
      );
      if (paymentsTable.isNotEmpty) {
        final columns = await db.rawQuery('PRAGMA table_info(payments)');
        if (!columns.any((column) => column['name'] == 'provider_intent_id')) {
          await db.execute('ALTER TABLE payments ADD COLUMN provider_intent_id TEXT');
        }
        await _createPaymentRefundSchema(db);
      }
    }

    if (oldVersion < 26) {
      // Older database versions may not have created modifier tables yet.
      // Only rebuild the optional index when its table is present.
      final modifierTables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'menu_modifier_groups'",
      );
      if (modifierTables.isNotEmpty) {
        await db.execute('DROP INDEX IF EXISTS idx_modifier_groups_name_type');
        await db.execute('''CREATE INDEX IF NOT EXISTS idx_modifier_groups_name_type
          ON menu_modifier_groups(name COLLATE NOCASE, modifier_type)''');
      }
    }
    if (oldVersion < 27) {
      await _ensureMenuImageColumn(db);
    }
    if (oldVersion < 30) {
      await _createSyncVersionConflictSchema(db);
    }
    if (oldVersion < 31) {
      await _createHotelSyncSchema(db);
    }
    if (oldVersion < 32) {
      await _upgradeRestaurantProfileSyncSchema(db);
    }
    await _createKioskSchema(db);
    await _createKioskOrderingSchema(db);
    await _createKioskOperationsSchema(db);
    if (oldVersion < 33) await _createHotelRoomServiceOutboxSchema(db);
    if (oldVersion < 34) await _upgradeHotelRoomServiceRetrySchema(db);
  }

  Future<void> _createHotelRoomServiceOutboxSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS hotel_room_service_outbox (
      idempotency_key TEXT PRIMARY KEY,
      hotel_id TEXT NOT NULL,
      restaurant_id TEXT NOT NULL,
      reservation_id TEXT NOT NULL,
      request_json TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','failed','submitted')),
      attempt_count INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
      next_retry_at_utc_ms INTEGER,
      is_permanent_failure INTEGER NOT NULL DEFAULT 0 CHECK (is_permanent_failure IN (0,1)),
      server_order_id TEXT,
      last_error TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_hotel_room_service_outbox_status ON hotel_room_service_outbox(status, created_at_utc_ms)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_hotel_room_service_outbox_retry ON hotel_room_service_outbox(status, is_permanent_failure, next_retry_at_utc_ms)');
  }

  Future<void> _upgradeHotelRoomServiceRetrySchema(Database db) async {
    final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'hotel_room_service_outbox'");
    if (tables.isEmpty) return;
    final columns = await db.rawQuery('PRAGMA table_info(hotel_room_service_outbox)');
    final names = columns.map((row) => row['name']).toSet();
    if (!names.contains('next_retry_at_utc_ms')) await db.execute('ALTER TABLE hotel_room_service_outbox ADD COLUMN next_retry_at_utc_ms INTEGER');
    if (!names.contains('is_permanent_failure')) await db.execute('ALTER TABLE hotel_room_service_outbox ADD COLUMN is_permanent_failure INTEGER NOT NULL DEFAULT 0 CHECK (is_permanent_failure IN (0,1))');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_hotel_room_service_outbox_retry ON hotel_room_service_outbox(status, is_permanent_failure, next_retry_at_utc_ms)');
  }

  Future<void> _ensureMenuImageColumn(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(menu_items)');
    if (columns.isNotEmpty && !columns.any((column) => column['name'] == 'image_url')) {
      await db.execute('ALTER TABLE menu_items ADD COLUMN image_url TEXT');
    }
  }

  /// Per-terminal kiosk preferences. These settings do not grant access to
  /// staff workspaces and are stored locally on the assigned kiosk device.
  Future<void> _createKioskSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS kiosk_settings (
      id TEXT PRIMARY KEY CHECK (id = 'default'),
      restaurant_id TEXT,
      outlet_label TEXT NOT NULL DEFAULT 'Restaurant',
      is_enabled INTEGER NOT NULL DEFAULT 1 CHECK (is_enabled IN (0, 1)),
      updated_at_utc_ms INTEGER NOT NULL
    )''');
  }


  /// Outlet/day token sequence and kiosk metadata. Token allocation and order
  /// assignment happen in one database transaction; the unique index is the
  /// final guard against duplicate tokens on concurrent terminals.
  Future<void> _createKioskOrderingSchema(Database db) async {
    final orderColumns = await db.rawQuery('PRAGMA table_info(orders)');
    final orderNames = orderColumns.map((row) => row['name'] as String).toSet();
    if (orderNames.isNotEmpty) {
      if (!orderNames.contains('kiosk_token')) await db.execute('ALTER TABLE orders ADD COLUMN kiosk_token INTEGER');
      if (!orderNames.contains('kiosk_outlet_id')) await db.execute('ALTER TABLE orders ADD COLUMN kiosk_outlet_id TEXT');
      if (!orderNames.contains('kiosk_business_day')) await db.execute('ALTER TABLE orders ADD COLUMN kiosk_business_day TEXT');
      if (!orderNames.contains('source_channel')) await db.execute("ALTER TABLE orders ADD COLUMN source_channel TEXT NOT NULL DEFAULT 'pos'");
      if (!orderNames.contains('kiosk_payment_preference')) await db.execute('ALTER TABLE orders ADD COLUMN kiosk_payment_preference TEXT');
      await db.execute("""CREATE UNIQUE INDEX IF NOT EXISTS idx_orders_kiosk_token_unique
        ON orders(kiosk_outlet_id, kiosk_business_day, kiosk_token)
        WHERE kiosk_token IS NOT NULL""");
      if (orderNames.contains('order_number')) {
        await db.execute("""CREATE UNIQUE INDEX IF NOT EXISTS idx_kiosk_order_number_unique
          ON orders(order_number) WHERE source_channel = 'kiosk'""");
      }
    }
    final settingColumns = await db.rawQuery('PRAGMA table_info(kiosk_settings)');
    final settingNames = settingColumns.map((row) => row['name'] as String).toSet();
    if (settingNames.isNotEmpty && !settingNames.contains('outlet_id')) {
      await db.execute("ALTER TABLE kiosk_settings ADD COLUMN outlet_id TEXT NOT NULL DEFAULT 'default'");
    }
    if (settingNames.isNotEmpty && !settingNames.contains('token_reset_hour')) {
      await db.execute('ALTER TABLE kiosk_settings ADD COLUMN token_reset_hour INTEGER NOT NULL DEFAULT 0');
    }
    if (settingNames.isNotEmpty && !settingNames.contains('token_reset_minute')) {
      await db.execute('ALTER TABLE kiosk_settings ADD COLUMN token_reset_minute INTEGER NOT NULL DEFAULT 0');
    }
    await db.execute('''CREATE TABLE IF NOT EXISTS kiosk_checkout_attempts (
      id TEXT PRIMARY KEY CHECK (id = 'active'),
      payload_json TEXT NOT NULL,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS kiosk_token_sequences (
      outlet_id TEXT NOT NULL,
      business_day TEXT NOT NULL,
      last_token INTEGER NOT NULL DEFAULT 0 CHECK (last_token >= 0),
      updated_at_utc_ms INTEGER NOT NULL,
      PRIMARY KEY (outlet_id, business_day)
    )''');
  }

  /// Kiosk operational controls and an append-only local audit stream.
  Future<void> _createKioskOperationsSchema(Database db) async {
    final settings = await db.rawQuery('PRAGMA table_info(kiosk_settings)');
    final names = settings.map((row) => row['name'] as String).toSet();
    if (names.isNotEmpty && !names.contains('maintenance_mode')) {
      await db.execute("ALTER TABLE kiosk_settings ADD COLUMN maintenance_mode INTEGER NOT NULL DEFAULT 0 CHECK (maintenance_mode IN (0, 1))");
    }
    if (names.isNotEmpty && !names.contains('terminal_id')) {
      await db.execute('ALTER TABLE kiosk_settings ADD COLUMN terminal_id TEXT');
    }
    await db.execute('''CREATE TABLE IF NOT EXISTS kiosk_operational_events (
      id TEXT PRIMARY KEY,
      event_type TEXT NOT NULL CHECK (event_type IN
        ('session_started','session_cleared','session_abandoned','checkout_failed',
         'checkout_completed','maintenance_enabled','maintenance_disabled','kiosk_enabled','kiosk_disabled')),
      details_json TEXT NOT NULL DEFAULT '{}',
      actor_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_kiosk_events_type_time ON kiosk_operational_events(event_type, created_at_utc_ms)');
  }

  Future<void> _createPaymentRefundSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS payment_refund_records (
      id TEXT PRIMARY KEY,
      payment_id TEXT NOT NULL,
      order_id TEXT NOT NULL,
      provider_refund_id TEXT UNIQUE,
      amount_paise INTEGER NOT NULL CHECK (amount_paise > 0),
      reason TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE,
      status TEXT NOT NULL CHECK (status IN ('pending', 'processed', 'failed')),
      created_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (payment_id) REFERENCES payments(id) ON DELETE RESTRICT,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT,
      FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('''CREATE INDEX IF NOT EXISTS idx_payment_refunds_order
      ON payment_refund_records(order_id, created_at_utc_ms)''');
  }

  /// Expands the durable inbox envelope to retain cloud command events.
  /// The processor still rejects unsupported commands explicitly, but storing
  /// them prevents one event from permanently blocking the ordered cloud feed.
  Future<void> _upgradeCloudSyncOperationsSchema(Database db) async {
    final definitions = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'sync_inbox'",
    );
    if (definitions.isEmpty) return;
    final sql = definitions.single['sql'] as String? ?? '';
    if (sql.contains("'command'")) return;

    await db.execute('''CREATE TABLE sync_inbox_v23 (
      id TEXT PRIMARY KEY,
      source_device_id TEXT NOT NULL,
      source_kind TEXT NOT NULL DEFAULT 'lan' CHECK (source_kind IN ('lan', 'cloud')),
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      operation TEXT NOT NULL CHECK (operation IN ('upsert', 'delete', 'command')),
      payload_json TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE,
      status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'processed', 'rejected')),
      received_at_utc_ms INTEGER NOT NULL,
      processed_at_utc_ms INTEGER,
      last_error TEXT
    )''');
    await db.execute('''INSERT INTO sync_inbox_v23 (
      id, source_device_id, source_kind, entity_type, entity_id, operation,
      payload_json, idempotency_key, status, received_at_utc_ms,
      processed_at_utc_ms, last_error
    ) SELECT id, source_device_id, source_kind, entity_type, entity_id, operation,
      payload_json, idempotency_key, status, received_at_utc_ms,
      processed_at_utc_ms, last_error FROM sync_inbox''');
    await db.execute('DROP TABLE sync_inbox');
    await db.execute('ALTER TABLE sync_inbox_v23 RENAME TO sync_inbox');
    await db.execute('''CREATE INDEX IF NOT EXISTS idx_sync_inbox_status
      ON sync_inbox(status, received_at_utc_ms)''');
  }

  Future<void> _upgradeCloudSyncSchema(Database db) async {
    final inboxTables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sync_inbox'",
    );
    if (inboxTables.isEmpty) {
      await db.execute('''CREATE TABLE sync_inbox (
        id TEXT PRIMARY KEY,
        source_device_id TEXT NOT NULL,
        source_kind TEXT NOT NULL DEFAULT 'lan' CHECK (source_kind IN ('lan', 'cloud')),
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        operation TEXT NOT NULL CHECK (operation IN ('upsert', 'delete', 'command')),
        payload_json TEXT NOT NULL,
        idempotency_key TEXT NOT NULL UNIQUE,
        status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'processed', 'rejected')),
        received_at_utc_ms INTEGER NOT NULL,
        processed_at_utc_ms INTEGER,
        last_error TEXT
      )''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_sync_inbox_status ON sync_inbox(status, received_at_utc_ms)',
      );
    } else {
      final columns = await db.rawQuery('PRAGMA table_info(sync_inbox)');
      if (!columns.any((column) => column['name'] == 'source_kind')) {
        await db.execute(
          "ALTER TABLE sync_inbox ADD COLUMN source_kind TEXT NOT NULL DEFAULT 'lan' CHECK (source_kind IN ('lan', 'cloud'))",
        );
      }
    }
    await _createCloudSyncSchema(db);
  }

  /// Adds PR2 hotel inbox storage and remote feed sequence tracking.
  /// This is additive for existing installations and preserves pending receipts.
  Future<void> _createHotelSyncSchema(Database db) async {
    final inbox = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sync_inbox'",
    );
    if (inbox.isNotEmpty) {
      final columns = await db.rawQuery('PRAGMA table_info(sync_inbox)');
      if (!columns.any((column) => column['name'] == 'remote_version')) {
        await db.execute(
          'ALTER TABLE sync_inbox ADD COLUMN remote_version INTEGER CHECK (remote_version IS NULL OR remote_version >= 0)',
        );
      }
    }
    await db.execute('''CREATE TABLE IF NOT EXISTS hotel_sync_entities (
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      hotel_id TEXT,
      payload_json TEXT NOT NULL,
      is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0,1)),
      updated_at_utc_ms INTEGER NOT NULL,
      PRIMARY KEY (entity_type, entity_id)
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_hotel_sync_entities_hotel ON hotel_sync_entities(hotel_id, entity_type, is_deleted)');
    await db.execute('''CREATE TABLE IF NOT EXISTS sync_local_version_events (
      event_id TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      local_version INTEGER NOT NULL CHECK (local_version > 0),
      created_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_local_version_entity ON sync_local_version_events(entity_type, entity_id, local_version)');
  }
  /// Durable per-entity version and conflict records used by sync reconciliation.
  /// These ledgers never overwrite business rows; conflict resolution is explicit.
  Future<void> _createSyncVersionConflictSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS sync_entity_versions (
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      local_version INTEGER NOT NULL DEFAULT 0 CHECK (local_version >= 0),
      remote_version INTEGER NOT NULL DEFAULT 0 CHECK (remote_version >= 0),
      last_event_id TEXT,
      updated_at_utc_ms INTEGER NOT NULL,
      PRIMARY KEY (entity_type, entity_id)
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS sync_entity_conflicts (
      id TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      local_version INTEGER NOT NULL CHECK (local_version >= 0),
      remote_version INTEGER NOT NULL CHECK (remote_version >= 0),
      local_payload_json TEXT NOT NULL,
      remote_payload_json TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','resolved_local','resolved_remote','rejected')),
      resolution_note TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      resolved_at_utc_ms INTEGER
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_conflicts_status ON sync_entity_conflicts(status, created_at_utc_ms)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_conflicts_entity ON sync_entity_conflicts(entity_type, entity_id, status)');
  }

  Future<void> _createCloudSyncSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS cloud_sync_cursors (
      restaurant_id TEXT NOT NULL,
      device_id TEXT NOT NULL,
      sequence_id INTEGER NOT NULL DEFAULT 0 CHECK (sequence_id >= 0),
      updated_at_utc_ms INTEGER NOT NULL,
      PRIMARY KEY (restaurant_id, device_id)
    )''');
  }




  /// Additive table operations schema. Existing tables and active orders are
  /// retained; default section and operational status are backfilled safely.
  Future<void> _createDiningTableManagementSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS dining_table_sections (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      sort_order INTEGER NOT NULL DEFAULT 0,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    final tableExists = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'dining_tables'");
    if (tableExists.isEmpty) return;
    await db.execute('''CREATE TABLE IF NOT EXISTS dining_table_reservations (
      id TEXT PRIMARY KEY,
      guest_name TEXT NOT NULL,
      guest_phone TEXT,
      party_size INTEGER NOT NULL CHECK (party_size BETWEEN 1 AND 50),
      reservation_at_utc_ms INTEGER NOT NULL,
      duration_minutes INTEGER NOT NULL DEFAULT 90 CHECK (duration_minutes BETWEEN 15 AND 720),
      status TEXT NOT NULL DEFAULT 'booked'
        CHECK (status IN ('booked','seated','completed','cancelled','no_show')),
      table_id TEXT,
      notes TEXT,
      idempotency_key TEXT NOT NULL UNIQUE,
      created_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (table_id) REFERENCES dining_tables(id) ON DELETE SET NULL,
      FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_table_reservations_time ON dining_table_reservations(status, reservation_at_utc_ms)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_table_reservations_table ON dining_table_reservations(table_id, status)');
    final columns = await db.rawQuery('PRAGMA table_info(dining_tables)');
    final names = columns.map((row) => row['name'] as String).toSet();
    if (!names.contains('section_id')) {
      await db.execute('ALTER TABLE dining_tables ADD COLUMN section_id TEXT REFERENCES dining_table_sections(id) ON DELETE SET NULL');
    }
    if (!names.contains('operational_status')) {
      await db.execute("ALTER TABLE dining_tables ADD COLUMN operational_status TEXT NOT NULL DEFAULT 'ready' CHECK (operational_status IN ('ready','cleaning','blocked'))");
    }
    if (!names.contains('shape')) {
      await db.execute("ALTER TABLE dining_tables ADD COLUMN shape TEXT NOT NULL DEFAULT 'rectangle' CHECK (shape IN ('rectangle','round','square'))");
    }
    if (!names.contains('position_x')) {
      await db.execute('ALTER TABLE dining_tables ADD COLUMN position_x REAL NOT NULL DEFAULT 0');
    }
    if (!names.contains('position_y')) {
      await db.execute('ALTER TABLE dining_tables ADD COLUMN position_y REAL NOT NULL DEFAULT 0');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.insert('dining_table_sections', {
      'id': 'default-main-floor', 'name': 'Main Floor', 'sort_order': 0,
      'is_active': 1, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// Stores every table assigned to a reservation while keeping table_id as
  /// the legacy primary-table field for older clients and reports.
  Future<void> _upgradeReservationTableAssignmentsSchema(Database db) async {
    final exists = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'dining_table_reservations'");
    if (exists.isEmpty) return;
    final columns = await db.rawQuery('PRAGMA table_info(dining_table_reservations)');
    final names = columns.map((row) => row['name'] as String).toSet();
    if (!names.contains('table_ids_json')) {
      await db.execute("ALTER TABLE dining_table_reservations ADD COLUMN table_ids_json TEXT NOT NULL DEFAULT '[]'");
      // Avoid SQLite JSON1 here: some Android system SQLite builds do not
      // include that optional extension. Encode legacy assignments in Dart.
      final legacyReservations = await db.query(
        'dining_table_reservations',
        columns: ['id', 'table_id'],
        where: "table_id IS NOT NULL AND table_ids_json = '[]'",
      );
      for (final reservation in legacyReservations) {
        await db.update(
          'dining_table_reservations',
          {'table_ids_json': jsonEncode([reservation['table_id']])},
          where: 'id = ?',
          whereArgs: [reservation['id']],
        );
      }
    }
  }

  /// Adds server assignment and table-group metadata without rewriting existing rows.
  Future<void> _upgradeDiningTableOperationsSchema(Database db) async {
    final tableExists = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'dining_tables'");
    if (tableExists.isEmpty) return;
    final columns = await db.rawQuery('PRAGMA table_info(dining_tables)');
    final names = columns.map((row) => row['name'] as String).toSet();
    if (!names.contains('assigned_server_user_id')) {
      await db.execute('ALTER TABLE dining_tables ADD COLUMN assigned_server_user_id TEXT REFERENCES users(id) ON DELETE SET NULL');
    }
    if (!names.contains('merge_group_id')) {
      await db.execute('ALTER TABLE dining_tables ADD COLUMN merge_group_id TEXT');
    }
    await db.execute('''CREATE TABLE IF NOT EXISTS dining_table_groups (
      id TEXT PRIMARY KEY,
      primary_table_id TEXT NOT NULL,
      name TEXT,
      created_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (primary_table_id) REFERENCES dining_tables(id) ON DELETE CASCADE,
      FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_dining_tables_merge_group ON dining_tables(merge_group_id)');
  }

  Future<void> _createRestaurantProfileSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS restaurant_profile (
      id TEXT PRIMARY KEY CHECK (id = 'default'),
      restaurant_id TEXT,
      restaurant_name TEXT NOT NULL,
      phone TEXT,
      email TEXT,
      address TEXT,
      business_type TEXT NOT NULL CHECK (business_type IN
        ('full_service', 'quick_service', 'cafe', 'bakery_sweets', 'cloud_kitchen', 'catering', 'other')),
      currency_code TEXT NOT NULL DEFAULT 'INR',
      tax_mode TEXT NOT NULL DEFAULT 'exclusive' CHECK (tax_mode IN ('inclusive', 'exclusive')),
      gstin TEXT,
      enabled_order_types_json TEXT NOT NULL DEFAULT '["dine_in","pickup","delivery"]',
      enabled_modules_json TEXT NOT NULL DEFAULT '["billing","menu","orders","kitchen","tables","inventory","reports"]',
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
  }

  Future<void> _upgradeRestaurantProfileSyncSchema(Database db) async {
    final rows = await db.rawQuery("PRAGMA table_info(restaurant_profile)");
    if (rows.isEmpty) return;
    final names = rows.map((row) => row['name'] as String).toSet();
    if (!names.contains('restaurant_id')) await db.execute('ALTER TABLE restaurant_profile ADD COLUMN restaurant_id TEXT');
    if (!names.contains('phone')) await db.execute('ALTER TABLE restaurant_profile ADD COLUMN phone TEXT');
    if (!names.contains('email')) await db.execute('ALTER TABLE restaurant_profile ADD COLUMN email TEXT');
    if (!names.contains('address')) await db.execute('ALTER TABLE restaurant_profile ADD COLUMN address TEXT');
  }

  Future<void> _upgradeGstConfigurationSchema(Database db) async {
    final profileColumns = await db.rawQuery('PRAGMA table_info(restaurant_profile)');
    final profileNames = profileColumns.map((row) => row['name'] as String).toSet();
    if (!profileNames.contains('gst_treatment')) {
      await db.execute("ALTER TABLE restaurant_profile ADD COLUMN gst_treatment TEXT NOT NULL DEFAULT 'not_registered' CHECK (gst_treatment IN ('not_registered','restaurant_5','specified_premises_18','exempt'))");
    }
    if (!profileNames.contains('gst_supply_type')) {
      await db.execute("ALTER TABLE restaurant_profile ADD COLUMN gst_supply_type TEXT NOT NULL DEFAULT 'intra_state' CHECK (gst_supply_type IN ('intra_state','inter_state'))");
    }
    final orderColumns = await db.rawQuery('PRAGMA table_info(orders)');
    final orderNames = orderColumns.map((row) => row['name'] as String).toSet();
    if (!orderNames.contains('cgst_paise')) await db.execute('ALTER TABLE orders ADD COLUMN cgst_paise INTEGER NOT NULL DEFAULT 0');
    if (!orderNames.contains('sgst_paise')) await db.execute('ALTER TABLE orders ADD COLUMN sgst_paise INTEGER NOT NULL DEFAULT 0');
    if (!orderNames.contains('igst_paise')) await db.execute('ALTER TABLE orders ADD COLUMN igst_paise INTEGER NOT NULL DEFAULT 0');
    if (!orderNames.contains('gst_rate_basis_points')) await db.execute('ALTER TABLE orders ADD COLUMN gst_rate_basis_points INTEGER NOT NULL DEFAULT 0');
    if (!orderNames.contains('gst_treatment')) await db.execute("ALTER TABLE orders ADD COLUMN gst_treatment TEXT NOT NULL DEFAULT 'not_registered'");
    if (!orderNames.contains('gst_tax_mode')) await db.execute("ALTER TABLE orders ADD COLUMN gst_tax_mode TEXT NOT NULL DEFAULT 'exclusive'");
  }

  /// Additive schema for station routing, item timing and immutable kitchen
  /// change events. Existing KOT rows remain valid and are assigned to the
  /// default station by repository migration logic.
  Future<void> _createStaffRoleOverrides(Database db) async {
    // The legacy users.role CHECK constraint predates the Server role.
    // Keep its compatible stored value and persist the actual role separately.
    await db.execute('''CREATE TABLE IF NOT EXISTS staff_role_overrides (
      user_id TEXT PRIMARY KEY,
      role TEXT NOT NULL CHECK (role IN ('server')),
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    )''');
  }

  Future<void> _createAdvancedKitchenSchema(Database db,
      {bool includeItemColumns = false}) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS kitchen_stations (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      printer_id TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS menu_item_kitchen_stations (
      menu_item_id TEXT PRIMARY KEY,
      station_id TEXT NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE CASCADE,
      FOREIGN KEY (station_id) REFERENCES kitchen_stations(id) ON DELETE RESTRICT
    )''');
    // Older installations always have these tables. Keep the migration
    // resilient to legacy/minimal databases that predate the KOT workflow.
    await db.execute('''CREATE TABLE IF NOT EXISTS kot_tickets (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      ticket_number TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'preparing', 'ready', 'served', 'cancelled')),
      kitchen_note TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE CASCADE
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS kot_items (
      id TEXT PRIMARY KEY,
      kot_ticket_id TEXT NOT NULL,
      order_item_id TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      status TEXT NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'preparing', 'ready', 'served', 'cancelled')),
      FOREIGN KEY (kot_ticket_id) REFERENCES kot_tickets(id) ON DELETE CASCADE,
      FOREIGN KEY (order_item_id) REFERENCES order_items(id) ON DELETE RESTRICT
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS kot_ticket_events (
      id TEXT PRIMARY KEY,
      kot_ticket_id TEXT NOT NULL,
      kot_item_id TEXT,
      event_type TEXT NOT NULL CHECK (event_type IN
        ('fired', 'item_started', 'item_ready', 'item_served',
         'item_cancelled', 'item_modified', 'ticket_cancelled')),
      reason TEXT,
      payload_json TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE,
      actor_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (kot_ticket_id) REFERENCES kot_tickets(id) ON DELETE CASCADE,
      FOREIGN KEY (kot_item_id) REFERENCES kot_items(id) ON DELETE SET NULL,
      FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_kot_events_ticket ON kot_ticket_events(kot_ticket_id, created_at_utc_ms)');
    if (includeItemColumns) {
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN station_id TEXT REFERENCES kitchen_stations(id) ON DELETE RESTRICT');
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN fired_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN completed_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN prep_target_minutes INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN started_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN ready_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN served_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN updated_at_utc_ms INTEGER');
    } else {
      // Upgrade from schema 13; additive ALTERs preserve existing kitchen work.
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN station_id TEXT REFERENCES kitchen_stations(id) ON DELETE RESTRICT');
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN fired_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN completed_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_tickets ADD COLUMN prep_target_minutes INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN started_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN ready_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN served_at_utc_ms INTEGER');
      await db.execute('ALTER TABLE kot_items ADD COLUMN updated_at_utc_ms INTEGER');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.insert('kitchen_stations', {
      'id': 'default-kitchen', 'name': 'Main Kitchen', 'is_active': 1,
      'sort_order': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.rawUpdate(
      "UPDATE kot_tickets SET station_id = 'default-kitchen' WHERE station_id IS NULL");
    await db.rawInsert('''
      INSERT OR IGNORE INTO menu_item_kitchen_stations
        (menu_item_id, station_id, updated_at_utc_ms)
      SELECT id, 'default-kitchen', ? FROM menu_items
    ''', [now]);
    await db.execute('CREATE INDEX IF NOT EXISTS idx_kot_station_status ON kot_tickets(station_id, status, created_at_utc_ms)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_kot_item_status ON kot_items(status, kot_ticket_id)');
  }

  Future<void> _createAdvancedBillingSchema(Database db) async {
    await db.execute('''CREATE TABLE split_bills (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      bill_number TEXT NOT NULL,
      total_paise INTEGER NOT NULL CHECK (total_paise >= 0),
      discount_paise INTEGER NOT NULL DEFAULT 0 CHECK (discount_paise >= 0),
      tax_adjustment_paise INTEGER NOT NULL DEFAULT 0 CHECK (tax_adjustment_paise >= 0),
      service_charge_paise INTEGER NOT NULL DEFAULT 0 CHECK (service_charge_paise >= 0),
      status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'paid', 'void')),
      idempotency_key TEXT NOT NULL UNIQUE,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT
    )''');
    await db.execute('CREATE INDEX idx_split_bills_order ON split_bills(order_id, created_at_utc_ms)');
    await db.execute('''CREATE TABLE split_bill_items (
      id TEXT PRIMARY KEY,
      split_bill_id TEXT NOT NULL,
      order_item_id TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      line_total_paise INTEGER NOT NULL CHECK (line_total_paise >= 0),
      UNIQUE(split_bill_id, order_item_id),
      FOREIGN KEY (split_bill_id) REFERENCES split_bills(id) ON DELETE CASCADE,
      FOREIGN KEY (order_item_id) REFERENCES order_items(id) ON DELETE RESTRICT
    )''');
    await db.execute('CREATE INDEX idx_split_bill_items_bill ON split_bill_items(split_bill_id)');
    await db.execute('''CREATE TABLE receipt_prints (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      bill_id TEXT,
      format TEXT NOT NULL CHECK (format IN ('pdf', 'thermal')),
      idempotency_key TEXT NOT NULL UNIQUE,
      printed_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT,
      FOREIGN KEY (bill_id) REFERENCES split_bills(id) ON DELETE RESTRICT,
      FOREIGN KEY (printed_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE INDEX idx_receipt_prints_order ON receipt_prints(order_id, created_at_utc_ms)');

  }

  Future<void> _createMenuCustomizationSchema(Database db) async {
    await db.execute('''CREATE TABLE menu_modifier_groups (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE,
      modifier_type TEXT NOT NULL CHECK (modifier_type IN ('variant', 'addon')),
      selection_min INTEGER NOT NULL DEFAULT 0 CHECK (selection_min >= 0),
      selection_max INTEGER NOT NULL DEFAULT 1 CHECK (selection_max >= selection_min AND selection_max <= 50),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('CREATE INDEX idx_modifier_groups_name_type ON menu_modifier_groups(name COLLATE NOCASE, modifier_type)');
    await db.execute('''CREATE TABLE menu_modifier_options (
      id TEXT PRIMARY KEY,
      group_id TEXT NOT NULL,
      name TEXT NOT NULL COLLATE NOCASE,
      price_delta_paise INTEGER NOT NULL DEFAULT 0 CHECK (price_delta_paise >= 0),
      is_available INTEGER NOT NULL DEFAULT 1 CHECK (is_available IN (0, 1)),
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      UNIQUE(group_id, name),
      FOREIGN KEY (group_id) REFERENCES menu_modifier_groups(id) ON DELETE RESTRICT
    )''');
    await db.execute('CREATE INDEX idx_modifier_options_group ON menu_modifier_options(group_id, is_available, sort_order)');
    await db.execute('''CREATE TABLE menu_item_modifier_groups (
      menu_item_id TEXT NOT NULL,
      group_id TEXT NOT NULL,
      sort_order INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(menu_item_id, group_id),
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE CASCADE,
      FOREIGN KEY (group_id) REFERENCES menu_modifier_groups(id) ON DELETE RESTRICT
    )''');
    await db.execute('CREATE INDEX idx_item_modifier_groups_group ON menu_item_modifier_groups(group_id, menu_item_id)');
    await db.execute('''CREATE TABLE order_item_modifiers (
      id TEXT PRIMARY KEY,
      order_item_id TEXT NOT NULL,
      source_option_id TEXT,
      group_name_snapshot TEXT NOT NULL,
      option_name_snapshot TEXT NOT NULL,
      modifier_type TEXT NOT NULL CHECK (modifier_type IN ('variant', 'addon')),
      unit_price_delta_paise INTEGER NOT NULL CHECK (unit_price_delta_paise >= 0),
      quantity_milli INTEGER NOT NULL DEFAULT 1000 CHECK (quantity_milli > 0),
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_item_id) REFERENCES order_items(id) ON DELETE CASCADE
    )''');
    await db.execute('CREATE INDEX idx_order_item_modifiers_item ON order_item_modifiers(order_item_id)');
  }

  Future<void> _createRecipeSchema(Database db) async {
    await db.execute('''CREATE TABLE ingredients (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE,
      unit_code TEXT NOT NULL CHECK (unit_code IN ('g', 'ml', 'each')),
      stock_quantity_milli INTEGER NOT NULL DEFAULT 0 CHECK (stock_quantity_milli >= 0),
      low_stock_threshold_milli INTEGER NOT NULL DEFAULT 0 CHECK (low_stock_threshold_milli >= 0),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('CREATE UNIQUE INDEX idx_ingredients_name ON ingredients(name COLLATE NOCASE)');
    await db.execute('''CREATE TABLE recipe_components (
      id TEXT PRIMARY KEY,
      menu_item_id TEXT NOT NULL,
      ingredient_id TEXT NOT NULL,
      quantity_per_menu_unit_milli INTEGER NOT NULL CHECK (quantity_per_menu_unit_milli > 0),
      UNIQUE(menu_item_id, ingredient_id),
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE CASCADE,
      FOREIGN KEY (ingredient_id) REFERENCES ingredients(id) ON DELETE RESTRICT
    )''');
    await db.execute('CREATE INDEX idx_recipe_components_menu ON recipe_components(menu_item_id)');
    await db.execute('''CREATE TABLE ingredient_movements (
      id TEXT PRIMARY KEY,
      ingredient_id TEXT NOT NULL,
      movement_type TEXT NOT NULL CHECK (movement_type IN ('opening', 'restock', 'adjustment', 'recipe_sale', 'recipe_sale_void')),
      quantity_delta_milli INTEGER NOT NULL CHECK (quantity_delta_milli != 0),
      stock_after_milli INTEGER NOT NULL CHECK (stock_after_milli >= 0),
      reference_id TEXT,
      idempotency_key TEXT NOT NULL UNIQUE,
      reason TEXT NOT NULL,
      actor_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (ingredient_id) REFERENCES ingredients(id) ON DELETE RESTRICT,
      FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE INDEX idx_ingredient_movements_ingredient ON ingredient_movements(ingredient_id, created_at_utc_ms)');
  }

  Future<void> _createPurchaseSchema(Database db) async {
    await db.execute('''CREATE TABLE suppliers (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE,
      phone TEXT,
      email TEXT,
      gstin TEXT,
      address TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )''');
    await db.execute('CREATE UNIQUE INDEX idx_suppliers_name ON suppliers(name COLLATE NOCASE)');
    await db.execute('''CREATE TABLE purchases (
      id TEXT PRIMARY KEY,
      supplier_id TEXT NOT NULL,
      invoice_number TEXT NOT NULL,
      total_cost_paise INTEGER NOT NULL CHECK (total_cost_paise >= 0),
      idempotency_key TEXT NOT NULL UNIQUE,
      received_by_user_id TEXT,
      received_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (supplier_id) REFERENCES suppliers(id) ON DELETE RESTRICT,
      FOREIGN KEY (received_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )''');
    await db.execute('CREATE UNIQUE INDEX idx_purchases_supplier_invoice ON purchases(supplier_id, invoice_number COLLATE NOCASE)');
    await db.execute('''CREATE TABLE purchase_items (
      id TEXT PRIMARY KEY,
      purchase_id TEXT NOT NULL,
      menu_item_id TEXT NOT NULL,
      sku_snapshot TEXT,
      item_name_snapshot TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      unit_cost_paise INTEGER NOT NULL CHECK (unit_cost_paise >= 0),
      line_total_paise INTEGER NOT NULL CHECK (line_total_paise >= 0),
      FOREIGN KEY (purchase_id) REFERENCES purchases(id) ON DELETE CASCADE,
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE RESTRICT
    )''');
    await db.execute('CREATE INDEX idx_purchase_items_purchase ON purchase_items(purchase_id)');
    await db.execute('CREATE INDEX idx_purchases_received ON purchases(received_at_utc_ms DESC)');
  }

  /// Closes this instance. Primarily useful for tests and controlled shutdown.
  Future<void> close() async {
    final future = _databaseFuture;
    _databaseFuture = null;
    if (future != null) {
      final db = await future;
      if (db.isOpen) await db.close();
    }
  }

  static const List<String> _schemaStatements = [
    '''
    CREATE TABLE restaurants (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      legal_name TEXT,
      phone TEXT,
      email TEXT,
      address TEXT,
      gstin TEXT,
      currency_code TEXT NOT NULL DEFAULT 'INR',
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE devices (
      id TEXT PRIMARY KEY,
      device_name TEXT NOT NULL,
      device_role TEXT NOT NULL CHECK (device_role IN ('master', 'terminal')),
      pairing_token_hash TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      last_seen_utc_ms INTEGER,
      created_at_utc_ms INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE users (
      id TEXT PRIMARY KEY,
      display_name TEXT NOT NULL,
      pin_hash TEXT,
      role TEXT NOT NULL CHECK (role IN ('owner', 'manager', 'cashier', 'kitchen')),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE user_permissions (
      user_id TEXT NOT NULL,
      permission TEXT NOT NULL,
      granted INTEGER NOT NULL DEFAULT 0 CHECK (granted IN (0, 1)),
      updated_at_utc_ms INTEGER NOT NULL,
      PRIMARY KEY (user_id, permission),
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    )
    ''',
    '''
    CREATE TABLE categories (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      sort_order INTEGER NOT NULL DEFAULT 0,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE menu_items (
      id TEXT PRIMARY KEY,
      category_id TEXT,
      name TEXT NOT NULL,
      description TEXT,
      sku TEXT,
      price_paise INTEGER NOT NULL CHECK (price_paise >= 0),
      tax_rate_basis_points INTEGER NOT NULL DEFAULT 0
        CHECK (tax_rate_basis_points BETWEEN 0 AND 10000),
      is_vegetarian INTEGER NOT NULL DEFAULT 0 CHECK (is_vegetarian IN (0, 1)),
      is_available INTEGER NOT NULL DEFAULT 1 CHECK (is_available IN (0, 1)),
      sort_order INTEGER NOT NULL DEFAULT 0,
      source_page INTEGER,
      needs_review INTEGER NOT NULL DEFAULT 0 CHECK (needs_review IN (0, 1)),\n      inventory_enabled INTEGER NOT NULL DEFAULT 0 CHECK (inventory_enabled IN (0, 1)),\n      stock_quantity_milli INTEGER NOT NULL DEFAULT 0 CHECK (stock_quantity_milli >= 0),\n      low_stock_threshold_milli INTEGER NOT NULL DEFAULT 0 CHECK (low_stock_threshold_milli >= 0),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (category_id) REFERENCES categories(id) ON DELETE SET NULL
    )
    ''',
    '''
    CREATE TABLE stock_movements (
      id TEXT PRIMARY KEY, menu_item_id TEXT NOT NULL,
      movement_type TEXT NOT NULL CHECK (movement_type IN ('opening', 'restock', 'adjustment', 'sale', 'sale_void')),
      quantity_delta_milli INTEGER NOT NULL CHECK (quantity_delta_milli != 0),
      stock_after_milli INTEGER NOT NULL CHECK (stock_after_milli >= 0),
      reference_id TEXT, idempotency_key TEXT NOT NULL UNIQUE,
      reason TEXT NOT NULL, actor_user_id TEXT, created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE RESTRICT,
      FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    'CREATE INDEX idx_stock_movements_item ON stock_movements(menu_item_id, created_at_utc_ms)',
    '''
    CREATE TABLE dining_tables (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL UNIQUE,
      capacity INTEGER NOT NULL DEFAULT 2 CHECK (capacity > 0),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      sort_order INTEGER NOT NULL DEFAULT 0
    )
    ''',
    '''
    CREATE TABLE orders (
      id TEXT PRIMARY KEY,
      order_number TEXT NOT NULL,
      order_type TEXT NOT NULL CHECK (order_type IN ('dine_in', 'takeaway', 'delivery')),
      table_id TEXT,
      customer_name TEXT,
      customer_phone TEXT,
      status TEXT NOT NULL DEFAULT 'draft'
        CHECK (status IN ('draft', 'placed', 'preparing', 'ready', 'served', 'completed', 'cancelled')),
      payment_status TEXT NOT NULL DEFAULT 'unpaid'
        CHECK (payment_status IN ('unpaid', 'partial', 'paid', 'refunded')),
      subtotal_paise INTEGER NOT NULL DEFAULT 0 CHECK (subtotal_paise >= 0),
      discount_paise INTEGER NOT NULL DEFAULT 0 CHECK (discount_paise >= 0),
      service_charge_paise INTEGER NOT NULL DEFAULT 0 CHECK (service_charge_paise >= 0),
      tax_paise INTEGER NOT NULL DEFAULT 0 CHECK (tax_paise >= 0),
      total_paise INTEGER NOT NULL DEFAULT 0 CHECK (total_paise >= 0),
      notes TEXT,
      idempotency_key TEXT NOT NULL UNIQUE,
      device_id TEXT NOT NULL,
      created_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      synced_at_utc_ms INTEGER,
      FOREIGN KEY (table_id) REFERENCES dining_tables(id) ON DELETE SET NULL,
      FOREIGN KEY (device_id) REFERENCES devices(id),
      FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    '''
    CREATE TABLE order_items (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      menu_item_id TEXT,
      sku_snapshot TEXT,
      item_name_snapshot TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      unit_price_paise INTEGER NOT NULL CHECK (unit_price_paise >= 0),
      tax_rate_basis_points INTEGER NOT NULL DEFAULT 0
        CHECK (tax_rate_basis_points BETWEEN 0 AND 10000),
      discount_paise INTEGER NOT NULL DEFAULT 0 CHECK (discount_paise >= 0),
      line_total_paise INTEGER NOT NULL CHECK (line_total_paise >= 0),
      notes TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE CASCADE,
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE SET NULL
    )
    ''',
    '''
    CREATE TABLE payments (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      payment_method TEXT NOT NULL
        CHECK (payment_method IN ('cash', 'upi', 'card', 'other')),
      payment_provider TEXT NOT NULL DEFAULT 'manual'
        CHECK (payment_provider IN ('manual', 'razorpay')),
      provider_intent_id TEXT,
      amount_paise INTEGER NOT NULL CHECK (amount_paise > 0),
      reference_number TEXT,
      status TEXT NOT NULL DEFAULT 'captured'
        CHECK (status IN ('pending', 'captured', 'failed', 'refunded')),
      idempotency_key TEXT NOT NULL UNIQUE,
      device_id TEXT NOT NULL,
      created_at_utc_ms INTEGER NOT NULL,
      bill_id TEXT,
      FOREIGN KEY (bill_id) REFERENCES split_bills(id) ON DELETE RESTRICT,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT,
      FOREIGN KEY (device_id) REFERENCES devices(id)
    )
    ''',
    '''
    CREATE TABLE split_bills (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      bill_number TEXT NOT NULL,
      total_paise INTEGER NOT NULL CHECK (total_paise >= 0),
      discount_paise INTEGER NOT NULL DEFAULT 0 CHECK (discount_paise >= 0),
      tax_adjustment_paise INTEGER NOT NULL DEFAULT 0 CHECK (tax_adjustment_paise >= 0),
      service_charge_paise INTEGER NOT NULL DEFAULT 0 CHECK (service_charge_paise >= 0),
      status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'paid', 'void')),
      idempotency_key TEXT NOT NULL UNIQUE,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT
    )
    ''',
    'CREATE INDEX idx_split_bills_order ON split_bills(order_id, created_at_utc_ms)',
    '''
    CREATE TABLE split_bill_items (
      id TEXT PRIMARY KEY,
      split_bill_id TEXT NOT NULL,
      order_item_id TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      line_total_paise INTEGER NOT NULL CHECK (line_total_paise >= 0),
      UNIQUE(split_bill_id, order_item_id),
      FOREIGN KEY (split_bill_id) REFERENCES split_bills(id) ON DELETE CASCADE,
      FOREIGN KEY (order_item_id) REFERENCES order_items(id) ON DELETE RESTRICT
    )
    ''',
    'CREATE INDEX idx_split_bill_items_bill ON split_bill_items(split_bill_id)',
    '''
    CREATE TABLE receipt_prints (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      bill_id TEXT,
      format TEXT NOT NULL CHECK (format IN ('pdf', 'thermal')),
      idempotency_key TEXT NOT NULL UNIQUE,
      printed_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT,
      FOREIGN KEY (bill_id) REFERENCES split_bills(id) ON DELETE RESTRICT,
      FOREIGN KEY (printed_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    'CREATE INDEX idx_receipt_prints_order ON receipt_prints(order_id, created_at_utc_ms)',

    '''
    CREATE TABLE refunds (
      id TEXT PRIMARY KEY, payment_id TEXT NOT NULL UNIQUE, order_id TEXT NOT NULL,
      amount_paise INTEGER NOT NULL CHECK (amount_paise > 0), reason TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE, created_by_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (payment_id) REFERENCES payments(id) ON DELETE RESTRICT,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE RESTRICT,
      FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    '''
    CREATE TABLE kot_tickets (
      id TEXT PRIMARY KEY,
      order_id TEXT NOT NULL,
      ticket_number TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'preparing', 'ready', 'served', 'cancelled')),
      kitchen_note TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE CASCADE
    )
    ''',
    '''
    CREATE TABLE kot_items (
      id TEXT PRIMARY KEY,
      kot_ticket_id TEXT NOT NULL,
      order_item_id TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      status TEXT NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'preparing', 'ready', 'served', 'cancelled')),
      FOREIGN KEY (kot_ticket_id) REFERENCES kot_tickets(id) ON DELETE CASCADE,
      FOREIGN KEY (order_item_id) REFERENCES order_items(id) ON DELETE RESTRICT
    )
    ''',
    '''
    CREATE TABLE sync_inbox (
      id TEXT PRIMARY KEY,
      source_kind TEXT NOT NULL DEFAULT 'lan' CHECK (source_kind IN ('lan', 'cloud')),
      source_device_id TEXT NOT NULL,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      operation TEXT NOT NULL CHECK (operation IN ('upsert', 'delete')),
      payload_json TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE,
      status TEXT NOT NULL DEFAULT 'received'
        CHECK (status IN ('received', 'processed', 'rejected')),
      received_at_utc_ms INTEGER NOT NULL,
      processed_at_utc_ms INTEGER,
      last_error TEXT
    )
    ''',
    'CREATE INDEX idx_sync_inbox_status ON sync_inbox(status, received_at_utc_ms)',
    '''
    CREATE TABLE sync_queue (
      id TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      operation TEXT NOT NULL CHECK (operation IN ('upsert', 'delete')),
      payload_json TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'in_progress', 'synced', 'failed')),
      attempt_count INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
      next_attempt_utc_ms INTEGER,
      last_error TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE checkout_attempts (
      id TEXT PRIMARY KEY CHECK (id = 'active'),
      payload_json TEXT NOT NULL,
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',

    '''
    CREATE TABLE suppliers (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      phone TEXT,
      email TEXT,
      gstin TEXT,
      address TEXT,
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',
    '''
    CREATE TABLE purchases (
      id TEXT PRIMARY KEY,
      supplier_id TEXT NOT NULL,
      invoice_number TEXT NOT NULL,
      total_cost_paise INTEGER NOT NULL CHECK (total_cost_paise >= 0),
      idempotency_key TEXT NOT NULL UNIQUE,
      received_by_user_id TEXT,
      received_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (supplier_id) REFERENCES suppliers(id) ON DELETE RESTRICT,
      FOREIGN KEY (received_by_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    'CREATE UNIQUE INDEX idx_purchases_supplier_invoice ON purchases(supplier_id, invoice_number COLLATE NOCASE)',
    '''
    CREATE TABLE purchase_items (
      id TEXT PRIMARY KEY,
      purchase_id TEXT NOT NULL,
      menu_item_id TEXT NOT NULL,
      sku_snapshot TEXT,
      item_name_snapshot TEXT NOT NULL,
      quantity_milli INTEGER NOT NULL CHECK (quantity_milli > 0),
      unit_cost_paise INTEGER NOT NULL CHECK (unit_cost_paise >= 0),
      line_total_paise INTEGER NOT NULL CHECK (line_total_paise >= 0),
      FOREIGN KEY (purchase_id) REFERENCES purchases(id) ON DELETE CASCADE,
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE RESTRICT
    )
    ''',
    'CREATE INDEX idx_purchase_items_purchase ON purchase_items(purchase_id)',
    '''
    CREATE TABLE ingredients (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL COLLATE NOCASE,
      unit_code TEXT NOT NULL CHECK (unit_code IN ('g', 'ml', 'each')),
      stock_quantity_milli INTEGER NOT NULL DEFAULT 0 CHECK (stock_quantity_milli >= 0),
      low_stock_threshold_milli INTEGER NOT NULL DEFAULT 0 CHECK (low_stock_threshold_milli >= 0),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL
    )
    ''',
    'CREATE UNIQUE INDEX idx_ingredients_name ON ingredients(name COLLATE NOCASE)',
    '''
    CREATE TABLE recipe_components (
      id TEXT PRIMARY KEY,
      menu_item_id TEXT NOT NULL,
      ingredient_id TEXT NOT NULL,
      quantity_per_menu_unit_milli INTEGER NOT NULL CHECK (quantity_per_menu_unit_milli > 0),
      UNIQUE(menu_item_id, ingredient_id),
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE CASCADE,
      FOREIGN KEY (ingredient_id) REFERENCES ingredients(id) ON DELETE RESTRICT
    )
    ''',
    'CREATE INDEX idx_recipe_components_menu ON recipe_components(menu_item_id)',
    '''
    CREATE TABLE ingredient_movements (
      id TEXT PRIMARY KEY,
      ingredient_id TEXT NOT NULL,
      movement_type TEXT NOT NULL CHECK (movement_type IN ('opening', 'restock', 'adjustment', 'recipe_sale', 'recipe_sale_void')),
      quantity_delta_milli INTEGER NOT NULL CHECK (quantity_delta_milli != 0),
      stock_after_milli INTEGER NOT NULL CHECK (stock_after_milli >= 0),
      reference_id TEXT,
      idempotency_key TEXT NOT NULL UNIQUE,
      reason TEXT NOT NULL,
      actor_user_id TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (ingredient_id) REFERENCES ingredients(id) ON DELETE RESTRICT,
      FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    'CREATE INDEX idx_ingredient_movements_ingredient ON ingredient_movements(ingredient_id, created_at_utc_ms)',

    'CREATE INDEX idx_purchases_received ON purchases(received_at_utc_ms DESC)',
    '''
    CREATE TABLE audit_logs (
      id TEXT PRIMARY KEY,
      actor_user_id TEXT,
      action TEXT NOT NULL,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      details_json TEXT,
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (actor_user_id) REFERENCES users(id) ON DELETE SET NULL
    )
    ''',
    'CREATE INDEX idx_menu_items_category ON menu_items(category_id, is_available, sort_order)',
    'CREATE INDEX idx_orders_created ON orders(created_at_utc_ms)',
    'CREATE INDEX idx_orders_status ON orders(status, payment_status)',
    'CREATE INDEX idx_order_items_order ON order_items(order_id)',
    '''CREATE TABLE menu_modifier_groups (
      id TEXT PRIMARY KEY, name TEXT NOT NULL COLLATE NOCASE,
      modifier_type TEXT NOT NULL CHECK (modifier_type IN ('variant', 'addon')),
      selection_min INTEGER NOT NULL DEFAULT 0 CHECK (selection_min >= 0),
      selection_max INTEGER NOT NULL DEFAULT 1 CHECK (selection_max >= selection_min AND selection_max <= 50),
      is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
      created_at_utc_ms INTEGER NOT NULL, updated_at_utc_ms INTEGER NOT NULL
    )''',
    'CREATE INDEX idx_modifier_groups_name_type ON menu_modifier_groups(name COLLATE NOCASE, modifier_type)',
    '''CREATE TABLE menu_modifier_options (
      id TEXT PRIMARY KEY, group_id TEXT NOT NULL, name TEXT NOT NULL COLLATE NOCASE,
      price_delta_paise INTEGER NOT NULL DEFAULT 0 CHECK (price_delta_paise >= 0),
      is_available INTEGER NOT NULL DEFAULT 1 CHECK (is_available IN (0, 1)),
      sort_order INTEGER NOT NULL DEFAULT 0, created_at_utc_ms INTEGER NOT NULL,
      updated_at_utc_ms INTEGER NOT NULL, UNIQUE(group_id, name),
      FOREIGN KEY (group_id) REFERENCES menu_modifier_groups(id) ON DELETE RESTRICT
    )''',
    'CREATE INDEX idx_modifier_options_group ON menu_modifier_options(group_id, is_available, sort_order)',
    '''CREATE TABLE menu_item_modifier_groups (
      menu_item_id TEXT NOT NULL, group_id TEXT NOT NULL, sort_order INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(menu_item_id, group_id),
      FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE CASCADE,
      FOREIGN KEY (group_id) REFERENCES menu_modifier_groups(id) ON DELETE RESTRICT
    )''',
    'CREATE INDEX idx_item_modifier_groups_group ON menu_item_modifier_groups(group_id, menu_item_id)',
    '''CREATE TABLE order_item_modifiers (
      id TEXT PRIMARY KEY, order_item_id TEXT NOT NULL, source_option_id TEXT,
      group_name_snapshot TEXT NOT NULL, option_name_snapshot TEXT NOT NULL,
      modifier_type TEXT NOT NULL CHECK (modifier_type IN ('variant', 'addon')),
      unit_price_delta_paise INTEGER NOT NULL CHECK (unit_price_delta_paise >= 0),
      quantity_milli INTEGER NOT NULL DEFAULT 1000 CHECK (quantity_milli > 0),
      created_at_utc_ms INTEGER NOT NULL,
      FOREIGN KEY (order_item_id) REFERENCES order_items(id) ON DELETE CASCADE
    )''',
    'CREATE INDEX idx_order_item_modifiers_item ON order_item_modifiers(order_item_id)',
    'CREATE INDEX idx_payments_order ON payments(order_id, created_at_utc_ms)',
    'CREATE INDEX idx_refunds_order ON refunds(order_id, created_at_utc_ms)',
    'CREATE INDEX idx_kot_order_status ON kot_tickets(order_id, status)',
    'CREATE INDEX idx_sync_pending ON sync_queue(status, next_attempt_utc_ms, created_at_utc_ms)',
    'CREATE INDEX idx_audit_entity ON audit_logs(entity_type, entity_id, created_at_utc_ms)',
  ];
}
