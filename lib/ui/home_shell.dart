import 'package:material_ui/material_ui.dart';

import '../state/app_controller.dart';
import 'screens/bank_screen.dart';
import 'screens/exam_result_screen.dart';
import 'screens/quiz_home_screen.dart';

/// Root 4-tab shell (`刷题`, `题库`, `错题本`, `设置`) with replaceable tab
/// builders so Task 9 can wire real mistake and settings screens.
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.controller,
    this.initialIndex = 0,
    this.bankTabBuilder,
    this.mistakesTabBuilder,
    this.settingsTabBuilder,
    this.onOpenSimilarStudio,
  });

  final AppController controller;
  final int initialIndex;
  final WidgetBuilder? bankTabBuilder;
  final WidgetBuilder? mistakesTabBuilder;
  final WidgetBuilder? settingsTabBuilder;
  final SimilarStudioCallback? onOpenSimilarStudio;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late int _selectedIndex;

  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.initialIndex.clamp(0, 3);
  }

  void _onTabSelected(int index) {
    if (index == _selectedIndex) return;
    setState(() {
      _selectedIndex = index;
    });
    if (index == 0) {
      widget.controller.refreshDashboard();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      QuizHomeScreen(
        controller: widget.controller,
        onOpenSimilarStudio: widget.onOpenSimilarStudio,
      ),
      widget.bankTabBuilder?.call(context) ??
          BankScreen(controller: widget.controller),
      widget.mistakesTabBuilder?.call(context) ??
          const _PlaceholderTabScreen(
            title: '错题本',
            icon: Icons.menu_book_outlined,
            message: '错题筛选、笔记与 AI 同类题工作室即将上线。',
          ),
      widget.settingsTabBuilder?.call(context) ??
          const _PlaceholderTabScreen(
            title: '设置',
            icon: Icons.settings_outlined,
            message: 'AI 接口配置、判分偏好与备份恢复即将上线。',
          ),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          for (var i = 0; i < pages.length; i++)
            TickerMode(
              enabled: _selectedIndex == i,
              child: pages[i],
            ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: _onTabSelected,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.quiz_outlined),
            selectedIcon: Icon(Icons.quiz),
            label: '刷题',
          ),
          NavigationDestination(
            icon: Icon(Icons.library_books_outlined),
            selectedIcon: Icon(Icons.library_books),
            label: '题库',
          ),
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book),
            label: '错题本',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: '设置',
          ),
        ],
      ),
    );
  }
}

class _PlaceholderTabScreen extends StatelessWidget {
  const _PlaceholderTabScreen({
    required this.title,
    required this.icon,
    required this.message,
  });

  final String title;
  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                title,
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
