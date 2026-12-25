import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/mistake.dart';
import '../models/question.dart';
import 'database_helper.dart';

/// Data-access layer for mistake records (covering both formal and ephemeral
/// `in_bank = 0` AI questions).
class MistakeRepository {
  MistakeRepository(this.db);

  final Database db;

  Future<MistakeRecord?> getByQuestionId(String qId) async {
    final rows = await db.query(
      DatabaseHelper.tableMistakeRecords,
      where: 'question_id = ?',
      whereArgs: [qId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MistakeRecord.fromMap(rows.first);
  }

  Future<void> upsertRecord(MistakeRecord record) async {
    await db.insert(
      DatabaseHelper.tableMistakeRecords,
      record.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<MistakeRecord>> queryMistakes(MistakeFilter filter) async {
    final whereClauses = <String>[];
    final whereArgs = <Object?>[];

    if (filter.status != null) {
      whereClauses.add('m.status = ?');
      whereArgs.add(filter.status!.storageValue);
    }
    if (filter.moduleId != null && filter.moduleId!.isNotEmpty) {
      whereClauses.add('q.module_id = ?');
      whereArgs.add(filter.moduleId);
    }

    final whereSql =
        whereClauses.isEmpty ? '' : 'WHERE ${whereClauses.join(' AND ')}';
    final orderSql = switch (filter.sortBy) {
      MistakeSortOrder.lastWrongAtDesc =>
        'ORDER BY m.last_wrong_at DESC, m.question_id ASC',
      MistakeSortOrder.wrongCountDesc =>
        'ORDER BY m.wrong_count DESC, m.last_wrong_at DESC, m.question_id ASC',
    };

    final rows = await db.rawQuery(
      '''
      SELECT
        m.question_id,
        m.wrong_count,
        m.correct_streak,
        m.last_wrong_choices_json,
        m.status,
        m.note,
        m.ai_deep_analysis,
        m.first_wrong_at,
        m.last_wrong_at,
        q.stem,
        q.options_json,
        q.explanation,
        q.knowledge_points_json
      FROM ${DatabaseHelper.tableMistakeRecords} m
      INNER JOIN ${DatabaseHelper.tableQuestions} q ON m.question_id = q.id
      $whereSql
      $orderSql
      ''',
      whereArgs,
    );

    final targetKp = filter.knowledgePoint?.trim() ?? '';
    final needle = filter.searchQuery?.trim().toLowerCase() ?? '';

    final results = <MistakeRecord>[];
    for (final row in rows) {
      final record = MistakeRecord.fromMap(row);
      final rawKps =
          jsonDecode((row['knowledge_points_json'] as String?) ?? '[]')
              as List<dynamic>;
      final kps = rawKps.map((e) => e.toString().trim()).toList();

      if (targetKp.isNotEmpty && !kps.contains(targetKp)) {
        continue;
      }
      if (needle.isNotEmpty && !_matchesSearch(row, record, kps, needle)) {
        continue;
      }
      results.add(record);
    }
    return results;
  }

  bool _matchesSearch(
    Map<String, Object?> row,
    MistakeRecord record,
    List<String> kps,
    String needle,
  ) {
    final stem = (row['stem'] as String? ?? '').toLowerCase();
    if (stem.contains(needle)) return true;
    final explanation = (row['explanation'] as String? ?? '').toLowerCase();
    if (explanation.contains(needle)) return true;
    if (record.note.toLowerCase().contains(needle)) return true;
    for (final kp in kps) {
      if (kp.toLowerCase().contains(needle)) return true;
    }
    final rawOptions =
        jsonDecode((row['options_json'] as String?) ?? '[]') as List<dynamic>;
    for (final item in rawOptions) {
      final opt = QuestionOption.fromJson(Map<String, dynamic>.from(item as Map));
      if (opt.text.toLowerCase().contains(needle)) return true;
    }
    return false;
  }

  Future<({int active, int mastered})> countActiveAndMastered() async {
    final rows = await db.rawQuery(
      'SELECT status, COUNT(*) AS cnt FROM ${DatabaseHelper.tableMistakeRecords} GROUP BY status',
    );
    var active = 0;
    var mastered = 0;
    for (final row in rows) {
      final status = MistakeStatus.fromStorage(row['status'] as String?);
      final cnt = (row['cnt'] as num?)?.toInt() ?? 0;
      if (status == MistakeStatus.mastered) {
        mastered += cnt;
      } else {
        active += cnt;
      }
    }
    return (active: active, mastered: mastered);
  }

  /// Ranks the weakest knowledge points among currently active mistakes,
  /// weighted by `wrong_count`.
  Future<List<({String name, int count})>> getTopWeakKnowledgePoints({
    int limit = 3,
  }) async {
    if (limit <= 0) return const [];

    final rows = await db.rawQuery(
      '''
      SELECT m.wrong_count, q.knowledge_points_json
      FROM ${DatabaseHelper.tableMistakeRecords} m
      INNER JOIN ${DatabaseHelper.tableQuestions} q ON m.question_id = q.id
      WHERE m.status = ?
      ''',
      [MistakeStatus.active.storageValue],
    );

    final totals = <String, int>{};
    for (final row in rows) {
      final wrongCount = (row['wrong_count'] as num?)?.toInt() ?? 0;
      if (wrongCount <= 0) continue;
      final decoded =
          jsonDecode((row['knowledge_points_json'] as String?) ?? '[]')
              as List<dynamic>;
      for (final item in decoded) {
        final name = item.toString().trim();
        if (name.isNotEmpty) {
          totals[name] = (totals[name] ?? 0) + wrongCount;
        }
      }
    }

    final sorted = totals.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        return a.key.compareTo(b.key);
      });

    return sorted
        .take(limit)
        .map((e) => (name: e.key, count: e.value))
        .toList();
  }

  Future<void> updateNote(String qId, String note) async {
    await db.update(
      DatabaseHelper.tableMistakeRecords,
      {'note': note},
      where: 'question_id = ?',
      whereArgs: [qId],
    );
  }

  Future<void> cacheAiAnalysis(String qId, String analysis) async {
    await db.update(
      DatabaseHelper.tableMistakeRecords,
      {'ai_deep_analysis': analysis},
      where: 'question_id = ?',
      whereArgs: [qId],
    );
  }

  Future<void> setStatus(String qId, MistakeStatus status) async {
    await db.update(
      DatabaseHelper.tableMistakeRecords,
      {'status': status.storageValue},
      where: 'question_id = ?',
      whereArgs: [qId],
    );
  }

  static const int _sqlInChunkSize = 500;

  static Iterable<List<T>> _chunks<T>(List<T> items, int size) sync* {
    for (var i = 0; i < items.length; i += size) {
      final end = (i + size < items.length) ? i + size : items.length;
      yield items.sublist(i, end);
    }
  }

  /// Inserts or reactivates mistake records for directly imported [questionIds]
  /// inside an existing [txn] using batched lookups and writes.
  ///
  /// Duplicate IDs in [questionIds] are processed once, and IDs absent from
  /// `questions` are skipped to avoid foreign-key violations.
  static Future<({int added, int reactivated, int alreadyActive})>
      recordImportedMistakesInTxn(
    Transaction txn,
    Iterable<String> questionIds, {
    int? now,
  }) async {
    final uniqueIds = questionIds.where((id) => id.isNotEmpty).toSet().toList();
    if (uniqueIds.isEmpty) {
      return (added: 0, reactivated: 0, alreadyActive: 0);
    }

    final existingQuestionIds = <String>{};
    for (final chunk in _chunks(uniqueIds, _sqlInChunkSize)) {
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await txn.query(
        DatabaseHelper.tableQuestions,
        columns: const ['id'],
        where: 'id IN ($placeholders)',
        whereArgs: chunk,
      );
      for (final row in rows) {
        final id = row['id'] as String?;
        if (id != null && id.isNotEmpty) {
          existingQuestionIds.add(id);
        }
      }
    }

    final validIds = [
      for (final id in uniqueIds)
        if (existingQuestionIds.contains(id)) id,
    ];
    if (validIds.isEmpty) {
      return (added: 0, reactivated: 0, alreadyActive: 0);
    }

    final existingMistakes = <String, MistakeRecord>{};
    for (final chunk in _chunks(validIds, _sqlInChunkSize)) {
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await txn.query(
        DatabaseHelper.tableMistakeRecords,
        where: 'question_id IN ($placeholders)',
        whereArgs: chunk,
      );
      for (final row in rows) {
        final record = MistakeRecord.fromMap(row);
        existingMistakes[record.questionId] = record;
      }
    }

    final ts = now ?? DateTime.now().millisecondsSinceEpoch;
    final batch = txn.batch();
    var added = 0;
    var reactivated = 0;
    var alreadyActive = 0;

    for (final qId in validIds) {
      final existing = existingMistakes[qId];
      if (existing == null) {
        final record = MistakeRecord(
          questionId: qId,
          wrongCount: 1,
          correctStreak: 0,
          lastWrongChoices: const [],
          status: MistakeStatus.active,
          note: '',
          aiDeepAnalysis: '',
          firstWrongAt: ts,
          lastWrongAt: ts,
        );
        batch.insert(
          DatabaseHelper.tableMistakeRecords,
          record.toMap(),
          conflictAlgorithm: ConflictAlgorithm.abort,
        );
        added++;
      } else if (existing.status == MistakeStatus.mastered) {
        batch.update(
          DatabaseHelper.tableMistakeRecords,
          {
            'status': MistakeStatus.active.storageValue,
            'wrong_count': existing.wrongCount + 1,
            'correct_streak': 0,
            'last_wrong_at': ts,
          },
          where: 'question_id = ?',
          whereArgs: [qId],
        );
        reactivated++;
      } else {
        batch.update(
          DatabaseHelper.tableMistakeRecords,
          {'last_wrong_at': ts},
          where: 'question_id = ?',
          whereArgs: [qId],
        );
        alreadyActive++;
      }
    }

    await batch.commit(noResult: true);
    return (
      added: added,
      reactivated: reactivated,
      alreadyActive: alreadyActive,
    );
  }

  /// Inserts or reactivates mistake records for directly imported [questionIds]
  /// inside a single transaction.
  ///
  /// Duplicate IDs in [questionIds] are processed once, and IDs absent from
  /// `questions` are skipped to avoid foreign-key violations.
  Future<({int added, int reactivated, int alreadyActive})>
      recordImportedMistakes(
    Iterable<String> questionIds, {
    int? now,
  }) async {
    return db.transaction(
      (txn) => recordImportedMistakesInTxn(txn, questionIds, now: now),
    );
  }
}
