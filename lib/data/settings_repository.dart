import 'package:sqflite/sqflite.dart';

import '../models/app_settings.dart';
import 'database_helper.dart';

/// Persists [AppSettings] in the SQLite `app_settings` table so it works
/// consistently across Android and headless unit tests without platform
/// channels, and is cleanly included in JSON backups.
class SettingsRepository {
  SettingsRepository(this.db);

  final Database db;

  static const int _singletonId = 1;

  Future<AppSettings> load() async {
    final rows = await db.query(
      DatabaseHelper.tableAppSettings,
      where: 'id = ?',
      whereArgs: const [_singletonId],
      limit: 1,
    );
    if (rows.isEmpty) return AppSettings.defaults();
    return AppSettings.fromMap(rows.first);
  }

  Future<void> save(AppSettings settings) async {
    await db.insert(
      DatabaseHelper.tableAppSettings,
      {
        'id': _singletonId,
        ...settings.toMap(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
