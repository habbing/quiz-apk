import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/ai_similar.dart';
import '../models/app_settings.dart';
import '../models/exam.dart';
import '../models/import_job.dart';
import '../models/mistake.dart';
import '../models/module.dart';
import '../models/question.dart';
import 'database_helper.dart';

/// Exports and restores all SQLite tables (modules, packs, questions, exams,
/// mistakes, AI similar sessions, import jobs, and app settings) as JSON.
class BackupService {
  BackupService(this.db);

  final Database db;

  static const int backupSchemaVersion = 1;

  static const Set<String> _knownKeys = {
    'modules',
    'questionPacks',
    'questions',
    'examPapers',
    'mistakeRecords',
    'aiSimilarSessions',
    'importJobs',
    'settings',
  };

  Future<String> exportAllToJson() async {
    final modulesRows = await db.query(
      DatabaseHelper.tableModules,
      orderBy: 'sort_order ASC, name ASC',
    );
    final packRows = await db.query(
      DatabaseHelper.tableQuestionPacks,
      orderBy: 'created_at ASC, id ASC',
    );
    final questionRows = await db.query(
      DatabaseHelper.tableQuestions,
      orderBy: 'created_at ASC, id ASC',
    );
    final examRows = await db.query(
      DatabaseHelper.tableExamPapers,
      orderBy: 'created_at ASC, id ASC',
    );
    final mistakeRows = await db.query(
      DatabaseHelper.tableMistakeRecords,
      orderBy: 'first_wrong_at ASC, question_id ASC',
    );
    final sessionRows = await db.query(
      DatabaseHelper.tableAiSimilarSessions,
      orderBy: 'created_at ASC, id ASC',
    );
    final jobRows = await db.query(
      DatabaseHelper.tableImportJobs,
      orderBy: 'updated_at ASC, id ASC',
    );
    final settingsRows = await db.query(
      DatabaseHelper.tableAppSettings,
      where: 'id = ?',
      whereArgs: const [1],
      limit: 1,
    );

    final payload = <String, dynamic>{
      'schemaVersion': backupSchemaVersion,
      'exportedAt': DateTime.now().millisecondsSinceEpoch,
      'modules': modulesRows
          .map((r) => PoliticsModule.fromMap(r).toJson())
          .toList(),
      'questionPacks':
          packRows.map((r) => QuestionPack.fromMap(r).toJson()).toList(),
      'questions':
          questionRows.map((r) => Question.fromMap(r).toJson()).toList(),
      'examPapers':
          examRows.map((r) => ExamPaper.fromMap(r).toJson()).toList(),
      'mistakeRecords':
          mistakeRows.map((r) => MistakeRecord.fromMap(r).toJson()).toList(),
      'aiSimilarSessions': sessionRows
          .map((r) => AiSimilarSession.fromMap(r).toJson())
          .toList(),
      'importJobs':
          jobRows.map((r) => ImportJob.fromMap(r).toJson()).toList(),
      'settings': settingsRows.isEmpty
          ? null
          : AppSettings.fromMap(settingsRows.first).toJson(),
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Restores a JSON backup exported by [exportAllToJson].
  ///
  /// When [overwrite] is true, clears all existing tables in FK-safe order and
  /// replaces them with the backup contents. When false (merge mode), inserts
  /// only missing records without overwriting existing rows or settings.
  ///
  /// Returns counts of restored/inserted questions, mistakes, and exam papers.
  Future<({int questions, int mistakes, int exams})> restoreFromJson(
    String jsonStr, {
    required bool overwrite,
  }) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonStr);
    } on FormatException catch (e) {
      throw FormatException('备份文件 JSON 格式无效：${e.message}');
    }
    if (decoded is! Map) {
      throw const FormatException('备份文件格式无效：根节点必须是 JSON 对象');
    }
    final data = Map<String, dynamic>.from(decoded);
    if (!data.keys.any(_knownKeys.contains)) {
      throw const FormatException('备份文件格式无效：未找到任何可识别的数据表');
    }

    final modules = _parseList(data['modules'], PoliticsModule.fromJson);
    final packs = _parseList(data['questionPacks'], QuestionPack.fromJson);
    final questions = _parseList(data['questions'], Question.fromJson);
    final exams = _parseList(data['examPapers'], ExamPaper.fromJson);
    final mistakes = _parseList(data['mistakeRecords'], MistakeRecord.fromJson);
    final sessions = _parseList(
      data['aiSimilarSessions'],
      AiSimilarSession.fromJson,
    );
    final jobs = _parseList(data['importJobs'], ImportJob.fromJson);
    final settingsRaw = data['settings'];
    final settings = settingsRaw is Map
        ? AppSettings.fromJson(Map<String, dynamic>.from(settingsRaw))
        : null;

