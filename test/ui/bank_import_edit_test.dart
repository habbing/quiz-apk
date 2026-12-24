import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/backup_service.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/data/exam_repository.dart';
import 'package:politics_quiz_app/data/mistake_repository.dart';
import 'package:politics_quiz_app/data/question_repository.dart';
import 'package:politics_quiz_app/data/session_repository.dart';
import 'package:politics_quiz_app/data/settings_repository.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/import_job.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/ai_import_organizer.dart';
import 'package:politics_quiz_app/services/ai_similar_service.dart';
import 'package:politics_quiz_app/services/exam_engine.dart';
import 'package:politics_quiz_app/services/local_question_parser.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';
import 'package:politics_quiz_app/services/text_extractor.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
import 'package:politics_quiz_app/ui/screens/bank_screen.dart';
import 'package:politics_quiz_app/ui/screens/import_flow_screen.dart';
import 'package:politics_quiz_app/ui/screens/question_edit_screen.dart';
import 'package:politics_quiz_app/ui/theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeAiImportOrganizer extends AiImportOrganizer {
  _FakeAiImportOrganizer({
    required super.localParser,
    required super.aiClient,
    required super.questionRepo,
    required super.sessionRepo,
    required this.onEnrich,
  });

  final Future<({int enriched, int failed})> Function() onEnrich;

  @override
  Future<({int enriched, int failed})> enrichExistingQuestions({
    required List<Question> questions,
    required AppSettings settings,
    ImportCancellationToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) {
    onProgress?.call(
      ImportProgress(
        processed: 1,
        total: questions.length,
        stage: '测试整理中…',
        usedAiDirectMode: false,
      ),
    );
    return onEnrich();
  }
}

AppController _buildControllerWithOrganizer({
  required Database db,
  required Future<({int enriched, int failed})> Function() onEnrich,
  AppSettings? initialSettings,
}) {
  final questionRepo = QuestionRepository(db);
  final examRepo = ExamRepository(db);
  final mistakeRepo = MistakeRepository(db);
  final sessionRepo = SessionRepository(db);
  final settingsRepo = SettingsRepository(db);
  final backupService = BackupService(db);
  final textExtractor = TextExtractor();
  const localParser = LocalQuestionParser();
  final aiClient = OpenAiCompatClient();
  final organizer = _FakeAiImportOrganizer(
    localParser: localParser,
    aiClient: aiClient,
    questionRepo: questionRepo,
    sessionRepo: sessionRepo,
    onEnrich: onEnrich,
  );
  final examEngine = ExamEngine(
    questionRepo: questionRepo,
    examRepo: examRepo,
    mistakeRepo: mistakeRepo,
  );
  final aiSimilarService = AiSimilarService(
    aiClient: aiClient,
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
    textExtractor: textExtractor,
    localParser: localParser,
    aiClient: aiClient,
    aiImportOrganizer: organizer,
    examEngine: examEngine,
    aiSimilarService: aiSimilarService,
    initialSettings: initialSettings,
  );
}

