import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../models/module.dart';
import '../models/question.dart';
import 'database_helper.dart';
import 'mistake_repository.dart';

/// Data-access layer for politics modules, question packs, and questions.
class QuestionRepository {
  QuestionRepository(this.db, {Uuid? uuid}) : _uuid = uuid ?? const Uuid();

  final Database db;
  final Uuid _uuid;

  static const int _sqlInChunkSize = 500;

  // --- Modules ---

  Future<List<PoliticsModule>> getModules() async {
    final rows = await db.query(
      DatabaseHelper.tableModules,
      orderBy: 'sort_order ASC, name ASC',
    );
    return rows.map(PoliticsModule.fromMap).toList();
  }

  Future<PoliticsModule> addModule(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('模块名称不能为空');
    }
    final existing = await db.query(
      DatabaseHelper.tableModules,
      where: 'name = ?',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      throw ArgumentError('已存在同名模块：$trimmed');
    }

    final maxOrderRows = await db.rawQuery(
      'SELECT COALESCE(MAX(sort_order), -1) AS max_order FROM ${DatabaseHelper.tableModules}',
    );
    final nextOrder =
        ((maxOrderRows.first['max_order'] as num?)?.toInt() ?? -1) + 1;

    final module = PoliticsModule(
      id: 'mod_${_uuid.v4()}',
      name: trimmed,
      sortOrder: nextOrder,
      isBuiltin: false,
    );
    await db.insert(DatabaseHelper.tableModules, module.toMap());
    return module;
  }

  Future<PoliticsModule> renameModule(String id, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('模块名称不能为空');
    }

    return db.transaction((txn) async {
      final rows = await txn.query(
        DatabaseHelper.tableModules,
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('模块不存在：$id');
      }
      final current = PoliticsModule.fromMap(rows.first);
      if (current.name == trimmed) return current;

      final conflict = await txn.query(
        DatabaseHelper.tableModules,
        where: 'name = ? AND id != ?',
        whereArgs: [trimmed, id],
        limit: 1,
      );
      if (conflict.isNotEmpty) {
        throw ArgumentError('已存在同名模块：$trimmed');
      }

      final updated = current.copyWith(name: trimmed);
      await txn.update(
        DatabaseHelper.tableModules,
        {'name': trimmed},
        where: 'id = ?',
        whereArgs: [id],
      );
      return updated;
    });
  }

  /// Deletes [id] and reassigns any orphaned questions to `其他/未分类`.
  /// Returns the number of reassigned questions.
  Future<int> deleteModule(String id) async {
    return db.transaction((txn) async {
      final rows = await txn.query(
        DatabaseHelper.tableModules,
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('模块不存在：$id');
      }
      final target = PoliticsModule.fromMap(rows.first);
      if (target.id == DatabaseHelper.fallbackModuleId ||
          target.name == DatabaseHelper.fallbackModuleName) {
        throw StateError('系统兜底模块“其他/未分类”不能删除');
      }

      final fallbackId = await _ensureFallbackModuleId(txn);
      final reassigned = await txn.update(
        DatabaseHelper.tableQuestions,
        {'module_id': fallbackId},
        where: 'module_id = ?',
        whereArgs: [id],
      );
      await txn.delete(
        DatabaseHelper.tableModules,
        where: 'id = ?',
        whereArgs: [id],
      );
      return reassigned;
    });
  }

  Future<String> _ensureFallbackModuleId(DatabaseExecutor txn) async {
    final rows = await txn.query(
      DatabaseHelper.tableModules,
      where: 'id = ? OR name = ?',
      whereArgs: [
        DatabaseHelper.fallbackModuleId,
        DatabaseHelper.fallbackModuleName,
      ],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return rows.first['id'] as String;
    }
    final fallback = DatabaseHelper.defaultModules.last;
    await txn.insert(
      DatabaseHelper.tableModules,
      fallback.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return fallback.id;
  }

  // --- Packs ---

  Future<List<QuestionPack>> getPacks() async {
    final rows = await db.query(
      DatabaseHelper.tableQuestionPacks,
      orderBy: 'created_at DESC, id ASC',
    );
    return rows.map(QuestionPack.fromMap).toList();
  }

  Future<void> createPack(QuestionPack pack) async {
    await db.insert(
      DatabaseHelper.tableQuestionPacks,
      pack.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Deletes the pack, its questions, and linked `mistake_records`.
  /// Never modifies `exam_papers` so historical exam snapshots stay intact.
  /// Returns the number of deleted questions.
  Future<int> deletePack(String packId) async {
    return db.transaction((txn) async {
      final idRows = await txn.query(
        DatabaseHelper.tableQuestions,
        columns: const ['id'],
        where: 'pack_id = ?',
        whereArgs: [packId],
      );
      final questionIds = idRows.map((r) => r['id'] as String).toList();

      for (final chunk in _chunks(questionIds, _sqlInChunkSize)) {
        final placeholders = List.filled(chunk.length, '?').join(',');
        await txn.delete(
          DatabaseHelper.tableMistakeRecords,
          where: 'question_id IN ($placeholders)',
          whereArgs: chunk,
        );
      }

      final deletedQuestions = await txn.delete(
        DatabaseHelper.tableQuestions,
        where: 'pack_id = ?',
        whereArgs: [packId],
      );
      await txn.delete(
        DatabaseHelper.tableQuestionPacks,
        where: 'id = ?',
        whereArgs: [packId],
      );
      return deletedQuestions;
    });
  }

  // --- Questions CRUD ---

  Future<Question?> getQuestionById(String id) async {
    final rows = await db.query(
      DatabaseHelper.tableQuestions,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Question.fromMap(rows.first);
  }

  Future<List<Question>> getQuestionsByIds(Iterable<String> ids) async {
    final uniqueIds = ids.where((id) => id.isNotEmpty).toSet().toList();
    if (uniqueIds.isEmpty) return const [];

    final byId = <String, Question>{};
    for (final chunk in _chunks(uniqueIds, _sqlInChunkSize)) {
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db.query(
        DatabaseHelper.tableQuestions,
        where: 'id IN ($placeholders)',
        whereArgs: chunk,
      );
      for (final row in rows) {
        final q = Question.fromMap(row);
        byId[q.id] = q;
      }
    }
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// Inserts new questions inside a transaction without deleting existing rows
  /// (avoiding accidental `ON DELETE CASCADE` on `mistake_records`).
  Future<void> insertQuestions(List<Question> items) async {
    if (items.isEmpty) return;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final item in items) {
        batch.insert(
          DatabaseHelper.tableQuestions,
          item.toMap(),
          conflictAlgorithm: ConflictAlgorithm.abort,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<Question> _upsertByContentHashInTxn(Transaction txn, Question q) async {
    if (q.contentHash.isNotEmpty) {
      final existingRows = await txn.query(
        DatabaseHelper.tableQuestions,
        where: 'content_hash = ?',
        whereArgs: [q.contentHash],
        orderBy: 'in_bank DESC, created_at ASC',
        limit: 1,
      );
      if (existingRows.isNotEmpty) {
        final existing = Question.fromMap(existingRows.first);
        final preservedInBank = existing.inBank || q.inBank;
        final preservedPackId =
            (existing.inBank && !q.inBank) ? existing.packId : q.packId;
        final updated = q.copyWith(
          id: existing.id,
          packId: preservedPackId,
          inBank: preservedInBank,
          createdAt: existing.createdAt,
        );
        await txn.update(
          DatabaseHelper.tableQuestions,
          updated.toMap(),
          where: 'id = ?',
          whereArgs: [existing.id],
        );
        return updated;
      }
    }

    await txn.insert(
      DatabaseHelper.tableQuestions,
      q.toMap(),
      conflictAlgorithm: ConflictAlgorithm.abort,
    );
    return q;
  }

  /// Upserts [q] by `content_hash`. When a matching question already exists,
  /// updates it in-place preserving its original `id`, `created_at`, and any
  /// linked `mistake_records` (never using `INSERT OR REPLACE`).
  Future<Question> upsertByContentHash(Question q) async {
    return db.transaction((txn) => _upsertByContentHashInTxn(txn, q));
  }

  /// Atomically commits an import batch (`pack`, `toInsert`, `toOverwrite`, and
  /// optional `mistake_records` activation) in a single SQLite transaction so
  /// mid-commit failures never leave empty packs or orphan questions.
  Future<
      ({
        List<String> overwrittenIds,
        ({int added, int reactivated, int alreadyActive})? mistakeStats,
      })> commitImportBatch({
    QuestionPack? pack,
    List<Question> toInsert = const [],
    List<Question> toOverwrite = const [],
    bool recordMistakes = false,
    Iterable<String> extraMistakeQuestionIds = const [],
    int? now,
  }) async {
    return db.transaction((txn) async {
      if (pack != null) {
        await txn.insert(
          DatabaseHelper.tableQuestionPacks,
          pack.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      if (toInsert.isNotEmpty) {
        final batch = txn.batch();
        for (final item in toInsert) {
          batch.insert(
            DatabaseHelper.tableQuestions,
            item.toMap(),
            conflictAlgorithm: ConflictAlgorithm.abort,
          );
        }
        await batch.commit(noResult: true);
      }

      final overwrittenIds = <String>[];
      for (final q in toOverwrite) {
        final saved = await _upsertByContentHashInTxn(txn, q);
        overwrittenIds.add(saved.id);
      }

      ({int added, int reactivated, int alreadyActive})? mistakeStats;
      if (recordMistakes) {
        mistakeStats = await MistakeRepository.recordImportedMistakesInTxn(
          txn,
          [
            ...toInsert.map((q) => q.id),
            ...overwrittenIds,
            ...extraMistakeQuestionIds,
          ],
          now: now,
        );
      }

      return (overwrittenIds: overwrittenIds, mistakeStats: mistakeStats);
    });
  }

  /// Updates an existing question in-place without triggering cascade deletes.
  Future<void> updateQuestion(Question q) async {
    await db.update(
      DatabaseHelper.tableQuestions,
      q.toMap(),
      where: 'id = ?',
      whereArgs: [q.id],
    );
  }

  /// Deletes a single question and its linked `mistake_records`.
  /// Never modifies `exam_papers`.
  Future<int> deleteQuestion(String id) async {
    return db.transaction((txn) async {
      await txn.delete(
        DatabaseHelper.tableMistakeRecords,
        where: 'question_id = ?',
        whereArgs: [id],
      );
      return txn.delete(
        DatabaseHelper.tableQuestions,
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  // --- Queries & Lookups ---

  Future<List<Question>> queryQuestions({
    bool inBankOnly = true,
    String? moduleId,
    String? packId,
    QuestionType? type,
    QuestionSource? source,
    String? statusFilter,
    String? knowledgePoint,
    String? searchQuery,
  }) async {
    final whereClauses = <String>[];
    final whereArgs = <Object?>[];

    if (inBankOnly) {
      whereClauses.add('in_bank = 1');
    }
    if (moduleId != null && moduleId.isNotEmpty) {
      whereClauses.add('module_id = ?');
      whereArgs.add(moduleId);
    }
    if (packId != null && packId.isNotEmpty) {
      whereClauses.add('pack_id = ?');
      whereArgs.add(packId);
    }
    if (type != null) {
      whereClauses.add('type = ?');
      whereArgs.add(type.storageValue);
    }
    if (source != null) {
      whereClauses.add('source = ?');
      whereArgs.add(source.storageValue);
    }

    final normalizedStatus = (statusFilter ?? '').trim().toLowerCase();
    switch (normalizedStatus) {
      case '':
      case 'all':
      case '全部':
        break;
      case 'un_enriched':
      case 'unenriched':
      case 'not_enriched':
      case '未ai整理':
        whereClauses.add('ai_enriched = 0');
      case 'ai_inferred':
      case 'needs_review':
      case '待复核答案':
      case '待复核':
        whereClauses.add('answer_source = ?');
        whereArgs.add(AnswerSource.aiInferred.storageValue);
      case 'missing':
      case 'missing_answer':
      case '缺答案':
        whereClauses.add(
          "(answer_source = ? OR correct_answers_json = '[]')",
        );
        whereArgs.add(AnswerSource.missing.storageValue);
      case 'verified':
      case '已复核':
        whereClauses.add('answer_source = ?');
        whereArgs.add(AnswerSource.verified.storageValue);
      case 'playable':
        whereClauses.add(
          "(answer_source != ? AND correct_answers_json != '[]')",
        );
        whereArgs.add(AnswerSource.missing.storageValue);
      default:
        break;
    }

    final rows = await db.query(
      DatabaseHelper.tableQuestions,
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'created_at DESC, id ASC',
    );

    final targetKp = knowledgePoint?.trim() ?? '';
    final needle = searchQuery?.trim().toLowerCase() ?? '';

    final results = <Question>[];
    for (final row in rows) {
      final q = Question.fromMap(row);
      if (targetKp.isNotEmpty &&
          !q.knowledgePoints.any((kp) => kp.trim() == targetKp)) {
        continue;
      }
      if (needle.isNotEmpty && !_matchesSearch(q, needle)) {
        continue;
      }
      results.add(q);
    }
    return results;
  }

  bool _matchesSearch(Question q, String needle) {
    if (q.stem.toLowerCase().contains(needle)) return true;
    if (q.explanation.toLowerCase().contains(needle)) return true;
    for (final opt in q.options) {
      if (opt.text.toLowerCase().contains(needle)) return true;
    }
    for (final kp in q.knowledgePoints) {
      if (kp.toLowerCase().contains(needle)) return true;
    }
    return false;
  }

  /// Counts only questions formally stored in the bank (`in_bank = 1`).
  Future<int> countFormalBankQuestions() async {
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM ${DatabaseHelper.tableQuestions} WHERE in_bank = 1',
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<Map<String, Question>> findByContentHashes(
    Iterable<String> hashes, {
    bool inBankOnly = true,
  }) async {
    final uniqueHashes =
        hashes.map((h) => h.trim()).where((h) => h.isNotEmpty).toSet().toList();
    if (uniqueHashes.isEmpty) return {};

    final result = <String, Question>{};
    for (final chunk in _chunks(uniqueHashes, _sqlInChunkSize)) {
      final placeholders = List.filled(chunk.length, '?').join(',');
      final bankClause = inBankOnly ? ' AND in_bank = 1' : '';
      final rows = await db.query(
        DatabaseHelper.tableQuestions,
        where: 'content_hash IN ($placeholders)$bankClause',
        whereArgs: chunk,
        orderBy: 'in_bank DESC, created_at ASC',
      );
      for (final row in rows) {
        final q = Question.fromMap(row);
        result.putIfAbsent(q.contentHash, () => q);
      }
    }
    return result;
  }

  Future<Map<String, Question>> findByNormalizedStems(
    Iterable<String> stems, {
    bool inBankOnly = true,
  }) async {
    final targetStems = stems
        .map(normalizeStemForWarning)
        .where((s) => s.isNotEmpty)
        .toSet();
    if (targetStems.isEmpty) return {};

    final rows = await db.query(
      DatabaseHelper.tableQuestions,
      where: inBankOnly ? 'in_bank = 1' : null,
      orderBy: 'in_bank DESC, created_at ASC',
    );

    final result = <String, Question>{};
    for (final row in rows) {
      final q = Question.fromMap(row);
      final normalized = normalizeStemForWarning(q.stem);
      if (targetStems.contains(normalized)) {
        result.putIfAbsent(normalized, () => q);
      }
    }
    return result;
  }

  /// Strictly extracts knowledge-point tags ONLY from `source = 'imported'`
  /// and `in_bank = 1` questions, ordered by descending frequency.
  /// Never returns built-in sample tags, AI-generated tags, or external catalogs.
  Future<List<String>> getImportedKnowledgePoints({
    String? moduleId,
    int limit = 80,
  }) async {
    if (limit <= 0) return const [];

    final whereClauses = <String>['source = ?', 'in_bank = 1'];
    final whereArgs = <Object?>[QuestionSource.imported.storageValue];
    if (moduleId != null && moduleId.isNotEmpty) {
      whereClauses.add('module_id = ?');
      whereArgs.add(moduleId);
    }

    final rows = await db.query(
      DatabaseHelper.tableQuestions,
      columns: const ['knowledge_points_json'],
      where: whereClauses.join(' AND '),
      whereArgs: whereArgs,
    );

    final counts = <String, int>{};
    for (final row in rows) {
      final raw = row['knowledge_points_json'] as String? ?? '[]';
      final decoded = jsonDecode(raw) as List<dynamic>;
      for (final item in decoded) {
        final tag = item.toString().trim();
        if (tag.isNotEmpty) {
          counts[tag] = (counts[tag] ?? 0) + 1;
        }
      }
    }

    final entries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        return a.key.compareTo(b.key);
      });

    return entries.take(limit).map((e) => e.key).toList();
  }

  /// Promotes an ephemeral (`in_bank = 0`) question into the formal bank
  /// in-place, preserving `mistake_records` and history.
  Future<void> promoteToBank(String questionId, {String? packId}) async {
    final values = <String, Object?>{
      'in_bank': 1,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    };
    if (packId != null && packId.isNotEmpty) {
      values['pack_id'] = packId;
    }
    await db.update(
      DatabaseHelper.tableQuestions,
      values,
      where: 'id = ?',
      whereArgs: [questionId],
    );
  }

  Future<void> verifyInferredAnswer(String questionId) async {
    await db.update(
      DatabaseHelper.tableQuestions,
      {
        'answer_source': AnswerSource.verified.storageValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [questionId],
    );
  }

  Future<int> countLinkedMistakesForQuestion(String id) async {
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM ${DatabaseHelper.tableMistakeRecords} WHERE question_id = ?',
      [id],
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<int> countLinkedMistakesForPack(String packId) async {
    final rows = await db.rawQuery(
      '''
      SELECT COUNT(*) AS cnt
      FROM ${DatabaseHelper.tableMistakeRecords} m
      INNER JOIN ${DatabaseHelper.tableQuestions} q ON m.question_id = q.id
      WHERE q.pack_id = ?
      ''',
      [packId],
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  static Iterable<List<T>> _chunks<T>(List<T> items, int size) sync* {
    for (var i = 0; i < items.length; i += size) {
      final end = (i + size < items.length) ? i + size : items.length;
      yield items.sublist(i, end);
    }
  }
}