    return db.transaction((txn) async {
      if (overwrite) {
        for (final table in const [
          DatabaseHelper.tableMistakeRecords,
          DatabaseHelper.tableExamPapers,
          DatabaseHelper.tableAiSimilarSessions,
          DatabaseHelper.tableImportJobs,
          DatabaseHelper.tableQuestions,
          DatabaseHelper.tableQuestionPacks,
          DatabaseHelper.tableModules,
          DatabaseHelper.tableAppSettings,
        ]) {
          await txn.delete(table);
        }

        if (modules.isEmpty) {
          await DatabaseHelper.seedDefaultModules(txn);
        } else {
          for (final m in modules) {
            await txn.insert(
              DatabaseHelper.tableModules,
              m.toMap(),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
        for (final p in packs) {
          await txn.insert(
            DatabaseHelper.tableQuestionPacks,
            p.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        for (final q in questions) {
          await txn.insert(
            DatabaseHelper.tableQuestions,
            q.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        for (final e in exams) {
          await txn.insert(
            DatabaseHelper.tableExamPapers,
            e.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        for (final m in mistakes) {
          await txn.insert(
            DatabaseHelper.tableMistakeRecords,
            m.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        for (final s in sessions) {
          await txn.insert(
            DatabaseHelper.tableAiSimilarSessions,
            s.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        for (final j in jobs) {
          await txn.insert(
            DatabaseHelper.tableImportJobs,
            j.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        if (settings != null) {
          await txn.insert(
            DatabaseHelper.tableAppSettings,
            {'id': 1, ...settings.toMap()},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        return (
          questions: questions.length,
          mistakes: mistakes.length,
          exams: exams.length,
        );
      }

      // Merge mode: ignore conflicts and never overwrite existing records/settings.
      // Build a backup-module-id -> local-module-id map keyed by module name so
      // questions targeting a same-name module aren't orphaned when UNIQUE(name)
      // skips the backup module row.
      final existingModuleRows = await txn.query(
        DatabaseHelper.tableModules,
        columns: const ['id', 'name'],
      );
      final localModuleIdByName = <String, String>{
        for (final r in existingModuleRows)
          r['name'] as String: r['id'] as String,
      };
      final moduleIdMap = <String, String>{};
      for (final m in modules) {
        final existingId = localModuleIdByName[m.name];
        if (existingId != null) {
          moduleIdMap[m.id] = existingId;
          continue;
        }
        final rowId = await txn.insert(
          DatabaseHelper.tableModules,
          m.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (rowId > 0) {
          localModuleIdByName[m.name] = m.id;
          moduleIdMap[m.id] = m.id;
        }
      }
      for (final p in packs) {
        await txn.insert(
          DatabaseHelper.tableQuestionPacks,
          p.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }

      var insertedQuestions = 0;
      for (final q in questions) {
        final mappedModuleId = moduleIdMap[q.moduleId] ?? q.moduleId;
        final questionToInsert = mappedModuleId == q.moduleId
            ? q
            : q.copyWith(moduleId: mappedModuleId);
        final rowId = await txn.insert(
          DatabaseHelper.tableQuestions,
          questionToInsert.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (rowId > 0) insertedQuestions++;
      }

      var insertedExams = 0;
      for (final e in exams) {
        final rowId = await txn.insert(
          DatabaseHelper.tableExamPapers,
          e.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (rowId > 0) insertedExams++;
      }

      final existingQRows = await txn.query(
        DatabaseHelper.tableQuestions,
        columns: const ['id'],
      );
      final existingQIds = existingQRows.map((r) => r['id'] as String).toSet();

      var insertedMistakes = 0;
      for (final m in mistakes) {
        if (!existingQIds.contains(m.questionId)) continue;
        final rowId = await txn.insert(
          DatabaseHelper.tableMistakeRecords,
          m.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (rowId > 0) insertedMistakes++;
      }

      for (final s in sessions) {
        await txn.insert(
          DatabaseHelper.tableAiSimilarSessions,
          s.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      for (final j in jobs) {
        await txn.insert(
          DatabaseHelper.tableImportJobs,
          j.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      if (settings != null) {
        final existingSettings = await txn.query(
          DatabaseHelper.tableAppSettings,
          columns: const ['id'],
          limit: 1,
        );
        if (existingSettings.isEmpty) {
          await txn.insert(
            DatabaseHelper.tableAppSettings,
            {'id': 1, ...settings.toMap()},
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      }

      return (
        questions: insertedQuestions,
        mistakes: insertedMistakes,
        exams: insertedExams,
      );
    });
  }

  List<T> _parseList<T>(
    Object? raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw const FormatException('备份文件格式无效：表字段必须是 JSON 数组');
    }
    return raw.map((item) {
      if (item is! Map) {
        throw const FormatException('备份文件格式无效：数组元素必须是 JSON 对象');
      }
      return fromJson(Map<String, dynamic>.from(item));
    }).toList();
  }
}
