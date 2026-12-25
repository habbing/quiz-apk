import 'dart:async';
import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/models/ai_similar.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
import 'package:politics_quiz_app/ui/screens/exam_result_screen.dart';
import 'package:politics_quiz_app/ui/screens/mistake_detail_screen.dart';
import 'package:politics_quiz_app/ui/screens/mistakes_screen.dart';
import 'package:politics_quiz_app/ui/screens/settings_screen.dart';
import 'package:politics_quiz_app/ui/screens/similar_studio_screen.dart';
import 'package:politics_quiz_app/ui/theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Database db;
  late AppController controller;
  late String moduleId;
  late Completer<http.Response>? aiCompleter;

  setUp(() async {
    aiCompleter = null;
    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    final mockHttp = MockClient((request) async {
      if (aiCompleter != null) {
        return aiCompleter!.future;
      }
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '【错因剖析】测试深度拆解结果'},
            },
          ],
        }),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });
    controller = AppController.create(
      db: db,
      aiClient: OpenAiCompatClient(httpClient: mockHttp),
    );
    await controller.refreshDashboard();
    moduleId = controller.modules.first.id;
  });

  tearDown(() async {
    controller.dispose();
    if (db.isOpen) {
      await db.close();
    }
  });

  Widget wrap(Widget child, {ThemeData? theme}) {
    return MaterialApp(
      theme: theme ?? AppTheme.light(),
      home: child,
    );
  }

  Future<void> pumpUntilFound(
    WidgetTester tester,
    Finder finder, {
    int maxAttempts = 50,
  }) async {
    for (var i = 0; i < maxAttempts; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 40));
      if (finder.evaluate().isNotEmpty) return;
    }
  }

  Future<Question> seedQuestion({
    required String id,
    required String stem,
    bool inBank = true,
    List<String> kps = const ['物质观'],
    QuestionSource source = QuestionSource.imported,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final q = Question(
      id: id,
      packId: inBank ? 'pack_test' : 'pack_ai_ephemeral',
      type: QuestionType.single,
      stem: stem,
      options: const [
        QuestionOption(key: 'A', text: '选项A正确'),
        QuestionOption(key: 'B', text: '选项B错误'),
        QuestionOption(key: 'C', text: '选项C干扰'),
        QuestionOption(key: 'D', text: '选项D干扰'),
      ],
      correctAnswers: const ['A'],
      explanation: '这是测试解析内容',
      moduleId: moduleId,
      knowledgePoints: kps,
      source: source,
      answerSource: AnswerSource.provided,
      aiEnriched: false,
      inBank: inBank,
      contentHash: 'hash_$id',
      createdAt: now,
      updatedAt: now,
    );
    await controller.questionRepo.insertQuestions([q]);
    return q;
  }

  Future<void> seedMistake({
    required String qId,
    int wrongCount = 2,
    List<String> lastWrongChoices = const ['B'],
    MistakeStatus status = MistakeStatus.active,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await controller.mistakeRepo.upsertRecord(
      MistakeRecord(
        questionId: qId,
        wrongCount: wrongCount,
        correctStreak: 0,
        lastWrongChoices: lastWrongChoices,
        status: status,
        note: '',
        aiDeepAnalysis: '',
        firstWrongAt: now - 1000,
        lastWrongAt: now,
      ),
    );
  }

  testWidgets('MistakesScreen displays stats, weak KP chip, AI临时题 badge, and multi-select bar',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      await seedQuestion(
        id: 'q_ephemeral',
        stem: 'AI 临时题测试题干',
        inBank: false,
        kps: const ['矛盾特殊性'],
        source: QuestionSource.aiGenerated,
      );
      await seedMistake(qId: 'q_ephemeral', wrongCount: 3);
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(wrap(MistakesScreen(controller: controller)));
    await pumpUntilFound(tester, find.text('AI 临时题测试题干'));
    await tester.pumpAndSettle();

    expect(find.text('AI临时题'), findsOneWidget);
    expect(find.textContaining('矛盾特殊性 · 错3次'), findsOneWidget);

    // Enter multi-select mode and select the item
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 临时题测试题干'));
    await tester.pumpAndSettle();

    expect(find.text('重做选中错题 (1)'), findsOneWidget);
    expect(find.text('AI 整理类似题 (1)'), findsOneWidget);
  });

  testWidgets(
      'MistakesScreen renders sort row and multi-select bar without overflow at 360dp and 1.2x text scale',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await seedQuestion(
        id: 'q_narrow',
        stem: '窄屏布局测试题干',
        kps: const ['矛盾特殊性'],
      );
      await seedMistake(qId: 'q_narrow', wrongCount: 2);
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: MistakesScreen(controller: controller),
          ),
        ),
      ),
    );
    await pumpUntilFound(tester, find.text('窄屏布局测试题干'));
    await tester.pumpAndSettle();

    // Activate a filter so the sort row displays the conditional 重置 button.
    final weakKpChip = find.textContaining('矛盾特殊性 · 错2次');
    await tester.ensureVisible(weakKpChip);
    await tester.tap(weakKpChip);
    await pumpUntilFound(tester, find.text('重置'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('重置'), findsOneWidget);

    // Confirm the sort row is horizontally scrollable and 重置 is reachable.
    final sortScroll = find.ancestor(
      of: find.text('排序：'),
      matching: find.byType(SingleChildScrollView),
    );
    expect(sortScroll, findsOneWidget);
    await tester.ensureVisible(find.text('重置'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Enter multi-select mode and select the item to reveal bottom bar buttons.
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('窄屏布局测试题干'));
    await tester.tap(find.text('窄屏布局测试题干'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final redoLabel = find.text('重做选中错题 (1)');
    final similarLabel = find.text('AI 整理类似题 (1)');
    expect(redoLabel, findsOneWidget);
    expect(similarLabel, findsOneWidget);

    final redoParagraph = tester.renderObject<RenderParagraph>(redoLabel);
    final similarParagraph = tester.renderObject<RenderParagraph>(similarLabel);
    expect(redoParagraph.didExceedMaxLines, isFalse);
    expect(
      redoParagraph
          .getBoxesForSelection(
            const TextSelection(
              baseOffset: 0,
              extentOffset: '重做选中错题 (1)'.length,
            ),
          )
          .map((box) => box.top)
          .toSet()
          .length,
      1,
    );
    expect(similarParagraph.didExceedMaxLines, isFalse);
    expect(
      similarParagraph
          .getBoxesForSelection(
            const TextSelection(
              baseOffset: 0,
              extentOffset: 'AI 整理类似题 (1)'.length,
            ),
          )
          .map((box) => box.top)
          .toSet()
          .length,
      1,
    );

    // Verify neither action button expands vertically beyond single-line height.
    final redoButtonSize = tester.getSize(
      find.ancestor(of: redoLabel, matching: find.bySubtype<OutlinedButton>()),
    );
    final similarButtonSize = tester.getSize(
      find.ancestor(of: similarLabel, matching: find.bySubtype<FilledButton>()),
    );
    expect(redoButtonSize.height, lessThanOrEqualTo(48.5));
    expect(similarButtonSize.height, lessThanOrEqualTo(48.5));
  });

  testWidgets('MistakeDetailScreen preserves concurrent note edit when AI deep analysis completes and promotes AI临时题',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        AppSettings.defaults().copyWith(apiKey: 'sk-test-key'),
      );
      await seedQuestion(
        id: 'q_detail_1',
        stem: '详细页错题题干',
        inBank: false,
        source: QuestionSource.aiGenerated,
      );
      await seedMistake(
        qId: 'q_detail_1',
        wrongCount: 2,
        lastWrongChoices: const ['B'],
      );
      await controller.refreshDashboard();
    });

    aiCompleter = Completer<http.Response>();

    await tester.pumpWidget(
      wrap(
        MistakeDetailScreen(
          controller: controller,
          questionId: 'q_detail_1',
        ),
        theme: AppTheme.dark(),
      ),
    );
    await pumpUntilFound(tester, find.text('详细页错题题干'));
    await tester.pumpAndSettle();

    expect(find.text('上次错选'), findsOneWidget);
    expect(find.text('正确答案'), findsOneWidget);

    // Start AI deep analysis (in-flight)
    await tester.scrollUntilVisible(
      find.text('AI 深度拆解易错点'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('AI 深度拆解易错点'));
    await tester.tap(find.text('AI 深度拆解易错点'));
    await tester.pump();

    // While AI is in flight, edit and save personal note
    await tester.scrollUntilVisible(
      find.text('保存笔记'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(find.byType(TextField), '我的并发测试笔记');
    await tester.tap(find.text('保存笔记'));
    await pumpUntilFound(tester, find.text('笔记已保存'));

    // Now complete AI response
    aiCompleter!.complete(
      http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '【错因剖析】并发保留测试'},
            },
          ],
        }),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    await pumpUntilFound(tester, find.text('【错因剖析】并发保留测试'));
    await tester.pumpAndSettle();

    // Both note and AI analysis are preserved in UI and SQLite
    expect(find.text('我的并发测试笔记'), findsOneWidget);
    expect(find.text('【错因剖析】并发保留测试'), findsOneWidget);

    final dbMistake = await tester.runAsync(
      () => controller.mistakeRepo.getByQuestionId('q_detail_1'),
    );
    expect(dbMistake?.note, '我的并发测试笔记');
    expect(dbMistake?.aiDeepAnalysis, '【错因剖析】并发保留测试');

    // Scroll back up and promote AI临时题 to formal bank
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存到正式题库'));
    await pumpUntilFound(tester, find.text('已保存到正式题库，原有作答与错题记录已保留'));

    final promoted = await tester.runAsync(
      () => controller.questionRepo.getQuestionById('q_detail_1'),
    );
    expect(promoted?.inBank, isTrue);
  });

  testWidgets('SimilarStudioScreen is spoiler-free by default, defaults saveAiToBank unchecked, and persists AI session',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final src = await seedQuestion(
        id: 'q_src',
        stem: '源错题：物质的唯一特性',
        kps: const ['物质观'],
      );
      await seedQuestion(
        id: 'q_local_unseen',
        stem: '题库同考点未做题：客观实在性',
        kps: const ['物质观'],
      );
      await controller.sessionRepo.saveSimilarSession(
        AiSimilarSession(
          id: 'sim_persisted',
          sourceQuestionIds: [src.id],
          userPrompt: '专攻易混概念',
          candidates: const [
            SimilarCandidate(
              id: 'cand_1',
              source: 'ai_generated',
              type: QuestionType.single,
              stem: 'AI 候选题题干测试',
              options: [
                QuestionOption(key: 'A', text: '候选A'),
                QuestionOption(key: 'B', text: '候选B'),
              ],
              correctAnswers: ['A'],
              explanation: '剧透解析不应默认出现',
              moduleId: 'mod_mayuan',
              moduleName: '马原',
              targetKnowledgePoint: '物质观',
              similarityReason: '考查同考点辨析',
              knowledgePoints: ['物质观'],
              selected: true,
            ),
          ],
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(
      wrap(
        SimilarStudioScreen(
          controller: controller,
          initialMistakeQuestionIds: const ['q_src'],
        ),
      ),
    );
    await pumpUntilFound(tester, find.text('AI 生成类似题 (1)'));
    await tester.pumpAndSettle();

    // Scroll to candidate card
    await tester.scrollUntilVisible(
      find.text('AI 候选题题干测试'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    // Spoiler-free: answer and explanation MUST be hidden by default
    expect(find.textContaining('剧透解析不应默认出现'), findsNothing);
    expect(find.textContaining('参考答案：'), findsNothing);

    // Checkbox saveAiToBank defaults to unchecked
    final saveBox = tester.widget<Checkbox>(
      find.descendant(
        of: find.widgetWithText(CheckboxListTile, '同时将选中的 AI 题保存到正式题库'),
        matching: find.byType(Checkbox),
      ),
    );
    expect(saveBox.value, isFalse);

    // Tap 预览答案 -> reveals answer and explanation
    await tester.scrollUntilVisible(
      find.text('预览答案'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('预览答案'));
    await tester.pumpAndSettle();
    expect(find.textContaining('剧透解析不应默认出现'), findsOneWidget);
    expect(find.text('参考答案：A'), findsOneWidget);

    // Switch to Tab 2: zero-API local unpracticed match
    await tester.scrollUntilVisible(
      find.text('题库同考点未做题 (1)'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('题库同考点未做题 (1)'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('题库同考点未做题：客观实在性'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('题库同考点未做题：客观实在性'), findsOneWidget);
    // Tab 2 is also spoiler-free
    expect(find.textContaining('这是测试解析内容'), findsNothing);
  });

  testWidgets('SettingsScreen displays API-key backup warning before export and saves presets',
      (WidgetTester tester) async {
    await tester.pumpWidget(wrap(SettingsScreen(controller: controller)));
    await tester.pumpAndSettle();

    // Switch preset to Kimi
    await tester.tap(find.text('Kimi (Moonshot)'));
    await tester.pumpAndSettle();
    expect(find.text('https://api.moonshot.cn/v1'), findsOneWidget);
    expect(find.text('moonshot-v1-8k'), findsOneWidget);

    // Scroll to backup section and verify inline API key warning
    await tester.scrollUntilVisible(
      find.text('导出 JSON 备份'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('API Key（明文）'), findsOneWidget);

    // Tap export -> confirmation dialog explicitly warns about API Key
    await tester.ensureVisible(find.text('导出 JSON 备份'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出 JSON 备份'));
    await tester.pumpAndSettle();
    expect(find.text('导出 JSON 备份提示'), findsOneWidget);
    expect(find.textContaining('包含您的明文 API Key'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('ExamResultScreen CTA opens SimilarStudioScreen when callback is null',
      (WidgetTester tester) async {
    late ExamPaper paper;
    await tester.runAsync(() async {
      final q = await seedQuestion(id: 'q_res', stem: '报告跳转测试题');
      final created = await controller.examEngine.createPaperFromQuestions(
        title: '测试报告卷',
        questions: [q],
        settings: controller.settings,
      );
      await controller.examRepo.savePaper(created);
      final submitted = await controller.examEngine.submitExam(
        paper: created,
        settings: controller.settings,
      );
      paper = submitted.submittedPaper;
    });

    await tester.pumpWidget(
      wrap(
        ExamResultScreen(
          controller: controller,
          paperId: paper.id,
        ),
      ),
    );
    await pumpUntilFound(tester, find.text('针对本次错题，AI 整理类似题'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('针对本次错题，AI 整理类似题'));
    await pumpUntilFound(tester, find.text('源错题与薄弱考点（1 题）'));
    await tester.pumpAndSettle();

    expect(find.text('AI 同类题工作室'), findsOneWidget);
    expect(find.textContaining('报告跳转测试题'), findsOneWidget);
  });
}
