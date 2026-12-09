import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

/// Configure SQLite WASM with IndexedDB persistence for Flutter Web.
Future<void> initializePlatformDatabaseFactory() async {
  databaseFactory = databaseFactoryFfiWeb;
}
