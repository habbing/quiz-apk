import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
import 'package:politics_quiz_app/ui/screens/import_flow_screen.dart';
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

  Future<void> scrollIntoView(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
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
}
