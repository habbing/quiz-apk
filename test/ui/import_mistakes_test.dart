import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/import_job.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
import 'package:politics_quiz_app/ui/screens/exam_result_screen.dart';
import 'package:politics_quiz_app/ui/screens/import_flow_screen.dart';
import 'package:politics_quiz_app/ui/screens/mistake_detail_screen.dart';
import 'package:politics_quiz_app/ui/screens/mistakes_screen.dart';
import 'package:politics_quiz_app/ui/theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
    int maxAttempts = 60,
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

  Future<void> scrollIntoView(
    WidgetTester tester,
    Finder finder, {
    double delta = 200,
  }) async {
    await tester.scrollUntilVisible(
      finder,
      delta,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Widget buildLauncherApp({
    required WidgetBuilder pageBuilder,
    required ValueSetter<bool?> onPopped,
    ThemeData? theme,
  }) {
    return MaterialApp(
      theme: theme ?? AppTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                final res = await Navigator.of(context).push<bool>(
                  MaterialPageRoute<bool>(builder: pageBuilder),
                );
                onPopped(res);
              },
              child: const Text('打开错题导入'),
            ),
          ),
        ),
      ),
    );
  }

  Future<Question> seedQuestion({
    required String id,
    required String packId,
    required String stem,
    required List<QuestionOption> options,
    String explanation = '原解析',
    bool inBank = true,
    QuestionSource source = QuestionSource.imported,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final q = Question(
      id: id,
      packId: packId,
      type: QuestionType.single,
      stem: stem,
      options: options,
      correctAnswers: const ['A'],
      explanation: explanation,
      moduleId: 'mod_mayuan',
      knowledgePoints: const ['物质观'],
      source: source,
      answerSource: AnswerSource.provided,
      aiEnriched: false,
      inBank: inBank,
      contentHash: computeContentHash(
        type: QuestionType.single,
        stem: stem,
        options: options,
      ),
      createdAt: now,
      updatedAt: now,
    );
    await controller.questionRepo.insertQuestions([q]);
    return q;
  }

  testWidgets(
      'ImportFlowScreen(targetMistakeBook: true) defaults to mistake-only import without creating a pack or increasing formal bank count',
      (WidgetTester tester) async {
    bool? poppedResult;
    await tester.pumpWidget(
      buildLauncherApp(
        onPopped: (v) => poppedResult = v,
        pageBuilder: (_) => ImportFlowScreen(
          controller: controller,
          initialPasteMode: true,
          targetMistakeBook: true,
        ),
      ),
    );

    await tester.tap(find.text('打开错题导入'));
    await tester.pumpAndSettle();

    expect(find.text('粘贴错题导入'), findsOneWidget);

    const rawText = '''
1. 辩证唯物主义认为物质的唯一特性是（ ）。
A. 运动
B. 客观实在性
C. 可知性
D. 永恒性
答案：B

2. 社会历史发展的根本动力是（ ）。
A. 社会基本矛盾
B. 阶级斗争
C. 科学技术
D. 文化创新
答案：A
''';

    await tester.enterText(find.byType(TextField).first, rawText);
    await tester.pump();
    await scrollIntoView(tester, find.text('开始整理'));
    await tester.tap(find.text('开始整理'));
    await pumpUntilFound(tester, find.text('同时加入正式题库'));
    await tester.pumpAndSettle();

    final switchTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, '同时加入正式题库'),
    );
    expect(switchTile.value, isFalse);
    expect(find.text('确认导入错题本（2 道）'), findsOneWidget);

    await tester.tap(find.text('确认导入错题本（2 道）'));
    await pumpUntilFound(tester, find.text('打开错题导入'));
    await tester.pumpAndSettle();

    expect(poppedResult, isTrue);

    final formalCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    final packs = await tester.runAsync(() => controller.questionRepo.getPacks());
    final allQuestions = await tester.runAsync(
      () => controller.questionRepo.queryQuestions(inBankOnly: false),
    );
    final mistakes = await tester.runAsync(
      () => controller.mistakeRepo.queryMistakes(const MistakeFilter()),
    );

    expect(formalCount, 0);
    expect(packs, isEmpty);
    expect(allQuestions, hasLength(2));
    for (final q in allQuestions!) {
      expect(q.inBank, isFalse);
      expect(q.packId, DatabaseHelper.mistakeImportPackId);
    }
    expect(mistakes, hasLength(2));
    for (final m in mistakes!) {
      expect(m.status, MistakeStatus.active);
      expect(m.wrongCount, 1);
    }
  });

  testWidgets(
      'ImportFlowScreen(targetMistakeBook: true) with 同时加入正式题库 ON inserts into both formal bank and mistake notebook with pack',
      (WidgetTester tester) async {
    bool? poppedResult;
    await tester.pumpWidget(
      buildLauncherApp(
        onPopped: (v) => poppedResult = v,
        pageBuilder: (_) => ImportFlowScreen(
          controller: controller,
          initialPasteMode: true,
          targetMistakeBook: true,
        ),
      ),
    );

    await tester.tap(find.text('打开错题导入'));
    await tester.pumpAndSettle();

    const rawText = '''
1. 实践是检验真理的唯一标准是因为实践具有（ ）。
A. 直接现实性
B. 主观能动性
C. 社会历史性
D. 无限发展性
答案：A
''';

    await tester.enterText(find.byType(TextField).first, rawText);
    await tester.pump();
    await scrollIntoView(tester, find.text('开始整理'));
    await tester.tap(find.text('开始整理'));
    await pumpUntilFound(tester, find.text('同时加入正式题库'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(SwitchListTile, '同时加入正式题库'));
    await tester.pumpAndSettle();

    final switchTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, '同时加入正式题库'),
    );
    expect(switchTile.value, isTrue);

    await tester.tap(find.text('确认导入错题本（1 道）'));
    await pumpUntilFound(tester, find.text('打开错题导入'));
    await tester.pumpAndSettle();

    expect(poppedResult, isTrue);

    final formalCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    final packs = await tester.runAsync(() => controller.questionRepo.getPacks());
    final allQuestions = await tester.runAsync(
      () => controller.questionRepo.queryQuestions(inBankOnly: false),
    );
    final mistakes = await tester.runAsync(
      () => controller.mistakeRepo.queryMistakes(const MistakeFilter()),
    );

    expect(formalCount, 1);
    expect(packs, hasLength(1));
    expect(packs!.single.sourceType, 'mistake_paste');
    expect(allQuestions, hasLength(1));
    expect(allQuestions!.single.inBank, isTrue);
    expect(allQuestions.single.packId, packs.single.id);
    expect(mistakes, hasLength(1));
    expect(mistakes!.single.questionId, allQuestions.single.id);
    expect(mistakes.single.status, MistakeStatus.active);
  });

  testWidgets(
      'ImportFlowScreen(targetMistakeBook: true) allows committing when all candidates are skipped duplicates from formal bank without creating empty pack',
      (WidgetTester tester) async {
    const opts1 = [
      QuestionOption(key: 'A', text: '甲一'),
      QuestionOption(key: 'B', text: '乙一'),
      QuestionOption(key: 'C', text: '丙一'),
      QuestionOption(key: 'D', text: '丁一'),
    ];
    const opts2 = [
      QuestionOption(key: 'A', text: '甲二'),
      QuestionOption(key: 'B', text: '乙二'),
      QuestionOption(key: 'C', text: '丙二'),
      QuestionOption(key: 'D', text: '丁二'),
    ];

    await tester.runAsync(() async {
      await controller.questionRepo.createPack(
        const QuestionPack(
          id: 'pack_orig',
          name: '原正式题包',
          sourceType: 'import',
          createdAt: 100,
        ),
      );
      await seedQuestion(
        id: 'q_existing',
        packId: 'pack_orig',
        stem: '已存在正式题库题目是什么？',
        options: opts1,
        inBank: true,
      );
      await seedQuestion(
        id: 'q_mastered',
        packId: DatabaseHelper.mistakeImportPackId,
        stem: '已掌握的仅错题本题目是什么？',
        options: opts2,
        inBank: false,
      );
      await controller.mistakeRepo.upsertRecord(
        const MistakeRecord(
          questionId: 'q_mastered',
          wrongCount: 2,
          correctStreak: 2,
          lastWrongChoices: ['B'],
          status: MistakeStatus.mastered,
          note: '原笔记',
          aiDeepAnalysis: '原拆解',
          firstWrongAt: 100,
          lastWrongAt: 200,
        ),
      );
      await controller.refreshDashboard();
    });

    bool? poppedResult;
    await tester.pumpWidget(
      buildLauncherApp(
        onPopped: (v) => poppedResult = v,
        pageBuilder: (_) => ImportFlowScreen(
          controller: controller,
          initialPasteMode: true,
          targetMistakeBook: true,
        ),
      ),
    );

    await tester.tap(find.text('打开错题导入'));
    await tester.pumpAndSettle();

    const rawText = '''
1. 已存在正式题库题目是什么？
A. 甲一
B. 乙一
C. 丙一
D. 丁一
答案：A

2. 已掌握的仅错题本题目是什么？
A. 甲二
B. 乙二
C. 丙二
D. 丁二
答案：A
''';

    await tester.enterText(find.byType(TextField).first, rawText);
    await tester.pump();
    await scrollIntoView(tester, find.text('开始整理'));
    await tester.tap(find.text('开始整理'));
    await pumpUntilFound(tester, find.text('同时加入正式题库'));
    await tester.pumpAndSettle();

    expect(find.text('精确重复 2 道'), findsOneWidget);
    expect(find.text('跳过重复'), findsWidgets);

    // Toggle 同时加入正式题库 ON to verify no empty pack row is created when all
    // active candidates are skipped duplicates.
    await tester.tap(find.widgetWithText(SwitchListTile, '同时加入正式题库'));
    await tester.pumpAndSettle();

    final commitFinder = find.text('确认导入错题本（2 道）');
    expect(commitFinder, findsOneWidget);
    await tester.tap(commitFinder);
    await pumpUntilFound(tester, find.text('打开错题导入'));
    await tester.pumpAndSettle();

    expect(poppedResult, isTrue);

    final packs = await tester.runAsync(() => controller.questionRepo.getPacks());
    final allQuestions = await tester.runAsync(
      () => controller.questionRepo.queryQuestions(inBankOnly: false),
    );
    final existingMistake = await tester.runAsync(
      () => controller.mistakeRepo.getByQuestionId('q_existing'),
    );
    final masteredMistake = await tester.runAsync(
      () => controller.mistakeRepo.getByQuestionId('q_mastered'),
    );

    expect(packs!.map((p) => p.id).toList(), ['pack_orig']);
    expect(allQuestions, hasLength(2));

    expect(existingMistake, isNotNull);
    expect(existingMistake!.status, MistakeStatus.active);
    expect(existingMistake.wrongCount, 1);

    expect(masteredMistake, isNotNull);
    expect(masteredMistake!.status, MistakeStatus.active);
    expect(masteredMistake.wrongCount, 3);
    expect(masteredMistake.correctStreak, 0);
    expect(masteredMistake.note, '原笔记');
    expect(masteredMistake.aiDeepAnalysis, '原拆解');
  });

  testWidgets(
      'ImportFlowScreen(targetMistakeBook: true) overwriting an existing formal bank duplicate keeps inBank=true and original packId',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: '选项甲'),
      QuestionOption(key: 'B', text: '选项乙'),
      QuestionOption(key: 'C', text: '选项丙'),
      QuestionOption(key: 'D', text: '选项丁'),
    ];
    await tester.runAsync(() async {
      await controller.questionRepo.createPack(
        const QuestionPack(
          id: 'pack_formal',
          name: '正式题包',
          sourceType: 'import',
          createdAt: 100,
        ),
      );
      await seedQuestion(
        id: 'q_formal',
        packId: 'pack_formal',
        stem: '正式题库覆盖更新题干是什么？',
        options: opts,
        explanation: '旧解析内容',
        inBank: true,
      );
      await controller.refreshDashboard();
    });

    bool? poppedResult;
    await tester.pumpWidget(
      buildLauncherApp(
        onPopped: (v) => poppedResult = v,
        pageBuilder: (_) => ImportFlowScreen(
          controller: controller,
          initialPasteMode: true,
          targetMistakeBook: true,
        ),
      ),
    );

    await tester.tap(find.text('打开错题导入'));
    await tester.pumpAndSettle();

    const rawText = '''
1. 正式题库覆盖更新题干是什么？
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁
答案：A
解析：新错题补充解析
''';

    await tester.enterText(find.byType(TextField).first, rawText);
    await tester.pump();
    await scrollIntoView(tester, find.text('开始整理'));
    await tester.tap(find.text('开始整理'));
    await pumpUntilFound(tester, find.text('覆盖更新已有题'));
    await tester.pumpAndSettle();

    // Keep 同时加入正式题库 OFF, switch global policy to 覆盖更新已有题.
    await tester.tap(find.widgetWithText(ChoiceChip, '覆盖更新已有题'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('确认导入错题本（1 道）'));
    await pumpUntilFound(tester, find.text('打开错题导入'));
    await tester.pumpAndSettle();

    expect(poppedResult, isTrue);

    final updated = await tester.runAsync(
      () => controller.questionRepo.getQuestionById('q_formal'),
    );
    final formalMistake = await tester.runAsync(
      () => controller.mistakeRepo.getByQuestionId('q_formal'),
    );
    final packs = await tester.runAsync(() => controller.questionRepo.getPacks());

    expect(updated, isNotNull);
    expect(updated!.inBank, isTrue);
    expect(updated.packId, 'pack_formal');
    expect(updated.explanation, '新错题补充解析');
    expect(formalMistake, isNotNull);
    expect(formalMistake!.status, MistakeStatus.active);
    expect(formalMistake.wrongCount, 1);
    expect(packs!.map((p) => p.id).toList(), ['pack_formal']);
  });

  testWidgets(
      'MistakesScreen paste-import flow creates 仅错题本 badge distinct from AI临时题 and supports detail edit and promote to bank',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: 'AI选项A'),
      QuestionOption(key: 'B', text: 'AI选项B'),
      QuestionOption(key: 'C', text: 'AI选项C'),
      QuestionOption(key: 'D', text: 'AI选项D'),
    ];
    await tester.runAsync(() async {
      await seedQuestion(
        id: 'q_ai_temp',
        packId: 'pack_ai_ephemeral',
        stem: 'AI 临时题对比题干',
        options: opts,
        inBank: false,
        source: QuestionSource.aiGenerated,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await controller.mistakeRepo.upsertRecord(
        MistakeRecord(
          questionId: 'q_ai_temp',
          wrongCount: 1,
          correctStreak: 0,
          lastWrongChoices: const ['B'],
          status: MistakeStatus.active,
          note: '',
          aiDeepAnalysis: '',
          firstWrongAt: now - 1000,
          lastWrongAt: now - 1000,
        ),
      );
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MistakesScreen(controller: controller),
      ),
    );
    await pumpUntilFound(tester, find.text('AI 临时题对比题干'));
    await tester.pumpAndSettle();

    expect(find.text('导入错题文件'), findsOneWidget);
    expect(find.text('粘贴错题'), findsOneWidget);

    await tester.tap(find.text('粘贴错题'));
    await tester.pumpAndSettle();

    const missingAnswerRaw = '''
1. 导入的缺答案错题题干是什么？
A. 答案甲
B. 答案乙
C. 答案丙
D. 答案丁
''';
    await tester.enterText(find.byType(TextField).first, missingAnswerRaw);
    await tester.pump();
    await scrollIntoView(tester, find.text('开始整理'));
    await tester.tap(find.text('开始整理'));
    await pumpUntilFound(tester, find.text('确认导入错题本（1 道）'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('确认导入错题本（1 道）'));
    await pumpUntilFound(tester, find.text('仅错题本'));
    await tester.pumpAndSettle();

    expect(find.text('AI临时题'), findsOneWidget);
    expect(find.text('仅错题本'), findsOneWidget);

    // Open MistakeDetailScreen for the imported mistake-only question.
    await tester.tap(find.text('导入的缺答案错题题干是什么？'));
    await pumpUntilFound(tester, find.text('保存到正式题库'));
    await tester.pumpAndSettle();

    expect(find.textContaining('仅保存在错题本'), findsOneWidget);
    expect(find.text('仅错题本'), findsOneWidget);
    expect(find.text('AI临时题'), findsNothing);

    // Type an unsaved note draft, open editor, pop back without saving.
    final noteField = find.byType(TextField);
    await scrollIntoView(tester, noteField);
    await tester.enterText(noteField, '未保存笔记草稿');
    await tester.pump();

    await tester.tap(find.byTooltip('编辑题目'));
    await tester.pumpAndSettle();
    expect(find.text('编辑题目'), findsOneWidget);

    await tester.pageBack();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      '未保存笔记草稿',
    );

    // Open editor again, update stem and select answer A, then save.
    await tester.tap(find.byTooltip('编辑题目'));
    await pumpUntilFound(tester, find.text('保存修改'));
    await tester.pumpAndSettle();

    final stemField = find.byType(TextFormField).first;
    await tester.enterText(stemField, '已修正的错题题干');
    await tester.tap(find.byTooltip('设为正确答案').first);
    await tester.pump();
    await scrollIntoView(tester, find.text('保存修改'));
    await tester.tap(find.text('保存修改'));
    await pumpUntilFound(tester, find.text('错题详情'));
    await tester.pumpAndSettle();
    expect(find.text('保存修改'), findsNothing);

    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      '未保存笔记草稿',
    );

    await scrollIntoView(tester, find.text('已修正的错题题干'), delta: -200);
    expect(find.text('正确答案：A'), findsOneWidget);

    // Promote to formal bank in-place.
    await scrollIntoView(tester, find.text('保存到正式题库'), delta: -200);
    await tester.tap(find.text('保存到正式题库'));
    await pumpUntilFound(tester, find.text('已保存到正式题库，原有作答与错题记录已保留'));
    await tester.pumpAndSettle();

    expect(find.text('仅错题本'), findsNothing);
    final formalCount = await tester.runAsync(
      () => controller.questionRepo.countFormalBankQuestions(),
    );
    expect(formalCount, 1);
    final mistakes = await tester.runAsync(
      () => controller.mistakeRepo.queryMistakes(const MistakeFilter()),
    );
    expect(mistakes, hasLength(2));
  });

  testWidgets(
      'MistakeDetailScreen pops cleanly when question is deleted inside QuestionEditScreen',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: '选项甲'),
      QuestionOption(key: 'B', text: '选项乙'),
      QuestionOption(key: 'C', text: '选项丙'),
      QuestionOption(key: 'D', text: '选项丁'),
    ];
    await tester.runAsync(() async {
      await seedQuestion(
        id: 'q_del_me',
        packId: DatabaseHelper.mistakeImportPackId,
        stem: '待删除的仅错题本题目',
        options: opts,
        inBank: false,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await controller.mistakeRepo.upsertRecord(
        MistakeRecord(
          questionId: 'q_del_me',
          wrongCount: 1,
          correctStreak: 0,
          lastWrongChoices: const [],
          status: MistakeStatus.active,
          note: '',
          aiDeepAnalysis: '',
          firstWrongAt: now,
          lastWrongAt: now,
        ),
      );
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MistakeDetailScreen(
                      controller: controller,
                      questionId: 'q_del_me',
                    ),
                  ),
                ),
                child: const Text('返回后的列表页'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('返回后的列表页'));
    await pumpUntilFound(tester, find.text('待删除的仅错题本题目'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('编辑题目'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除题目'));
    await pumpUntilFound(tester, find.text('确认删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    await pumpUntilFound(tester, find.text('返回后的列表页'));
    await tester.pumpAndSettle();

    expect(find.text('返回后的列表页'), findsOneWidget);
    expect(find.text('未找到该条错题记录，可能已被删除。'), findsNothing);
    expect(
      await tester.runAsync(
        () => controller.questionRepo.getQuestionById('q_del_me'),
      ),
      isNull,
    );
  });

  testWidgets(
      'ExamResultScreen labels mistake-only imported question as 仅错题本 while keeping 未入正式题库 for AI ephemeral',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: '选项A'),
      QuestionOption(key: 'B', text: '选项B'),
      QuestionOption(key: 'C', text: '选项C'),
      QuestionOption(key: 'D', text: '选项D'),
    ];
    await tester.runAsync(() async {
      final importedQ = await seedQuestion(
        id: 'q_res_imp',
        packId: DatabaseHelper.mistakeImportPackId,
        stem: '错题本导入重做题干',
        options: opts,
        inBank: false,
        source: QuestionSource.imported,
      );
      final aiQ = await seedQuestion(
        id: 'q_res_ai',
        packId: 'pack_ai_ephemeral',
        stem: 'AI 临时题重做题干',
        options: opts,
        inBank: false,
        source: QuestionSource.aiGenerated,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final paper = ExamPaper(
        id: 'paper_res_badges',
        title: '来源徽章测试卷',
        config: const ExamConfig(),
        items: [
          ExamItemSnapshot(
            questionId: importedQ.id,
            type: importedQ.type,
            stem: importedQ.stem,
            options: importedQ.options,
            optionOrder: const ['A', 'B', 'C', 'D'],
            correctAnswers: importedQ.correctAnswers,
            explanation: importedQ.explanation,
            moduleId: importedQ.moduleId,
            moduleName: '马原',
            knowledgePoints: importedQ.knowledgePoints,
            score: 1.0,
            source: importedQ.source,
            answerSource: importedQ.answerSource,
            inBankAtCreation: false,
          ),
          ExamItemSnapshot(
            questionId: aiQ.id,
            type: aiQ.type,
            stem: aiQ.stem,
            options: aiQ.options,
            optionOrder: const ['A', 'B', 'C', 'D'],
            correctAnswers: aiQ.correctAnswers,
            explanation: aiQ.explanation,
            moduleId: aiQ.moduleId,
            moduleName: '马原',
            knowledgePoints: aiQ.knowledgePoints,
            score: 1.0,
            source: aiQ.source,
            answerSource: aiQ.answerSource,
            inBankAtCreation: false,
          ),
        ],
        answers: const {
          'q_res_imp': ['B'],
          'q_res_ai': ['B'],
        },
        flaggedIds: const [],
        status: ExamPaperStatus.submitted,
        totalScore: 0,
        maxScore: 2,
        elapsedSeconds: 30,
        createdAt: now - 1000,
        submittedAt: now,
      );
      await controller.examRepo.savePaper(paper);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ExamResultScreen(
          controller: controller,
          paperId: 'paper_res_badges',
        ),
      ),
    );
    await pumpUntilFound(tester, find.text('正确率'));
    await tester.pumpAndSettle();

    await scrollIntoView(tester, find.text('错题本导入重做题干'));
    final impCard = find.ancestor(
      of: find.text('错题本导入重做题干'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: impCard, matching: find.text('仅错题本')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: impCard, matching: find.text('保存到正式题库')),
      findsOneWidget,
    );

    await scrollIntoView(tester, find.text('AI 临时题重做题干'));
    final aiCard = find.ancestor(
      of: find.text('AI 临时题重做题干'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: aiCard, matching: find.text('未入正式题库')),
      findsOneWidget,
    );
  });

  testWidgets(
      'MistakesScreen import buttons render without overflow at 360dp width and 1.2x text scale and hide in multi-select mode',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const opts = [
      QuestionOption(key: 'A', text: '选项A'),
      QuestionOption(key: 'B', text: '选项B'),
      QuestionOption(key: 'C', text: '选项C'),
      QuestionOption(key: 'D', text: '选项D'),
    ];
    await tester.runAsync(() async {
      await seedQuestion(
        id: 'q_narrow_1',
        packId: DatabaseHelper.mistakeImportPackId,
        stem: '窄屏深色模式错题测试题干',
        options: opts,
        inBank: false,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await controller.mistakeRepo.upsertRecord(
        MistakeRecord(
          questionId: 'q_narrow_1',
          wrongCount: 1,
          correctStreak: 0,
          lastWrongChoices: const ['B'],
          status: MistakeStatus.active,
          note: '',
          aiDeepAnalysis: '',
          firstWrongAt: now,
          lastWrongAt: now,
        ),
      );
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.2),
          ),
          child: child!,
        ),
        home: MistakesScreen(controller: controller),
      ),
    );
    await pumpUntilFound(tester, find.text('窄屏深色模式错题测试题干'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('导入错题文件'), findsOneWidget);
    expect(find.text('粘贴错题'), findsOneWidget);

    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('导入错题文件'), findsNothing);
    expect(find.text('粘贴错题'), findsNothing);
  });

  testWidgets(
      'ImportFlowScreen(targetMistakeBook: true) warns that resuming from BankScreen will not auto-add to mistake book',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: '选项甲'),
      QuestionOption(key: 'B', text: '选项乙'),
      QuestionOption(key: 'C', text: '选项丙'),
      QuestionOption(key: 'D', text: '选项丁'),
    ];
    final job = ImportJob(
      id: 'job_mistake_resume_1',
      sourceName: 'mistakes_chunked.txt',
      rawText: 'raw',
      totalChunks: 3,
      completedChunks: 1,
      parsedItems: [
        ParsedCandidateQuestion(
          localId: 'cand_resume_1',
          type: QuestionType.single,
          stem: '断点续传测试错题题干',
          options: opts,
          correctAnswers: const ['A'],
          explanation: '解析',
          moduleId: 'mod_mayuan',
          suggestedModuleName: '马原',
          knowledgePoints: const ['物质观'],
          answerSource: AnswerSource.provided,
          aiEnriched: true,
          contentHash: computeContentHash(
            type: QuestionType.single,
            stem: '断点续传测试错题题干',
            options: opts,
          ),
          normalizedStem: normalizeStemForWarning('断点续传测试错题题干'),
        ),
      ],
      status: ImportJobStatus.paused,
      updatedAt: 1000,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ImportFlowScreen(
          controller: controller,
          resumeJob: job,
          targetMistakeBook: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('预览已暂存题目（1 道）'));
    await pumpUntilFound(tester, find.text('错题导入预览'));
    await tester.pumpAndSettle();

    expect(
      find.text('提示：本次分段任务尚未全部完成，已自动保存断点，可稍后在题库页点击“继续未完成的导入”。'),
      findsNothing,
    );
    expect(find.textContaining('按普通题库模式入库'), findsOneWidget);
    expect(find.textContaining('不会自动加入错题本'), findsOneWidget);
  });

  testWidgets(
      'ExamResultScreen keeps 仅错题本 badge for deleted mistake-only imported snapshot and 未入正式题库 for deleted AI snapshot',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: '选项A'),
      QuestionOption(key: 'B', text: '选项B'),
      QuestionOption(key: 'C', text: '选项C'),
      QuestionOption(key: 'D', text: '选项D'),
    ];
    await tester.runAsync(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final paper = ExamPaper(
        id: 'paper_deleted_badges',
        title: '已删除来源徽章卷',
        config: const ExamConfig(),
        items: const [
          ExamItemSnapshot(
            questionId: 'q_deleted_imp',
            type: QuestionType.single,
            stem: '已删除导入错题快照',
            options: opts,
            optionOrder: ['A', 'B', 'C', 'D'],
            correctAnswers: ['A'],
            explanation: '解析',
            moduleId: 'mod_mayuan',
            moduleName: '马原',
            knowledgePoints: ['物质观'],
            score: 1.0,
            source: QuestionSource.imported,
            answerSource: AnswerSource.provided,
            inBankAtCreation: false,
          ),
          ExamItemSnapshot(
            questionId: 'q_deleted_ai',
            type: QuestionType.single,
            stem: '已删除AI临时题快照',
            options: opts,
            optionOrder: ['A', 'B', 'C', 'D'],
            correctAnswers: ['A'],
            explanation: '解析',
            moduleId: 'mod_mayuan',
            moduleName: '马原',
            knowledgePoints: ['物质观'],
            score: 1.0,
            source: QuestionSource.aiGenerated,
            answerSource: AnswerSource.provided,
            inBankAtCreation: false,
          ),
        ],
        answers: const {
          'q_deleted_imp': ['B'],
          'q_deleted_ai': ['B'],
        },
        flaggedIds: const [],
        status: ExamPaperStatus.submitted,
        totalScore: 0,
        maxScore: 2,
        elapsedSeconds: 20,
        createdAt: now - 1000,
        submittedAt: now,
      );
      await controller.examRepo.savePaper(paper);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ExamResultScreen(
          controller: controller,
          paperId: 'paper_deleted_badges',
        ),
      ),
    );
    await pumpUntilFound(tester, find.text('正确率'));
    await tester.pumpAndSettle();

    await scrollIntoView(tester, find.text('已删除导入错题快照'));
    final impCard = find.ancestor(
      of: find.text('已删除导入错题快照'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: impCard, matching: find.text('仅错题本')),
      findsOneWidget,
    );

    await scrollIntoView(tester, find.text('已删除AI临时题快照'));
    final aiCard = find.ancestor(
      of: find.text('已删除AI临时题快照'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: aiCard, matching: find.text('未入正式题库')),
      findsOneWidget,
    );
  });

  testWidgets(
      'ImportFlowScreen(targetMistakeBook: true) deduplicates bottom-bar count for identical duplicates and reports zero-count message when concurrently deleted',
      (WidgetTester tester) async {
    const opts = [
      QuestionOption(key: 'A', text: '甲'),
      QuestionOption(key: 'B', text: '乙'),
      QuestionOption(key: 'C', text: '丙'),
      QuestionOption(key: 'D', text: '丁'),
    ];
    await tester.runAsync(() async {
      await seedQuestion(
        id: 'q_dup_target',
        packId: DatabaseHelper.mistakeImportPackId,
        stem: '重复目标并发删除测试题干是什么？',
        options: opts,
        inBank: false,
      );
      await controller.refreshDashboard();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => Navigator.of(context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => ImportFlowScreen(
                    controller: controller,
                    initialPasteMode: true,
                    targetMistakeBook: true,
                  ),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    const dupRaw = '''
1. 重复目标并发删除测试题干是什么？
A. 甲
B. 乙
C. 丙
D. 丁
答案：A

2. 重复目标并发删除测试题干是什么？
A. 甲
B. 乙
C. 丙
D. 丁
答案：A
''';
    await tester.enterText(find.byType(TextField).first, dupRaw);
    await tester.pump();
    await scrollIntoView(tester, find.text('开始整理'));
    await tester.tap(find.text('开始整理'));
    await pumpUntilFound(tester, find.text('同时加入正式题库'));
    await tester.pumpAndSettle();

    // Two candidates match the same DB question ID -> deduplicated button count is 1.
    expect(find.text('确认导入错题本（1 道）'), findsOneWidget);

    // Delete the existing DB question right before committing.
    await tester.runAsync(() => controller.questionRepo.deleteQuestion('q_dup_target'));

    await tester.tap(find.text('确认导入错题本（1 道）'));
    await pumpUntilFound(tester, find.text('未找到可导入错题本的已有题目（可能已被删除）'));
    await tester.pumpAndSettle();

    expect(find.text('未找到可导入错题本的已有题目（可能已被删除）'), findsOneWidget);
  });
}
