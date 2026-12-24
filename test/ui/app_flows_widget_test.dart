import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/main.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Database db;
  late AppController controller;
  late List<http.Request> recordedRequests;
  late http.Response Function(http.Request request) mockHttpHandler;

  setUp(() async {
    recordedRequests = <http.Request>[];
    mockHttpHandler = (_) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '{"items": []}'},
              },
            ],
          }),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );

    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    final mockHttp = MockClient((request) async {
      recordedRequests.add(request);
      return mockHttpHandler(request);
    });
    controller = AppController.create(
      db: db,
      aiClient: OpenAiCompatClient(httpClient: mockHttp),
    );
    await controller.refreshDashboard();
  });

  tearDown(() async {
    controller.dispose();
    if (db.isOpen) {
      await db.close();
    }
  });

  /// Yields out of FakeAsync so sqflite_common_ffi background futures settle
  /// cleanly without tripping sqflite's 10s lock watchdog.
  Future<void> pumpUntilFound(
    WidgetTester tester,
    Finder finder, {
    int maxAttempts = 60,
  }) async {
    for (var i = 0; i < maxAttempts; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 40));
      if (finder.evaluate().isNotEmpty && !controller.isLoading) {
        return;
      }
    }
  }

  /// Drains pending sqflite_common_ffi work and spinners triggered by route pops
  /// or tab switches before calling pumpAndSettle().
  Future<void> pumpUntilDbIdle(
    WidgetTester tester, {
    Finder? alsoWaitFor,
    int maxAttempts = 80,
  }) async {
    for (var i = 0; i < maxAttempts; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 40));
      final waitingForTarget =
          alsoWaitFor != null && alsoWaitFor.evaluate().isEmpty;
      final hasSpinner =
          find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      if (!waitingForTarget && !controller.isLoading && !hasSpinner) {
        return;
      }
    }
  }

  ScrollableState? findPageScrollableState(WidgetTester tester) {
    final listViews = find.byType(ListView);
    if (listViews.evaluate().isNotEmpty) {
      final inner = find.descendant(
        of: listViews.last,
        matching: find.byType(Scrollable),
      );
      if (inner.evaluate().isNotEmpty) {
        return tester.state<ScrollableState>(inner.first);
      }
    }
    return null;
  }

  Future<void> scrollIntoView(
    WidgetTester tester,
    Finder target, {
    double delta = 220,
    int maxScrolls = 25,
  }) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    final scrollableState = findPageScrollableState(tester);
    if (scrollableState != null) {
      final position = scrollableState.position;
      for (var i = 0; i < maxScrolls && target.evaluate().isEmpty; i++) {
        final next = (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if (next == position.pixels) break;
        position.jumpTo(next);
        await tester.pumpAndSettle();
      }
      for (var i = 0; i < maxScrolls && target.evaluate().isEmpty; i++) {
        final next = (position.pixels - delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if (next == position.pixels) break;
        position.jumpTo(next);
        await tester.pumpAndSettle();
      }
    }
    if (target.evaluate().isNotEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
  }

  Future<void> scrollToAndTap(
    WidgetTester tester,
    Finder target, {
    double delta = 220,
    int maxScrolls = 25,
  }) async {
    await scrollIntoView(
      tester,
      target,
      delta: delta,
      maxScrolls: maxScrolls,
    );
    await tester.tap(target);
  }

  Future<void> seedFormalQuestions(List<Question> questions) async {
    const pack = QuestionPack(
      id: 'pack_e2e',
      name: '端到端测试题包',
      sourceType: 'imported',
      createdAt: 1000,
    );
    await controller.questionRepo.createPack(pack);
    await controller.questionRepo.insertQuestions(questions);
    await controller.refreshDashboard();
  }

  testWidgets('Journey 1: paste import parses 2 MCQs offline and updates formal bank count',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      await controller.seedSamplePackIfEmpty();
      await controller.refreshDashboard();
    });
    final initialCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    expect(initialCount, 12);

    await tester.pumpWidget(PoliticsQuizApp(controller: controller));
    await pumpUntilFound(tester, find.text('正式题库总量'));
    await tester.pumpAndSettle();
    expect(find.text('12'), findsOneWidget);

    // Switch to 题库 tab -> tap 粘贴文字
    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('题库')));
    await pumpUntilFound(tester, find.text('粘贴文字'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('粘贴文字'));
    await tester.pumpAndSettle();
    expect(find.text('粘贴文字导入'), findsOneWidget);

    const pastedText = '''
1. （单选）辩证唯物主义认为，世界统一于（ ）。
A. 精神
B. 物质
C. 理念
D. 意志
答案：Ｂ
解析：辩证唯物主义主张世界统一于物质。

2. （多选）下列属于新民主主义革命三大法宝的有（ ）。
A. 统一战线
B. 武装斗争
C. 党的建设
D. 独立自主
答案：ＣＢＡ
解析：三大法宝是统一战线、武装斗争、党的建设。
''';

    await tester.enterText(
      find.widgetWithText(TextField, '粘贴题目文本（仅支持单选/多选）'),
      pastedText,
    );
    await tester.pumpAndSettle();

    // No API key configured -> local offline parse runs immediately.
    await scrollToAndTap(tester, find.text('开始整理'));
    await pumpUntilFound(tester, find.text('导入预览确认'));
    await tester.pumpAndSettle();

    expect(find.text('单选 1 道'), findsOneWidget);
    expect(find.text('多选 1 道'), findsOneWidget);
    expect(find.text('确认入库（2 道）'), findsOneWidget);
    expect(find.textContaining('辩证唯物主义认为，世界统一于'), findsOneWidget);
    expect(find.text('答案：B'), findsOneWidget);
    await scrollIntoView(tester, find.textContaining('三大法宝的有'));
    expect(find.textContaining('三大法宝的有'), findsOneWidget);
    expect(find.text('答案：ABC'), findsOneWidget);

    await tester.tap(find.text('确认入库（2 道）'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('题库管理'));
    await tester.pumpAndSettle();

    final afterCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    expect(afterCount, initialCount! + 2);
    expect(recordedRequests, isEmpty);

    // Switch back to 刷题 dashboard and confirm KPI reflects 14 formal questions.
    await tester.tap(find.descendant(of: navBar, matching: find.text('刷题')));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('14'));
    await tester.pumpAndSettle();
    expect(find.text('14'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Journey 2: exam is spoiler-free, warns on unanswered, grades shuffled exact-match strictly, and captures active mistake',
      (WidgetTester tester) async {
    final moduleId = controller.modules.first.id;
    const singleStem = 'E2E单选题：检验认识真理性的唯一标准是（ ）。';
    const multiStem = 'E2E多选题：毛泽东思想活的灵魂包括（ ）。';
    const singleExplanation = 'E2E独有解析标记_单选_实践标准';
    const multiExplanation = 'E2E独有解析标记_多选_活的灵魂';

    await tester.runAsync(() async {
      await controller.updateSettings(
        AppSettings.defaults().copyWith(
          defaultShuffleOptions: true,
          autoNextOnSingle: false,
          defaultSingleScore: 1.0,
          defaultMultiScore: 2.0,
        ),
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final singleQ = Question(
        id: 'q_e2e_single',
        packId: 'pack_e2e',
        type: QuestionType.single,
        stem: singleStem,
        options: const [
          QuestionOption(key: 'A', text: '逻辑证明'),
          QuestionOption(key: 'B', text: '社会实践'),
          QuestionOption(key: 'C', text: '权威论述'),
          QuestionOption(key: 'D', text: '多数共识'),
        ],
        correctAnswers: const ['B'],
        explanation: singleExplanation,
        moduleId: moduleId,
        knowledgePoints: const ['真理标准'],
        source: QuestionSource.imported,
        answerSource: AnswerSource.provided,
        aiEnriched: true,
        inBank: true,
        contentHash: computeContentHash(
          type: QuestionType.single,
          stem: singleStem,
          options: const [
            QuestionOption(key: 'A', text: '逻辑证明'),
            QuestionOption(key: 'B', text: '社会实践'),
            QuestionOption(key: 'C', text: '权威论述'),
            QuestionOption(key: 'D', text: '多数共识'),
          ],
        ),
        createdAt: now,
        updatedAt: now,
      );
      final multiQ = Question(
        id: 'q_e2e_multi',
        packId: 'pack_e2e',
        type: QuestionType.multiple,
        stem: multiStem,
        options: const [
          QuestionOption(key: 'A', text: '实事求是'),
          QuestionOption(key: 'B', text: '群众路线'),
          QuestionOption(key: 'C', text: '独立自主'),
          QuestionOption(key: 'D', text: '武装斗争'),
        ],
        correctAnswers: const ['A', 'B', 'C'],
        explanation: multiExplanation,
        moduleId: moduleId,
        knowledgePoints: const ['活的灵魂'],
        source: QuestionSource.imported,
        answerSource: AnswerSource.provided,
        aiEnriched: true,
        inBank: true,
        contentHash: computeContentHash(
          type: QuestionType.multiple,
          stem: multiStem,
          options: const [
            QuestionOption(key: 'A', text: '实事求是'),
            QuestionOption(key: 'B', text: '群众路线'),
            QuestionOption(key: 'C', text: '独立自主'),
            QuestionOption(key: 'D', text: '武装斗争'),
          ],
        ),
        createdAt: now + 1,
        updatedAt: now + 1,
      );
      await seedFormalQuestions([singleQ, multiQ]);
    });

    await tester.pumpWidget(PoliticsQuizApp(controller: controller));
    await pumpUntilFound(tester, find.text('政治仿真卷（16单选+17多选）'));
    await tester.pumpAndSettle();

    // Launch exam from 刷题 tab.
    await tester.tap(find.text('政治仿真卷（16单选+17多选）'));
    await pumpUntilFound(tester, find.text('1 / 2'));
    await tester.pumpAndSettle();
    if (find.byType(SnackBar).evaluate().isNotEmpty) {
      ScaffoldMessenger.of(tester.element(find.text('1 / 2')))
          .clearSnackBars();
      await tester.pumpAndSettle();
    }

    // Spoiler check on question 1.
    expect(find.textContaining(singleExplanation), findsNothing);
    expect(find.textContaining(multiExplanation), findsNothing);
    expect(find.text('正确答案'), findsNothing);
    expect(find.textContaining('解析：'), findsNothing);

    // Answer question 1 (select option by text so shuffled slot maps back to canonical key).
    final q1Target = find.text(singleStem).evaluate().isNotEmpty
        ? find.text('社会实践')
        : find.text('实事求是');
    await tester.ensureVisible(q1Target);
    await tester.pumpAndSettle();
    await tester.tap(q1Target);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    // Leave question 2 unanswered and tap 交卷 -> confirmation dialog must appear.
    await tester.tap(find.text('交卷'));
    await tester.pumpAndSettle();
    expect(find.text('确认交卷'), findsOneWidget);
    expect(find.text('还有 1 题未作答，确认交卷吗？'), findsOneWidget);

    await tester.tap(find.text('去检查'));
    await tester.pumpAndSettle();
    expect(find.text('确认交卷'), findsNothing);

    // Move to question 2 and verify spoiler-free again.
    await tester.tap(find.text('下一题'));
    await pumpUntilFound(tester, find.text('2 / 2'));
    await tester.pumpAndSettle();
    expect(find.textContaining(singleExplanation), findsNothing);
    expect(find.textContaining(multiExplanation), findsNothing);
    expect(find.text('正确答案'), findsNothing);
    expect(find.textContaining('解析：'), findsNothing);

    final q2Target = find.text(singleStem).evaluate().isNotEmpty
        ? find.text('社会实践')
        : find.text('实事求是');
    await tester.ensureVisible(q2Target);
    await tester.pumpAndSettle();
    await tester.tap(q2Target);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    // Submit with all questions answered -> goes directly to ExamResultScreen.
    await tester.tap(find.text('交卷').last);
    await pumpUntilFound(tester, find.text('正确率'));
    await tester.pumpAndSettle();

    // Verify canonical answers were persisted accurately under option shuffling.
    final submittedPapers = await tester.runAsync(
      () => controller.examRepo.getSubmittedPapers(limit: 5),
    );
    expect(submittedPapers, hasLength(1));
    expect(submittedPapers!.first.answers['q_e2e_single'], ['B']);
    expect(submittedPapers.first.answers['q_e2e_multi'], ['A']);

    // Verify ExamResultScreen score breakdown (1 single right = 1 pt, 1 multi partial = 0 pt).
    expect(find.text('/ 3 分'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('正确率'), findsOneWidget);
    expect(find.text('单选 1/1 题（1/1分）'), findsOneWidget);
    expect(find.text('多选 0/1 题（0/2分）'), findsOneWidget);

    await scrollIntoView(tester, find.textContaining(multiExplanation));
    final multiResultCard = find.ancestor(
      of: find.textContaining(multiExplanation),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: multiResultCard, matching: find.text('答错')),
      findsOneWidget,
    );
    expect(find.textContaining(multiExplanation), findsOneWidget);

    // Return to HomeShell and verify wrong question appears in active mistakes.
    await tester.tap(find.byTooltip('Back'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('正式题库总量'));
    await tester.pumpAndSettle();

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('错题本')));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text(multiStem));
    await tester.pumpAndSettle();

    expect(find.text('待攻克 (1)'), findsOneWidget);
    expect(find.text(multiStem), findsOneWidget);
    expect(find.text(singleStem), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Journey 3: AI Similar Studio is spoiler-free, practices only checked ephemeral candidate, captures AI临时题 mistake, and promotes preserving history and notes',
      (WidgetTester tester) async {
    final module = controller.modules.first;
    const srcStem = '源错题：辩证法的总特征是什么？';
    const cand1Stem = 'AI类似题一：关于物质的唯一特性';
    const cand2Stem = 'AI类似题二：关于运动与静止的关系';
    const cand1Explanation = 'AI独有解析标记_第一题';
    const cand2Explanation = 'AI独有解析标记_第二题';
    const requirementText = '重点辨析客观实在性与运动的关系';
    const aiMistakeNote = 'AI临时题易错笔记_保留验证';

    await tester.runAsync(() async {
      await controller.updateSettings(
        AppSettings.defaults().copyWith(
          apiKey: 'sk-e2e-test-key',
          defaultShuffleOptions: true,
          autoNextOnSingle: false,
        ),
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final srcQ = Question(
        id: 'q_src_e2e',
        packId: 'pack_e2e',
        type: QuestionType.single,
        stem: srcStem,
        options: const [
          QuestionOption(key: 'A', text: '联系和发展'),
          QuestionOption(key: 'B', text: '静止和孤立'),
          QuestionOption(key: 'C', text: '量变和质变'),
          QuestionOption(key: 'D', text: '肯定和否定'),
        ],
        correctAnswers: const ['A'],
        explanation: '联系的观点和发展的观点是唯物辩证法的总特征。',
        moduleId: module.id,
        knowledgePoints: const ['物质观'],
        source: QuestionSource.imported,
        answerSource: AnswerSource.provided,
        aiEnriched: true,
        inBank: true,
        contentHash: 'hash_q_src_e2e',
        createdAt: now,
        updatedAt: now,
      );
      await seedFormalQuestions([srcQ]);
      await controller.mistakeRepo.upsertRecord(
        MistakeRecord(
          questionId: srcQ.id,
          wrongCount: 1,
          correctStreak: 0,
          lastWrongChoices: const ['B'],
          status: MistakeStatus.active,
          note: '',
          aiDeepAnalysis: '',
          firstWrongAt: now - 500,
          lastWrongAt: now,
        ),
      );
      await controller.refreshDashboard();
    });

    mockHttpHandler = (_) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'items': [
                      {
                        'type': 'single',
                        'stem': cand1Stem,
                        'options': [
                          {'key': 'A', 'text': 'AI一选项A_客观实在性'},
                          {'key': 'B', 'text': 'AI一选项B_干扰项运动'},
                          {'key': 'C', 'text': 'AI一选项C_可知性'},
                          {'key': 'D', 'text': 'AI一选项D_时间性'},
                        ],
                        'correctAnswers': ['A'],
                        'explanation': cand1Explanation,
                        'moduleName': module.name,
                        'targetKnowledgePoint': '物质观',
                        'similarityReason': '紧扣物质观易混概念辨析',
                        'knowledgePoints': ['物质观'],
                      },
                      {
                        'type': 'single',
                        'stem': cand2Stem,
                        'options': [
                          {'key': 'A', 'text': 'AI二选项A_绝对静止'},
                          {'key': 'B', 'text': 'AI二选项B_相对运动'},
                          {'key': 'C', 'text': 'AI二选项C_动中有静静中有动'},
                          {'key': 'D', 'text': 'AI二选项D_脱离物质'},
                        ],
                        'correctAnswers': ['C'],
                        'explanation': cand2Explanation,
                        'moduleName': module.name,
                        'targetKnowledgePoint': '物质观',
                        'similarityReason': '考查运动与静止的辩证统一',
                        'knowledgePoints': ['物质观'],
                      },
                    ],
                  }),
                },
              },
            ],
          }),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );

    final initialBankCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    expect(initialBankCount, 1);

    // Start on 错题本 tab -> MistakeDetailScreen -> SimilarStudioScreen.
    await tester.pumpWidget(
      PoliticsQuizApp(controller: controller, initialTabIndex: 2),
    );
    await pumpUntilFound(tester, find.text(srcStem));
    await tester.pumpAndSettle();

    await tester.tap(find.text(srcStem));
    await pumpUntilFound(tester, find.text('AI 练类似题'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('AI 练类似题'));
    await pumpUntilFound(tester, find.text('AI 出题要求'));
    await tester.pumpAndSettle();

    // Enter requirement and tap 生成类似题.
    await scrollIntoView(
      tester,
      find.byType(TextField),
    );
    await tester.enterText(find.byType(TextField), requirementText);
    await tester.pumpAndSettle();

    await scrollToAndTap(tester, find.text('生成类似题'));
    await pumpUntilFound(tester, find.text('AI 生成类似题 (2)'));
    await tester.pumpAndSettle();

    // Confirm outgoing AI prompt anchored strictly to user's source mistake & KP.
    expect(recordedRequests, hasLength(1));
    final requestBody = recordedRequests.single.body;
    expect(requestBody, contains(requirementText));
    expect(requestBody, contains('物质观'));
    expect(requestBody, contains(srcStem));
    expect(requestBody, contains('B'));

    // Verify both AI candidates appear, answers & explanations are hidden by default.
    await scrollIntoView(tester, find.text(cand1Stem));
    expect(find.text(cand1Stem), findsOneWidget);
    expect(find.textContaining('参考答案：'), findsNothing);
    expect(find.textContaining(cand1Explanation), findsNothing);
    expect(find.textContaining(cand2Explanation), findsNothing);

    await scrollIntoView(tester, find.text(cand2Stem));
    expect(find.text(cand2Stem), findsOneWidget);
    expect(find.textContaining('参考答案：'), findsNothing);
    expect(find.textContaining(cand1Explanation), findsNothing);
    expect(find.textContaining(cand2Explanation), findsNothing);

    // Default saveAiToBank checkbox must remain unchecked.
    final saveToBankBox = tester.widget<Checkbox>(
      find.descendant(
        of: find.widgetWithText(CheckboxListTile, '同时将选中的 AI 题保存到正式题库'),
        matching: find.byType(Checkbox),
      ),
    );
    expect(saveToBankBox.value, isFalse);

    // Uncheck candidate #2 so strictly 1 question launches.
    final cand2Card = find.ancestor(
      of: find.text(cand2Stem),
      matching: find.byType(Card),
    );
    final cand2Checkbox = find.descendant(
      of: cand2Card,
      matching: find.byType(Checkbox),
    );
    await tester.ensureVisible(cand2Checkbox);
    await tester.pumpAndSettle();
    await tester.tap(cand2Checkbox);
    await tester.pumpAndSettle();

    expect(find.text('开始做选中的题 (1)'), findsOneWidget);
    await tester.tap(find.text('开始做选中的题 (1)'));
    await pumpUntilFound(tester, find.text('1 / 1'));
    await tester.pumpAndSettle();

    // Quiz has strictly candidate #1, no candidate #2, and no spoilers.
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text(cand1Stem), findsOneWidget);
    expect(find.text(cand2Stem), findsNothing);
    expect(find.textContaining(cand1Explanation), findsNothing);
    expect(find.text('正确答案'), findsNothing);

    // Deliberately select wrong option (key 'B' text) and submit.
    await tester.ensureVisible(find.text('AI一选项B_干扰项运动'));
    await tester.tap(find.text('AI一选项B_干扰项运动'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.tap(find.text('交卷').last);
    await pumpUntilFound(tester, find.text('正确率'));
    await tester.pumpAndSettle();

    expect(find.text('/ 1 分'), findsOneWidget);
    await scrollIntoView(tester, find.text(cand1Stem));
    final aiResultCard = find.ancestor(
      of: find.text(cand1Stem),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: aiResultCard, matching: find.text('未入正式题库')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: aiResultCard, matching: find.text('答错')),
      findsOneWidget,
    );

    // Verify formal bank count did NOT increase and only candidate #1 was stored with in_bank = 0.
    final midBankCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    expect(midBankCount, initialBankCount);

    final allQuestionsAfterQuiz = await tester.runAsync(
      () => controller.questionRepo.queryQuestions(inBankOnly: false),
    );
    final aiQuestions = allQuestionsAfterQuiz!
        .where((q) => q.source == QuestionSource.aiGenerated)
        .toList();
    expect(aiQuestions, hasLength(1));
    final aiQ = aiQuestions.single;
    expect(aiQ.stem, cand1Stem);
    expect(aiQ.inBank, isFalse);

    // Navigate back to 错题本 (ExamResult -> SimilarStudio -> MistakeDetail -> MistakesScreen).
    await tester.tap(find.byTooltip('Back'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('AI 出题要求'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('AI 练类似题'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text(cand1Stem));
    await tester.pumpAndSettle();

    // Verify mistake appears in 错题本 with AI临时题 badge.
    final aiMistakeCard = find.ancestor(
      of: find.text(cand1Stem),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: aiMistakeCard, matching: find.text('AI临时题')),
      findsOneWidget,
    );

    // Open MistakeDetailScreen for AI临时题, save a note, then promote to formal bank.
    await tester.tap(find.text(cand1Stem));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('保存到正式题库'));
    await tester.pumpAndSettle();

    await scrollIntoView(tester, find.text('保存笔记'));
    await tester.enterText(find.byType(TextField), aiMistakeNote);
    await tester.tap(find.text('保存笔记'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('笔记已保存'));

    await scrollToAndTap(tester, find.text('保存到正式题库'));
    await pumpUntilDbIdle(
      tester,
      alsoWaitFor: find.text('已保存到正式题库，原有作答与错题记录已保留'),
    );
    await tester.pumpAndSettle();

    // Verify in-place promotion, formal bank count +1, and intact mistake record & note.
    final finalBankCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    expect(finalBankCount, initialBankCount! + 1);

    final promotedQ = await tester.runAsync(
      () => controller.questionRepo.getQuestionById(aiQ.id),
    );
    expect(promotedQ, isNotNull);
    expect(promotedQ!.inBank, isTrue);

    final intactMistake = await tester.runAsync(
      () => controller.mistakeRepo.getByQuestionId(aiQ.id),
    );
    expect(intactMistake, isNotNull);
    expect(intactMistake!.wrongCount, 1);
    expect(intactMistake.status, MistakeStatus.active);
    expect(intactMistake.lastWrongChoices, ['B']);
    expect(intactMistake.note, aiMistakeNote);

    // Back to 错题本 -> AI临时题 badge is gone; 刷题 dashboard KPI shows 2.
    await tester.tap(find.byTooltip('Back'));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text(cand1Stem));
    await tester.pumpAndSettle();
    final promotedCard = find.ancestor(
      of: find.text(cand1Stem),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: promotedCard, matching: find.text('AI临时题')),
      findsNothing,
    );

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('刷题')));
    await pumpUntilDbIdle(tester, alsoWaitFor: find.text('正式题库总量'));
    await tester.pumpAndSettle();
    expect(find.text('2'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
