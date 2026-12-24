import 'package:sqflite/sqflite.dart';

import '../models/ai_similar.dart';
import '../models/import_job.dart';
import 'database_helper.dart';

/// Data-access layer for AI similar-question candidate sessions and resumable
/// Mode 2 large-text import checkpoints.
class SessionRepository {
  SessionRepository(this.db);

  final Database db;

  Future<void> saveSimilarSession(AiSimilarSession session) async {
    await db.insert(
      DatabaseHelper.tableAiSimilarSessions,
      session.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<AiSimilarSession?> getLatestSimilarSession() async {
    final rows = await db.query(
      DatabaseHelper.tableAiSimilarSessions,
      orderBy: 'created_at DESC, id ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return AiSimilarSession.fromMap(rows.first);
  }

  Future<List<AiSimilarSession>> getSimilarSessions({int limit = 20}) async {
    if (limit <= 0) return const [];
    final rows = await db.query(
      DatabaseHelper.tableAiSimilarSessions,
      orderBy: 'created_at DESC, id ASC',
      limit: limit,
    );
    return rows.map(AiSimilarSession.fromMap).toList();
  }

  Future<void> saveImportJob(ImportJob job) async {
    await db.insert(
      DatabaseHelper.tableImportJobs,
      job.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<ImportJob?> getActiveImportJob() async {
    final rows = await db.query(
      DatabaseHelper.tableImportJobs,
      where: 'status IN (?, ?)',
      whereArgs: [
        ImportJobStatus.inProgress.storageValue,
        ImportJobStatus.paused.storageValue,
      ],
      orderBy: 'updated_at DESC, id ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ImportJob.fromMap(rows.first);
  }

  Future<void> deleteImportJob(String id) async {
    await db.delete(
      DatabaseHelper.tableImportJobs,
      where: 'id = ?',
      whereArgs: [id],
    );
  }
}
