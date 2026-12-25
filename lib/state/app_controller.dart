import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../data/backup_service.dart';
import '../data/database_helper.dart';
import '../data/exam_repository.dart';
import '../data/mistake_repository.dart';
import '../data/question_repository.dart';
import '../data/sample_pack.dart';
import '../data/session_repository.dart';
import '../data/settings_repository.dart';
import '../models/app_settings.dart';
import '../models/exam.dart';
import '../models/import_job.dart';
import '../models/module.dart';
import '../models/question.dart';
import '../services/ai_import_organizer.dart';
import '../services/ai_similar_service.dart';
import '../services/exam_engine.dart';
import '../services/local_question_parser.dart';
import '../services/openai_compat_client.dart';
import '../services/text_extractor.dart';

/// Central application state coordinator exposing repositories, services, and
/// reactive dashboard summaries for the UI layer.
class AppController extends ChangeNotifier {
  AppController({
    required this.db,
    required this.questionRepo,
    required this.examRepo,
    required this.mistakeRepo,
    required this.sessionRepo,
    required this.settingsRepo,
    required this.backupService,
    required this.textExtractor,
    required this.localParser,
    required this.aiClient,
    required this.aiImportOrganizer,
    required this.examEngine,
    required this.aiSimilarService,
    AppSettings? initialSettings,
  }) : _settings = initialSettings ?? AppSettings.defaults();

  factory AppController.create({
    required Database db,
    OpenAiCompatClient? aiClient,
    TextExtractor? textExtractor,
    LocalQuestionParser? localParser,
  }) {
    final questionRepo = QuestionRepository(db);
    final examRepo = ExamRepository(db);
    final mistakeRepo = MistakeRepository(db);
    final sessionRepo = SessionRepository(db);
    final settingsRepo = SettingsRepository(db);
    final backupService = BackupService(db);
    final resolvedTextExtractor = textExtractor ?? TextExtractor();
    final resolvedLocalParser = localParser ?? const LocalQuestionParser();
    final resolvedAiClient = aiClient ?? OpenAiCompatClient();
    final aiImportOrganizer = AiImportOrganizer(
      localParser: resolvedLocalParser,
      aiClient: resolvedAiClient,
      questionRepo: questionRepo,
      sessionRepo: sessionRepo,
    );
    final examEngine = ExamEngine(
      questionRepo: questionRepo,
      examRepo: examRepo,
      mistakeRepo: mistakeRepo,
    );
    final aiSimilarService = AiSimilarService(
      aiClient: resolvedAiClient,
      questionRepo: questionRepo,
      examRepo: examRepo,
      mistakeRepo: mistakeRepo,
      sessionRepo: sessionRepo,
      examEngine: examEngine,
    );

    return AppController(
      db: db,
      questionRepo: questionRepo,
      examRepo: examRepo,
      mistakeRepo: mistakeRepo,
      sessionRepo: sessionRepo,
      settingsRepo: settingsRepo,
      backupService: backupService,
      textExtractor: resolvedTextExtractor,
      localParser: resolvedLocalParser,
      aiClient: resolvedAiClient,
      aiImportOrganizer: aiImportOrganizer,
      examEngine: examEngine,
      aiSimilarService: aiSimilarService,
    );
  }

  final Database db;
  final QuestionRepository questionRepo;
  final ExamRepository examRepo;
  final MistakeRepository mistakeRepo;
  final SessionRepository sessionRepo;
  final SettingsRepository settingsRepo;
  final BackupService backupService;
  final TextExtractor textExtractor;
  final LocalQuestionParser localParser;
  final OpenAiCompatClient aiClient;
  final AiImportOrganizer aiImportOrganizer;
  final ExamEngine examEngine;
  final AiSimilarService aiSimilarService;

  static const int _recentPaperLimit = 50;
  static const int _recentAccuracyWindow = 5;

  AppSettings _settings;
  List<PoliticsModule> _modules = const [];
  List<QuestionPack> _packs = const [];
  List<String> _importedKnowledgePoints = const [];
  int _formalBankCount = 0;
  int _activeMistakeCount = 0;
  int _masteredMistakeCount = 0;
  int _totalAnsweredCount = 0;
  double _recentAccuracy = 0.0;
  ExamPaper? _inProgressPaper;
  List<ExamPaper> _recentPapers = const [];
  ImportJob? _activeImportJob;
  bool _isLoading = false;
  bool _disposed = false;
  int _refreshSeq = 0;

  AppSettings get settings => _settings;
  List<PoliticsModule> get modules => List.unmodifiable(_modules);
  List<QuestionPack> get packs => List.unmodifiable(_packs);
  List<String> get importedKnowledgePoints =>
      List.unmodifiable(_importedKnowledgePoints);
  int get formalBankCount => _formalBankCount;
  int get activeMistakeCount => _activeMistakeCount;
  int get masteredMistakeCount => _masteredMistakeCount;
  int get totalAnsweredCount => _totalAnsweredCount;

