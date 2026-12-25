import 'package:material_ui/material_ui.dart';

import 'data/database_helper.dart';
import 'state/app_controller.dart';
import 'ui/home_shell.dart';
import 'ui/screens/exam_result_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await DatabaseHelper.open();
  final controller = AppController.create(db: db);
  await controller.seedSamplePackIfEmpty();
  await controller.refreshDashboard();
  runApp(PoliticsQuizApp(controller: controller));
}

/// Root widget for 政刷通, accepting an injectable [AppController] for
/// deterministic widget testing.
class PoliticsQuizApp extends StatelessWidget {
  const PoliticsQuizApp({
    super.key,
    required this.controller,
    this.bankTabBuilder,
    this.mistakesTabBuilder,
    this.settingsTabBuilder,
    this.onOpenSimilarStudio,
    this.initialTabIndex = 0,
  });

  final AppController controller;
  final WidgetBuilder? bankTabBuilder;
  final WidgetBuilder? mistakesTabBuilder;
  final WidgetBuilder? settingsTabBuilder;
  final SimilarStudioCallback? onOpenSimilarStudio;
  final int initialTabIndex;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '政刷通',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: HomeShell(
        controller: controller,
        initialIndex: initialTabIndex,
        bankTabBuilder: bankTabBuilder,
        mistakesTabBuilder: mistakesTabBuilder,
        settingsTabBuilder: settingsTabBuilder,
        onOpenSimilarStudio: onOpenSimilarStudio,
      ),
    );
  }
}