ParsedCandidateQuestion _candidate({
  required String localId,
  required String stem,
  required List<QuestionOption> options,
  List<String> correctAnswers = const [],
  String explanation = '',
  String moduleId = '',
  String suggestedModuleName = '',
  List<String> knowledgePoints = const [],
  AnswerSource answerSource = AnswerSource.missing,
  bool aiEnriched = false,
  String? overrideHash,
}) {
  final hash = overrideHash ??
      computeContentHash(
        type: QuestionType.single,
        stem: stem,
        options: options,
      );
  return ParsedCandidateQuestion(
    localId: localId,
    type: QuestionType.single,
    stem: stem,
    options: options,
    correctAnswers: correctAnswers,
    explanation: explanation,
    moduleId: moduleId,
    suggestedModuleName: suggestedModuleName,
    knowledgePoints: knowledgePoints,
    answerSource: answerSource,
    aiEnriched: aiEnriched,
    contentHash: hash,
    normalizedStem: normalizeStemForWarning(stem),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Database db;
  late AppController controller;

  setUp(() async {
    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    controller = AppController.create(db: db);
    await controller.refreshDashboard();
  });

  tearDown(() async {
    controller.dispose();
    if (db.isOpen) {
      await db.close();
    }
  });

  Future<void> pumpUntilFound(
    WidgetTester tester,
    Finder finder, {
    int maxAttempts = 40,
  }) async {
    for (var i = 0; i < maxAttempts; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (finder.evaluate().isNotEmpty) {
        return;
      }
    }
  }

  testWidgets(
      'QuestionEditScreen remaps non-contiguous options A/C answer C to B on save',
      (WidgetTester tester) async {
    const options = [
      QuestionOption(key: 'A', text: '选项甲'),
      QuestionOption(key: 'C', text: '选项丙'),
    ];
    final question = Question(
      id: 'q-gap-1',
      packId: 'p-1',
      type: QuestionType.single,
      stem: '测试非连续选项键保存',
      options: options,
      correctAnswers: const ['C'],
      explanation: '原解析',
      moduleId: DatabaseHelper.fallbackModuleId,
      knowledgePoints: const ['测试考点'],
      source: QuestionSource.imported,
      answerSource: AnswerSource.provided,
      aiEnriched: true,
      inBank: true,
      contentHash: computeContentHash(
        type: QuestionType.single,
        stem: '测试非连续选项键保存',
        options: options,
      ),
      createdAt: 1,
      updatedAt: 1,
    );

    Question? savedResult;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  savedResult = await Navigator.of(context).push<Question>(
                    MaterialPageRoute<Question>(
                      builder: (_) => QuestionEditScreen(
                        controller: controller,
                        question: question,
                        persistToDb: false,
                      ),
                    ),
                  );
                },
                child: const Text('打开编辑'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开编辑'));
    await tester.pumpAndSettle();

    // Options are normalized to contiguous A/B in the editor UI.
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('C'), findsNothing);

    await tester.tap(find.text('应用修改'));
    await tester.pumpAndSettle();

    expect(savedResult, isNotNull);
    expect(savedResult!.options.map((o) => o.key).toList(), ['A', 'B']);
    expect(savedResult!.options[1].text, '选项丙');
    expect(savedResult!.correctAnswers, ['B']);
    expect(savedResult!.answerSource, AnswerSource.provided);
    expect(savedResult!.answerSource, isNot(AnswerSource.missing));
  });

  testWidgets(
      'BankScreen rename module dialog disposes controller cleanly across pop animation',
      (WidgetTester tester) async {
    final created = await tester.runAsync(
      () => controller.questionRepo.addModule('自定义旧名'),
    );
    expect(created, isNotNull);
    await tester.runAsync(() => controller.refreshDashboard());

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: BankScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    final manageModulesChip = find.text('管理模块');
    await tester.ensureVisible(manageModulesChip);
    await tester.pumpAndSettle();
    await tester.tap(manageModulesChip);
    await tester.pumpAndSettle();

    final renameButtons = find.byTooltip('重命名');
    await tester.scrollUntilVisible(
      renameButtons,
      200,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      ),
    );
    expect(renameButtons, findsOneWidget);
    await tester.tap(renameButtons);
    await tester.pumpAndSettle();

    expect(find.text('重命名模块'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '自定义新名',
    );
    await tester.tap(find.text('保存'));

    // Step explicitly through dismissal animation frames to catch any
    // "TextEditingController was used after being disposed" error.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('重命名模块'), findsNothing);
    final renamedFinder = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('自定义新名'),
    );
    await pumpUntilFound(tester, renamedFinder);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(renamedFinder, findsOneWidget);

    final modules = await tester.runAsync(
      () => controller.questionRepo.getModules(),
    );
    expect(modules!.any((m) => m.name == '自定义新名'), isTrue);
  });

  group('ImportFlowScreen.mergeStructuredMetadata', () {
    test('matches identical stems with distinct options by exact contentHash',
        () {
      const stem = '下列关于中国特色社会主义的表述正确的是';
      const opts1 = [
        QuestionOption(key: 'A', text: '选项一A'),
        QuestionOption(key: 'B', text: '选项一B'),
      ];
      const opts2 = [
        QuestionOption(key: 'A', text: '选项二A'),
        QuestionOption(key: 'B', text: '选项二B'),
      ];

      final orig1 = _candidate(
        localId: 'orig-1',
        stem: stem,
        options: opts1,
      );
      final orig2 = _candidate(
        localId: 'orig-2',
        stem: stem,
        options: opts2,
      );

      final enriched1 = _candidate(
        localId: 'enr-1',
        stem: stem,
        options: opts1,
        moduleId: 'mod-1',
        suggestedModuleName: '模块一',
        knowledgePoints: const ['考点一'],
        explanation: '解析一',
        correctAnswers: const ['A'],
        answerSource: AnswerSource.aiInferred,
        aiEnriched: true,
      );
      final enriched2 = _candidate(
        localId: 'enr-2',
        stem: stem,
        options: opts2,
        moduleId: 'mod-2',
        suggestedModuleName: '模块二',
        knowledgePoints: const ['考点二'],
        explanation: '解析二',
        correctAnswers: const ['B'],
        answerSource: AnswerSource.aiInferred,
        aiEnriched: true,
      );

      final merged = ImportFlowScreen.mergeStructuredMetadata(
        [orig1, orig2],
        [enriched1, enriched2],
      );

      expect(merged.length, 2);
      expect(merged[0].moduleId, 'mod-1');
      expect(merged[0].knowledgePoints, ['考点一']);
      expect(merged[0].explanation, '解析一');
      expect(merged[0].correctAnswers, ['A']);

      expect(merged[1].moduleId, 'mod-2');
      expect(merged[1].knowledgePoints, ['考点二']);
      expect(merged[1].explanation, '解析二');
      expect(merged[1].correctAnswers, ['B']);
    });

    test(
        'does not cross-contaminate second duplicate-stem row when only first matches hash',
        () {
      const stem = '同一题干不同选项';
      const opts1 = [
        QuestionOption(key: 'A', text: '第一组A'),
        QuestionOption(key: 'B', text: '第一组B'),
      ];
      const opts2 = [
        QuestionOption(key: 'A', text: '第二组A'),
        QuestionOption(key: 'B', text: '第二组B'),
      ];

      final orig1 = _candidate(localId: 'o1', stem: stem, options: opts1);
      final orig2 = _candidate(localId: 'o2', stem: stem, options: opts2);
      final enriched1 = _candidate(
        localId: 'e1',
        stem: stem,
        options: opts1,
        moduleId: 'mod-1',
        knowledgePoints: const ['考点一'],
        explanation: '解析一',
        correctAnswers: const ['A'],
        answerSource: AnswerSource.aiInferred,
        aiEnriched: true,
      );

      final merged = ImportFlowScreen.mergeStructuredMetadata(
        [orig1, orig2],
        [enriched1],
      );

      expect(merged[0].moduleId, 'mod-1');
      expect(merged[0].aiEnriched, isTrue);

      expect(merged[1].moduleId, '');
      expect(merged[1].knowledgePoints, isEmpty);
      expect(merged[1].explanation, '');
      expect(merged[1].correctAnswers, isEmpty);
      expect(merged[1].aiEnriched, isFalse);
    });

    test('falls back to normalizedStem only when unmatched and unique', () {
      const opts = [
        QuestionOption(key: 'A', text: 'A'),
        QuestionOption(key: 'B', text: 'B'),
      ];
      final uniqueOrig = _candidate(
        localId: 'u1',
        stem: '唯一题干示例？',
        options: opts,
        overrideHash: 'hash-orig',
      );
      final uniqueEnriched = _candidate(
        localId: 'ue1',
        stem: '唯一题干示例?',
        options: opts,
        overrideHash: 'hash-enriched-diff',
        moduleId: 'mod-unique',
        explanation: '唯一解析',
        aiEnriched: true,
      );

      final mergedUnique = ImportFlowScreen.mergeStructuredMetadata(
        [uniqueOrig],
        [uniqueEnriched],
      );
      expect(mergedUnique.single.moduleId, 'mod-unique');
      expect(mergedUnique.single.explanation, '唯一解析');

      final ambOrig = _candidate(
        localId: 'a1',
        stem: '歧义题干',
        options: opts,
        overrideHash: 'hash-unmatched',
      );
      final ambEnriched1 = _candidate(
        localId: 'ae1',
        stem: '歧义题干',
        options: opts,
        overrideHash: 'hash-a',
        explanation: '解析A',
        aiEnriched: true,
      );
      final ambEnriched2 = _candidate(
        localId: 'ae2',
        stem: '歧义题干',
        options: opts,
        overrideHash: 'hash-b',
        explanation: '解析B',
        aiEnriched: true,
      );

      final mergedAmbiguous = ImportFlowScreen.mergeStructuredMetadata(
        [ambOrig],
        [ambEnriched1, ambEnriched2],
      );
      expect(mergedAmbiguous.single.explanation, '');
      expect(mergedAmbiguous.single.aiEnriched, isFalse);
    });
  });

  Future<void> seedUnenrichedQuestion(AppController targetController) async {
    await targetController.questionRepo.createPack(
      const QuestionPack(
        id: 'pack-unenriched',
        name: '待补全测试包',
        sourceType: 'txt',
        createdAt: 1,
      ),
    );
    const opts = [
      QuestionOption(key: 'A', text: '选项A'),
      QuestionOption(key: 'B', text: '选项B'),
    ];
    await targetController.questionRepo.insertQuestions([
      Question(
        id: 'q-unenriched-1',
        packId: 'pack-unenriched',
        type: QuestionType.single,
        stem: '待补全测试题干',
        options: opts,
        correctAnswers: const [],
        explanation: '',
        moduleId: DatabaseHelper.fallbackModuleId,
        knowledgePoints: const [],
        source: QuestionSource.imported,
        answerSource: AnswerSource.missing,
        aiEnriched: false,
        inBank: true,
        contentHash: computeContentHash(
          type: QuestionType.single,
          stem: '待补全测试题干',
          options: opts,
        ),
        createdAt: 1,
        updatedAt: 1,
      ),
    ]);
    await targetController.settingsRepo.save(targetController.settings);
    await targetController.refreshDashboard();
  }

  testWidgets(
      'BankScreen batch AI enrich reports errors via SnackBar and dismisses dialog if unmounted',
      (WidgetTester tester) async {
    final testSettings = AppSettings.defaults().copyWith(apiKey: 'sk-test');
    final customController = _buildControllerWithOrganizer(
      db: db,
      initialSettings: testSettings,
      onEnrich: () async => throw StateError('SQLite disk error'),
    );
    addTearDown(customController.dispose);

    await tester.runAsync(() => seedUnenrichedQuestion(customController));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: BankScreen(controller: customController),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('批量操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 补全未整理/缺答案题'));
    await pumpUntilFound(tester, find.textContaining('AI 补全失败'));
    await tester.pumpAndSettle();

    expect(find.textContaining('AI 补全失败'), findsOneWidget);
    expect(find.textContaining('SQLite disk error'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'BankScreen batch AI enrich dismisses root dialog cleanly when BankScreen unmounts mid-flight',
      (WidgetTester tester) async {
    final completer = Completer<({int enriched, int failed})>();
    final testSettings = AppSettings.defaults().copyWith(apiKey: 'sk-test');
    final customController = _buildControllerWithOrganizer(
      db: db,
      initialSettings: testSettings,
      onEnrich: () => completer.future,
    );
    addTearDown(customController.dispose);

    await tester.runAsync(() => seedUnenrichedQuestion(customController));

    final showBank = ValueNotifier<bool>(true);
    addTearDown(showBank.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ValueListenableBuilder<bool>(
          valueListenable: showBank,
          builder: (_, visible, _) => visible
              ? BankScreen(controller: customController)
              : const Scaffold(body: Text('已离开题库')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('批量操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 补全未整理/缺答案题'));
    await pumpUntilFound(tester, find.byType(AlertDialog));
    expect(find.byType(AlertDialog), findsOneWidget);

    // Swap out BankScreen so it unmounts while the root dialog is still open.
    showBank.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsOneWidget);

    // Complete enrichment after unmount: root dialog must be dismissed cleanly.
    completer.complete((enriched: 1, failed: 0));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('已离开题库'), findsOneWidget);
  });
}
