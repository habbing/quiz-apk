import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/backup_service.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/data/exam_repository.dart';
import 'package:politics_quiz_app/data/mistake_repository.dart';
import 'package:politics_quiz_app/data/question_repository.dart';
import 'package:politics_quiz_app/data/session_repository.dart';
import 'package:politics_quiz_app/data/settings_repository.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/services/ai_import_organizer.dart';
import 'package:politics_quiz_app/services/ai_similar_service.dart';
import 'package:politics_quiz_app/services/exam_engine.dart';
import 'package:politics_quiz_app/services/local_question_parser.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';
import 'package:politics_quiz_app/services/text_extractor.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
import 'package:politics_quiz_app/ui/screens/exam_taking_screen.dart';
import 'package:politics_quiz_app/ui/theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

class _FailingUpsertMistakeRepository extends MistakeRepository {
  _FailingUpsertMistakeRepository(super.db);

  @override
  Future<void> upsertRecord(MistakeRecord record) async {
    throw StateError('simulated mistake upsert failure');
  }
}

AppController _buildController(Database db, MistakeRepository mistakeRepo) {
  final questionRepo = QuestionRepository(db);
  final examRepo = ExamRepository(db);
  final sessionRepo = SessionRepository(db);
  final settingsRepo = SettingsRepository(db);
  final backupService = BackupService(db);
  final textExtractor = TextExtractor();
  const localParser = LocalQuestionParser();
  final aiClient = OpenAiCompatClient();
  final aiImportOrganizer = AiImportOrganizer(
    localParser: localParser,
    aiClient: aiClient,
    questionRepo: questionRepo,
    sessionRepo: sessionRepo,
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
    aiImportOrganizer: aiImportOrganizer,
    examEngine: examEngine,
    aiSimilarService: aiSimilarService,
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('Theme WCAG contrast tokens', () {
    test('AppTheme.light() semantic on-colors and hero stops meet >= 4.5:1', () {
      final theme = AppTheme.light();
      final scheme = theme.colorScheme;
      final semantics = theme.extension<QuizSemanticColors>()!;
      expect(
        _contrastRatio(semantics.onWarning, semantics.warning),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(semantics.onSingleChoice, semantics.singleChoice),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(semantics.onMultipleChoice, semantics.multipleChoice),
        greaterThanOrEqualTo(4.5),
      );
      for (final stop in AppTheme.scoreHeroLightGradient) {
        expect(
          _contrastRatio(Colors.white, stop),
          greaterThanOrEqualTo(4.5),
        );
      }
      final disabledFilledBg = Color.alphaBlend(
        scheme.onSurface.withValues(alpha: 0.12),
        scheme.surface,
      );
      expect(
        _contrastRatio(scheme.onSurfaceVariant, disabledFilledBg),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('AppTheme.dark() semantic on-colors and hero stops meet >= 4.5:1', () {
      final theme = AppTheme.dark();
      final scheme = theme.colorScheme;
      final semantics = theme.extension<QuizSemanticColors>()!;
      expect(
        _contrastRatio(semantics.onWarning, semantics.warning),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(semantics.onSingleChoice, semantics.singleChoice),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(semantics.onMultipleChoice, semantics.multipleChoice),
        greaterThanOrEqualTo(4.5),
      );
      for (final stop in AppTheme.scoreHeroDarkGradient) {
        expect(
          _contrastRatio(Colors.white, stop),
          greaterThanOrEqualTo(4.5),
        );
      }
      final disabledFilledBg = Color.alphaBlend(
        scheme.onSurface.withValues(alpha: 0.12),
        scheme.surface,
      );
      expect(
        _contrastRatio(scheme.onSurfaceVariant, disabledFilledBg),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('ExamTakingScreen dark-mode & partial-failure safety', () {
    late Database db;
    AppController? controller;

    setUp(() async {
      db = await DatabaseHelper.open(
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      controller?.dispose();
      controller = null;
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
      'renders in dark mode and uses onSingleChoice for selected badge',
      (WidgetTester tester) async {
        final ctrl = AppController.create(db: db);
        controller = ctrl;
        final paper = (await tester.runAsync(() async {
          await ctrl.seedSamplePackIfEmpty();
          final generated = await ctrl.examEngine.generateSimulationExam(
            settings: ctrl.settings,
          );
          await ctrl.examRepo.savePaper(generated.paper);
          return generated.paper;
        }))!;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: ThemeMode.dark,
            home: ExamTakingScreen(
              controller: ctrl,
              paperId: paper.id,
            ),
          ),
        );
        await pumpUntilFound(tester, find.text('1 / 12'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        await tester.tap(find.text('A').first);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );

        final badgeText = tester.widget<Text>(find.text('A').first);
        expect(badgeText.style?.color, QuizSemanticColors.dark.onSingleChoice);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'keeps paper submitted when mistake upsert fails after savePaper',
      (WidgetTester tester) async {
        final ctrl = _buildController(
          db,
          _FailingUpsertMistakeRepository(db),
        );
        controller = ctrl;
        final paper = (await tester.runAsync(() async {
          await ctrl.seedSamplePackIfEmpty();
          final generated = await ctrl.examEngine.generateSimulationExam(
            settings: ctrl.settings,
          );
          await ctrl.examRepo.savePaper(generated.paper);
          return generated.paper;
        }))!;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: ExamTakingScreen(
              controller: ctrl,
              paperId: paper.id,
            ),
          ),
        );
        await pumpUntilFound(tester, find.text('1 / 12'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('交卷'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('仍然交卷'));
        await tester.pump();
        await pumpUntilFound(tester, find.text('正确率'));
        await tester.pumpAndSettle();

        expect(find.text('考试报告与解析'), findsOneWidget);
        expect(find.textContaining('试卷已交卷，但错题记录同步出现异常'), findsOneWidget);

        final persisted = await tester.runAsync(
          () => ctrl.examRepo.getPaperById(paper.id),
        );
        expect(persisted?.status, ExamPaperStatus.submitted);
      },
    );
  });
}
