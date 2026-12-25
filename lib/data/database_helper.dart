import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/module.dart';

/// Opens and initializes the local SQLite database for 政刷通.
class DatabaseHelper {
  DatabaseHelper._();

  static const int schemaVersion = 1;
  static const String defaultDbName = 'politics_quiz.db';

  static const String tableModules = 'modules';
  static const String tableQuestionPacks = 'question_packs';
  static const String tableQuestions = 'questions';
  static const String tableExamPapers = 'exam_papers';
  static const String tableMistakeRecords = 'mistake_records';
  static const String tableAiSimilarSessions = 'ai_similar_sessions';
  static const String tableImportJobs = 'import_jobs';
  static const String tableAppSettings = 'app_settings';

  static const String fallbackModuleId = 'mod_other';
  static const String fallbackModuleName = '其他/未分类';
  static const String mistakeImportPackId = 'pack_mistake_import';

  static const List<PoliticsModule> defaultModules = [
    PoliticsModule(id: 'mod_mayuan', name: '马原', sortOrder: 0, isBuiltin: true),
    PoliticsModule(id: 'mod_maozhongte', name: '毛中特', sortOrder: 1, isBuiltin: true),
    PoliticsModule(id: 'mod_xisixiang', name: '习思想', sortOrder: 2, isBuiltin: true),
    PoliticsModule(id: 'mod_shigang', name: '史纲', sortOrder: 3, isBuiltin: true),
    PoliticsModule(id: 'mod_sixiu', name: '思修', sortOrder: 4, isBuiltin: true),
    PoliticsModule(id: 'mod_shizheng', name: '时政', sortOrder: 5, isBuiltin: true),
    PoliticsModule(
      id: fallbackModuleId,
      name: fallbackModuleName,
      sortOrder: 6,
      isBuiltin: true,
    ),
  ];

  /// Opens the database, creates all tables/indices on first launch, and seeds
  /// the 6 default politics modules plus the `其他/未分类` fallback module.
  static Future<Database> open({
    String? path,
    DatabaseFactory? factory,
  }) async {
    final dbFactory = factory ?? databaseFactory;
    final resolvedPath =
        path ?? p.join(await dbFactory.getDatabasesPath(), defaultDbName);

    final options = OpenDatabaseOptions(
      version: schemaVersion,
      singleInstance: resolvedPath != inMemoryDatabasePath,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await _createSchema(db);
        await seedDefaultModules(db);
      },
    );

    if (factory != null) {
      return dbFactory.openDatabase(resolvedPath, options: options);
    }
    return openDatabase(
      resolvedPath,
      version: options.version,
      singleInstance: options.singleInstance,
      onConfigure: options.onConfigure,
      onCreate: options.onCreate,
    );
  }

  /// Inserts the default modules if absent without overwriting existing entries.
  static Future<void> seedDefaultModules(DatabaseExecutor db) async {
    final batch = db.batch();
    for (final module in defaultModules) {
      batch.insert(
        tableModules,
        module.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    await batch.commit(noResult: true);
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE $tableModules (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE,
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_builtin INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableQuestionPacks (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        source_type TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableQuestions (
        id TEXT PRIMARY KEY,
        pack_id TEXT NOT NULL,
        type TEXT NOT NULL,
        stem TEXT NOT NULL,
        options_json TEXT NOT NULL,
        correct_answers_json TEXT NOT NULL,
        explanation TEXT NOT NULL,
        module_id TEXT NOT NULL,
        knowledge_points_json TEXT NOT NULL,
        source TEXT NOT NULL,
        answer_source TEXT NOT NULL,
        ai_enriched INTEGER NOT NULL DEFAULT 0,
        in_bank INTEGER NOT NULL DEFAULT 1,
        content_hash TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableExamPapers (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        config_json TEXT NOT NULL,
        exam_items_json TEXT NOT NULL,
        answers_json TEXT NOT NULL,
        flagged_ids_json TEXT NOT NULL,
        status TEXT NOT NULL,
        total_score REAL NOT NULL DEFAULT 0,
        max_score REAL NOT NULL DEFAULT 0,
        elapsed_seconds INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        submitted_at INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableMistakeRecords (
        question_id TEXT PRIMARY KEY,
        wrong_count INTEGER NOT NULL DEFAULT 0,
        correct_streak INTEGER NOT NULL DEFAULT 0,
        last_wrong_choices_json TEXT NOT NULL,
        status TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        ai_deep_analysis TEXT NOT NULL DEFAULT '',
        first_wrong_at INTEGER NOT NULL,
        last_wrong_at INTEGER NOT NULL,
        FOREIGN KEY (question_id) REFERENCES $tableQuestions(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableAiSimilarSessions (
        id TEXT PRIMARY KEY,
        source_question_ids_json TEXT NOT NULL,
        user_prompt TEXT NOT NULL,
        candidates_json TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableImportJobs (
        id TEXT PRIMARY KEY,
        source_name TEXT NOT NULL,
        raw_text TEXT NOT NULL,
        total_chunks INTEGER NOT NULL DEFAULT 0,
        completed_chunks INTEGER NOT NULL DEFAULT 0,
        parsed_items_json TEXT NOT NULL,
        status TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE $tableAppSettings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        provider_preset TEXT NOT NULL,
        base_url TEXT NOT NULL,
        api_key TEXT NOT NULL,
        model TEXT NOT NULL,
        timeout_seconds INTEGER NOT NULL,
        default_single_score REAL NOT NULL,
        default_multi_score REAL NOT NULL,
        auto_next_on_single INTEGER NOT NULL DEFAULT 0,
        default_shuffle_options INTEGER NOT NULL DEFAULT 0,
        auto_master_threshold INTEGER NOT NULL DEFAULT 2
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_questions_content_hash ON $tableQuestions(content_hash)',
    );
    await db.execute(
      'CREATE INDEX idx_questions_in_bank_module ON $tableQuestions(in_bank, module_id)',
    );
    await db.execute(
      'CREATE INDEX idx_mistake_records_status_wrong_count ON $tableMistakeRecords(status, wrong_count)',
    );
    await db.execute(
      'CREATE INDEX idx_exam_papers_status_created_at ON $tableExamPapers(status, created_at)',
    );
  }
}
