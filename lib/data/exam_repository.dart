import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/exam.dart';
import 'database_helper.dart';

/// Data-access layer for in-progress and submitted exam papers.
class ExamRepository {
  ExamRepository(this.db);

  final Database db;

  Future<void> savePaper(ExamPaper paper) async {
    await db.insert(
      DatabaseHelper.tableExamPapers,
      paper.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<ExamPaper?> getPaperById(String id) async {
    final rows = await db.query(
      DatabaseHelper.tableExamPapers,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ExamPaper.fromMap(rows.first);
  }

  Future<ExamPaper?> getInProgressPaper() async {
    final rows = await db.query(
      DatabaseHelper.tableExamPapers,
      where: 'status = ?',
      whereArgs: [ExamPaperStatus.inProgress.storageValue],
      orderBy: 'created_at DESC, id ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ExamPaper.fromMap(rows.first);
  }

  Future<List<ExamPaper>> getSubmittedPapers({int limit = 50}) async {
    if (limit <= 0) return const [];
    final rows = await db.query(
      DatabaseHelper.tableExamPapers,
      where: 'status = ?',
      whereArgs: [ExamPaperStatus.submitted.storageValue],
      orderBy: 'COALESCE(submitted_at, created_at) DESC, created_at DESC, id ASC',
      limit: limit,
    );
    return rows.map(ExamPaper.fromMap).toList();
  }

  /// Scans `exam_items_json` of all submitted papers and returns the set of
  /// practiced `questionId`s. Unsubmitted (`in_progress`) papers are excluded.
  Future<Set<String>> getPracticedQuestionIds() async {
    final rows = await db.query(
      DatabaseHelper.tableExamPapers,
      columns: const ['exam_items_json'],
      where: 'status = ?',
      whereArgs: [ExamPaperStatus.submitted.storageValue],
    );

    final ids = <String>{};
    for (final row in rows) {
      final rawItems = row['exam_items_json'] as String? ?? '[]';
      final decoded = jsonDecode(rawItems) as List<dynamic>;
      for (final item in decoded) {
        if (item is Map) {
          final qId = item['questionId'] as String?;
          if (qId != null && qId.isNotEmpty) {
            ids.add(qId);
          }
        }
      }
    }
    return ids;
  }

  Future<void> deletePaper(String id) async {
    await db.delete(
      DatabaseHelper.tableExamPapers,
      where: 'id = ?',
      whereArgs: [id],
    );
  }
}
