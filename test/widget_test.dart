import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/main.dart';
import 'package:politics_quiz_app/state/app_controller.dart';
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
    await controller.seedSamplePackIfEmpty();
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

  testWidgets('PoliticsQuizApp boots home shell and runs core quiz flow',
      (WidgetTester tester) async {
    await tester.pumpWidget(PoliticsQuizApp(controller: controller));
    await tester.pumpAndSettle();

    // 4-tab NavigationBar
    final navBar = find.byType(NavigationBar);
    expect(find.descendant(of: navBar, matching: find.text('刷题')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('题库')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('错题本')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('设置')), findsOneWidget);

    // Dashboard displays built-in sample pack count (12 questions)
    expect(find.text('正式题库总量'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text('政治仿真卷（16单选+17多选）'), findsOneWidget);
    expect(find.text('自定义出卷'), findsOneWidget);

    // Start simulation exam -> ExamTakingScreen is spoiler-free
    await tester.tap(find.text('政治仿真卷（16单选+17多选）'));
    await tester.pump();
    await pumpUntilFound(tester, find.text('1 / 12'));
    await tester.pumpAndSettle();

    expect(find.text('1 / 12'), findsOneWidget);
    expect(find.text('正确答案'), findsNothing);
    expect(find.textContaining('解析：'), findsNothing);

    // Verify in_progress paper was persisted immediately
    final inProgress = await tester.runAsync(
      () => controller.examRepo.getInProgressPaper(),
    );
    expect(inProgress, isNotNull);
    expect(inProgress!.items.length, 12);

    // Select first option and open answer sheet
    await tester.tap(find.text('A').first);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    await tester.tap(find.textContaining('答题卡'));
    await tester.pumpAndSettle();
    expect(find.text('已答 1 / 12'), findsOneWidget);

    // Submit from answer sheet -> unanswered confirmation dialog appears
    await tester.tap(find.text('立即交卷'));
    await tester.pumpAndSettle();
    expect(find.text('还有 11 题未作答，确认交卷吗？'), findsOneWidget);

    await tester.tap(find.text('仍然交卷'));
    await tester.pump();
    await pumpUntilFound(tester, find.text('正确率'));
    await tester.pumpAndSettle();

    // ExamResultScreen displays report, breakdown, and similar-studio CTA
    expect(find.text('考试报告与解析'), findsOneWidget);
    expect(find.text('正确率'), findsOneWidget);
    expect(find.text('针对本次错题，AI 整理类似题'), findsOneWidget);
  });

  testWidgets('HomeShell switches cleanly across all four tabs',
      (WidgetTester tester) async {
    await tester.pumpWidget(PoliticsQuizApp(controller: controller));
    await pumpUntilFound(tester, find.text('正式题库总量'));
    await tester.pumpAndSettle();

    final navBar = find.byType(NavigationBar);

    await tester.tap(find.descendant(of: navBar, matching: find.text('题库')));
    await pumpUntilFound(tester, find.text('题库管理'));
    await tester.pumpAndSettle();
    expect(find.text('题库管理'), findsWidgets);

    await tester.tap(find.descendant(of: navBar, matching: find.text('错题本')));
    await pumpUntilFound(tester, find.text('待攻克'));
    await tester.pumpAndSettle();
    expect(find.text('待攻克'), findsWidgets);
    expect(find.text('已掌握'), findsWidgets);

    await tester.tap(find.descendant(of: navBar, matching: find.text('设置')));
    await pumpUntilFound(tester, find.text('AI 接口配置（OpenAI 兼容）'));
    await tester.pumpAndSettle();
    expect(find.text('AI 接口配置（OpenAI 兼容）'), findsOneWidget);
    expect(find.text('测试连接'), findsOneWidget);
  });
}
