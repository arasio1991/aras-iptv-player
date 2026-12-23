import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// FFI database factory for TESTS ONLY (v2.0).
///
/// Production opens the DB through sqflite's method-channel factory;
/// background isolate tasks in unit tests open it through this
/// factory because method channels are unavailable in test isolates.
/// `sqflite_common_ffi` is a regular (non-dev) dependency so this
/// file compiles in release builds — production never calls it. The
/// only cost is the bundled libsqlite3 (~1 MB in the APK).
DatabaseFactory ffiDatabaseFactory() {
  sqfliteFfiInit();
  return databaseFactoryFfi;
}