  /// Weighted accuracy across up to the 5 most recent submitted exam papers.
  /// Returns `0.0` when [recentPapers] is empty.
  double get recentAccuracy => _recentAccuracy;

  ExamPaper? get inProgressPaper => _inProgressPaper;
  List<ExamPaper> get recentPapers => List.unmodifiable(_recentPapers);
  ImportJob? get activeImportJob => _activeImportJob;
  bool get isLoading => _isLoading;

  String moduleNameFor(String moduleId) {
    for (final module in _modules) {
      if (module.id == moduleId) return module.name;
    }
    return DatabaseHelper.fallbackModuleName;
  }

  /// Reloads settings, modules, packs, dashboard counters, resumable exam,
  /// recent submitted papers, active import job, and user-imported knowledge
  /// points strictly from local SQLite storage.
  Future<void> refreshDashboard() async {
    if (_disposed) return;
    final seq = ++_refreshSeq;
    _isLoading = true;
    _safeNotify();

    try {
      await DatabaseHelper.seedDefaultModules(db);

      final loadedSettings = await settingsRepo.load();
      final loadedModules = await questionRepo.getModules();
      final loadedPacks = await questionRepo.getPacks();
      final loadedBankCount = await questionRepo.countFormalBankQuestions();
      final mistakeCounts = await mistakeRepo.countActiveAndMastered();
      final loadedInProgress = await examRepo.getInProgressPaper();
      final loadedRecentPapers = await examRepo.getSubmittedPapers(
        limit: _recentPaperLimit,
      );
      final loadedTotalAnswered = await _countTotalSubmittedAnswers();
      final loadedImportJob = await sessionRepo.getActiveImportJob();
      final loadedImportedKps = await questionRepo.getImportedKnowledgePoints();

      final computedAccuracy = _computeRecentAccuracy(loadedRecentPapers);

      if (_disposed || seq != _refreshSeq) return;

      _settings = loadedSettings;
      _modules = loadedModules;
      _packs = loadedPacks;
      _formalBankCount = loadedBankCount;
      _activeMistakeCount = mistakeCounts.active;
      _masteredMistakeCount = mistakeCounts.mastered;
      _totalAnsweredCount = loadedTotalAnswered;
      _recentAccuracy = computedAccuracy;
      _inProgressPaper = loadedInProgress;
      _recentPapers = loadedRecentPapers;
      _activeImportJob = loadedImportJob;
      _importedKnowledgePoints = loadedImportedKps;
    } finally {
      if (!_disposed && seq == _refreshSeq) {
        _isLoading = false;
        _safeNotify();
      }
    }
  }

  /// Persists updated settings to SQLite and notifies listeners immediately.
  Future<void> updateSettings(AppSettings next) async {
    await settingsRepo.save(next);
    if (_disposed) return;
    _settings = next;
    _safeNotify();
  }

  /// Seeds the built-in 12-question sample pack when the database has 0 packs.
  /// Returns `true` if seeding occurred, `false` if skipped.
  Future<bool> seedSamplePackIfEmpty() async {
    final existingPacks = await questionRepo.getPacks();
    if (existingPacks.isNotEmpty) return false;

    await DatabaseHelper.seedDefaultModules(db);
    final modules = await questionRepo.getModules();
    final moduleIdsByName = {for (final m in modules) m.name: m.id};
    final built = SamplePackData.buildPackAndQuestions(moduleIdsByName);

    await questionRepo.createPack(built.pack);
    await questionRepo.insertQuestions(built.questions);
    return true;
  }

  /// Removes an abandoned `in_progress` paper and refreshes dashboard state.
  Future<void> discardInProgressPaper(String paperId) async {
    await examRepo.deletePaper(paperId);
    await refreshDashboard();
  }

  Future<int> _countTotalSubmittedAnswers() async {
    final rows = await db.query(
      DatabaseHelper.tableExamPapers,
      columns: const ['answers_json'],
      where: 'status = ?',
      whereArgs: [ExamPaperStatus.submitted.storageValue],
    );
    var total = 0;
    for (final row in rows) {
      final raw = row['answers_json'] as String? ?? '{}';
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final value in decoded.values) {
          if (value is List && value.isNotEmpty) {
            final normalized = normalizeAnswers(value.map((e) => e.toString()));
            if (normalized.isNotEmpty) total++;
          }
        }
      }
    }
    return total;
  }

  double _computeRecentAccuracy(List<ExamPaper> submittedPapers) {
    final window = submittedPapers.take(_recentAccuracyWindow);
    var totalCorrect = 0;
    var totalItems = 0;
    for (final paper in window) {
      final breakdown = examEngine.gradeSnapshots(paper);
      totalCorrect += breakdown.correctCount;
      totalItems += breakdown.totalCount;
    }
    if (totalItems == 0) return 0.0;
    return totalCorrect / totalItems;
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
