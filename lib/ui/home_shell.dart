import 'package:material_ui/material_ui.dart';

import '../state/app_controller.dart';
import 'screens/bank_screen.dart';
import 'screens/exam_result_screen.dart';
import 'screens/mistakes_screen.dart';
import 'screens/quiz_home_screen.dart';
import 'screens/settings_screen.dart';

/// Root 4-tab shell (`刷题`, `题库`, `错题本`, `设置`) with replaceable tab
/// builders for testing overrides.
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
    if (index == 0 || index == 2) {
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
          MistakesScreen(
            controller: widget.controller,
            onOpenSimilarStudio: widget.onOpenSimilarStudio,
          ),
      widget.settingsTabBuilder?.call(context) ??
          SettingsScreen(controller: widget.controller),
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
