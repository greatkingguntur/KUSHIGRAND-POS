import 'database_factory_initializer_stub.dart'
    if (dart.library.js_interop) 'database_factory_initializer_web.dart'
    as platform;

/// Initializes the database implementation selected for the current target.
/// Native Android/iOS continue using the sqflite plugin's registered factory.
Future<void> initializePlatformDatabaseFactory() =>
    platform.initializePlatformDatabaseFactory();
