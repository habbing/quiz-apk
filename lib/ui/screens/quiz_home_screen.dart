import 'package:material_ui/material_ui.dart';

import '../../models/exam.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'exam_result_screen.dart';
import 'exam_taking_screen.dart';

/// Main quiz dashboard screen with KPI overview, resumable exam banner,
/// simulation/custom exam generation, and recent submitted paper history.
class QuizHomeScreen extends StatefulWidget {
  const QuizHomeScreen({
    super.key,
    required this.controller,
    this.onOpenSimilarStudio,
  });

  final AppController controller;
  final SimilarStudioCallback? onOpenSimilarStudio;

  @override
  State<QuizHomeScreen> createState() => _QuizHomeScreenState();
}

class _QuizHomeScreenState extends State<QuizHomeScreen> {
  bool _isGenerating = false;

  Future<bool> _confirmReplaceInProgress() async {
    if (widget.controller.inProgressPaper == null) return true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('存在未完成的试卷'),
        content: const Text('当前有一份作答中的试卷。开始新试卷后，首页将继续优先展示新试卷（旧试卷记录仍会保留）。确定开始新试卷吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('开始新试卷'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _startSimulationExam() async {
    if (_isGenerating) return;
    if (!await _confirmReplaceInProgress()) return;
    if (!mounted) return;

    setState(() => _isGenerating = true);
    try {
      final result = await widget.controller.examEngine.generateSimulationExam(
        settings: widget.controller.settings,
      );
      if (!mounted) return;
      if (result.paper.items.isEmpty) {
        _showSnack(result.notice ?? '当前题库暂无可用题目');
        return;
      }

      // Persist in_progress paper immediately before opening ExamTakingScreen.
      await widget.controller.examRepo.savePaper(result.paper);
      await widget.controller.refreshDashboard();
      if (!mounted) return;

      if (result.notice != null) {
        _showSnack(result.notice!);
      }
      await _openExamPaper(result.paper.id);
    } catch (e) {
      if (!mounted) return;
      _showSnack('组卷失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isGenerating = false);
      }
    }
  }

  Future<void> _openCustomExamSheet() async {
    if (_isGenerating) return;
    await widget.controller.refreshDashboard();
    if (!mounted) return;

    final config = await showModalBottomSheet<ExamConfig>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CustomExamSheet(controller: widget.controller),
    );
    if (config == null || !mounted) return;

    if (!await _confirmReplaceInProgress()) return;
    if (!mounted) return;

    setState(() => _isGenerating = true);
    try {
      final moduleName = config.moduleId == null
          ? null
          : widget.controller.moduleNameFor(config.moduleId!);
      final title = moduleName != null ? '专项练习 · $moduleName' : '自定义练习卷';
      final result = await widget.controller.examEngine.generateCustomExam(
        config: config,
        title: title,
      );
      if (!mounted) return;
      if (result.paper.items.isEmpty) {
        _showSnack(result.notice ?? '当前筛选条件下暂无可用题目');
        return;
      }

      await widget.controller.examRepo.savePaper(result.paper);
      await widget.controller.refreshDashboard();
      if (!mounted) return;

      if (result.notice != null) {
        _showSnack(result.notice!);
      }
      await _openExamPaper(result.paper.id);
    } catch (e) {
      if (!mounted) return;
      _showSnack('自定义组卷失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isGenerating = false);
      }
    }
  }

  Future<void> _openExamPaper(String paperId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExamTakingScreen(
          controller: widget.controller,
          paperId: paperId,
          onOpenSimilarStudio: widget.onOpenSimilarStudio,
        ),
      ),
    );
    if (mounted) {
      await widget.controller.refreshDashboard();
    }
  }

  Future<void> _openResult(String paperId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExamResultScreen(
          controller: widget.controller,
          paperId: paperId,
          onOpenSimilarStudio: widget.onOpenSimilarStudio,
        ),
      ),
    );
    if (mounted) {
      await widget.controller.refreshDashboard();
    }
  }

  Future<void> _confirmDiscardInProgress(ExamPaper paper) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃未完成试卷'),
        content: Text('确定删除「${paper.title}」的当前作答进度吗？此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认放弃'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.controller.discardInProgressPaper(paper.id);
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final semantics = QuizSemanticColors.of(context);
        final scheme = Theme.of(context).colorScheme;
        final inProgress = ctrl.inProgressPaper;
        final accuracyText = ctrl.recentPapers.isEmpty
            ? '--'
            : '${(ctrl.recentAccuracy * 100).round()}%';

        return Scaffold(
          appBar: AppBar(
            title: const Text('政刷通'),
          ),
          body: RefreshIndicator(
            onRefresh: ctrl.refreshDashboard,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                Text(
                  '政治选择题离线刷题 · 严格判分 · 智能复盘',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 14),
                _DashboardCard(
                  formalBankCount: ctrl.formalBankCount,
                  activeMistakeCount: ctrl.activeMistakeCount,
                  totalAnsweredCount: ctrl.totalAnsweredCount,
                  recentAccuracyText: accuracyText,
                  semantics: semantics,
                ),
                if (inProgress != null) ...[
                  const SizedBox(height: 14),
                  _ResumeBanner(
                    paper: inProgress,
                    semantics: semantics,
                    onResume: () => _openExamPaper(inProgress.id),
                    onDiscard: () => _confirmDiscardInProgress(inProgress),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _isGenerating ? null : _startSimulationExam,
                  icon: _isGenerating
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : const Icon(Icons.assignment_outlined),
                  label: const Text('政治仿真卷（16单选+17多选）'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _isGenerating ? null : _openCustomExamSheet,
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('自定义出卷'),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Text(
                      '最近考试记录',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    if (ctrl.recentPapers.isNotEmpty)
                      Text(
                        '共 ${ctrl.recentPapers.length} 场',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (ctrl.recentPapers.isEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 28,
                        horizontal: 16,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.history_edu_outlined,
                            size: 38,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            '暂无考试记录',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '点击上方「政治仿真卷」或「自定义出卷」开始练习',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  for (final paper in ctrl.recentPapers) ...[
                    _RecentPaperTile(
                      paper: paper,
                      breakdown: ctrl.examEngine.gradeSnapshots(paper),
                      semantics: semantics,
                      onTap: () => _openResult(paper.id),
                    ),
                    const SizedBox(height: 10),
                  ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DashboardCard extends StatelessWidget {
  const _DashboardCard({
    required this.formalBankCount,
    required this.activeMistakeCount,
    required this.totalAnsweredCount,
    required this.recentAccuracyText,
    required this.semantics,
  });

  final int formalBankCount;
  final int activeMistakeCount;
  final int totalAnsweredCount;
  final String recentAccuracyText;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: _KpiTile(
                    label: '正式题库总量',
                    value: '$formalBankCount',
                    unit: '题',
                    color: semantics.academicNavy,
                    icon: Icons.library_books_outlined,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _KpiTile(
                    label: '待攻克错题',
                    value: '$activeMistakeCount',
                    unit: '题',
                    color: activeMistakeCount > 0
                        ? semantics.wrong
                        : semantics.correct,
                    icon: Icons.error_outline,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _KpiTile(
                    label: '累计刷题',
                    value: '$totalAnsweredCount',
                    unit: '题',
                    color: semantics.singleChoice,
                    icon: Icons.check_circle_outline,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _KpiTile(
                    label: '近5次正确率',
                    value: recentAccuracyText,
                    unit: '',
                    color: scheme.primary,
                    icon: Icons.insights_rounded,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiTile extends StatelessWidget {
  const _KpiTile({
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
    required this.icon,
  });

  final String label;
  final String value;
  final String unit;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: color,
                  height: 1.0,
                ),
              ),
              if (unit.isNotEmpty) ...[
                const SizedBox(width: 3),
                Text(
                  unit,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _ResumeBanner extends StatelessWidget {
  const _ResumeBanner({
    required this.paper,
    required this.semantics,
    required this.onResume,
    required this.onDiscard,
  });

  final ExamPaper paper;
  final QuizSemanticColors semantics;
  final VoidCallback onResume;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final answeredCount = paper.items
        .where((i) => (paper.answers[i.questionId] ?? const []).isNotEmpty)
        .length;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: semantics.warningContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: semantics.warning.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.play_circle_outline, color: semantics.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '继续上次未完成的试卷',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: semantics.warning,
                  ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onDiscard,
                child: const Text('放弃'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${paper.title} · 已答 $answeredCount/${paper.items.length} 题 · 已用时 ${formatElapsedDuration(paper.elapsedSeconds)}',
            style: const TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: semantics.warning,
                foregroundColor: semantics.onWarning,
                minimumSize: const Size(0, 42),
              ),
              onPressed: onResume,
              child: const Text('继续作答'),
            ),
          ),
        ],
      ),
    );
  }
}

class _RecentPaperTile extends StatelessWidget {
  const _RecentPaperTile({
    required this.paper,
    required this.breakdown,
    required this.semantics,
    required this.onTap,
  });

  final ExamPaper paper;
  final ExamScoreBreakdown breakdown;
  final QuizSemanticColors semantics;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accuracyPct = (breakdown.accuracy * 100).round();
    final accuracyColor = breakdown.accuracy < 0.6
        ? semantics.wrong
        : breakdown.accuracy < 0.8
            ? semantics.warning
            : semantics.correct;
    final timestamp = formatExamTimestamp(paper.submittedAt ?? paper.createdAt);

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: accuracyColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: Text(
                    '$accuracyPct%',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: accuracyColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      paper.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '得分 ${formatScoreValue(breakdown.totalScore)}/${formatScoreValue(breakdown.maxScore)} 分'
                      ' · 单选${breakdown.singleCorrect}/${breakdown.singleTotal}'
                      ' 多选${breakdown.multipleCorrect}/${breakdown.multipleTotal}',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$timestamp · 用时 ${formatElapsedDuration(paper.elapsedSeconds)}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CustomExamSheet extends StatefulWidget {
  const _CustomExamSheet({required this.controller});

  final AppController controller;

  @override
  State<_CustomExamSheet> createState() => _CustomExamSheetState();
}

class _CustomExamSheetState extends State<_CustomExamSheet> {
  String? _selectedPackId;
  String? _selectedModuleId;
  final Set<String> _selectedKps = {};
  ExamSelectionStrategy _strategy = ExamSelectionStrategy.all;
  bool _verifiedOnly = false;
  late int _singleCount;
  late int _multipleCount;
  late double _singleScore;
  late double _multipleScore;
  bool _shuffleQuestions = true;
  late bool _shuffleOptions;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final settings = widget.controller.settings;
    _singleCount = 16;
    _multipleCount = 17;
    _singleScore = settings.defaultSingleScore;
    _multipleScore = settings.defaultMultiScore;
    _shuffleOptions = settings.defaultShuffleOptions;
  }

  void _submit() {
    if (_singleCount + _multipleCount <= 0) {
      setState(() {
        _validationError = '单选题与多选题数量之和必须大于 0';
      });
      return;
    }
    Navigator.of(context).pop(
      ExamConfig(
        packId: _selectedPackId,
        moduleId: _selectedModuleId,
        knowledgePoints: _selectedKps.toList(),
        strategy: _strategy,
        verifiedOnly: _verifiedOnly,
        singleCount: _singleCount,
        multipleCount: _multipleCount,
        singleScore: _singleScore,
        multipleScore: _multipleScore,
        shuffleQuestions: _shuffleQuestions,
        shuffleOptions: _shuffleOptions,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final kps = ctrl.importedKnowledgePoints;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          minChildSize: 0.5,
          maxChildSize: 0.94,
          builder: (_, scrollController) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                child: Row(
                  children: [
                    Text(
                      '自定义出卷',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                  children: [
                    _SectionLabel('题库来源'),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String?>(
                      initialValue: _selectedPackId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: '选择题库包',
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('全部正式题库'),
                        ),
                        for (final pack in ctrl.packs)
                          DropdownMenuItem<String?>(
                            value: pack.id,
                            child: Text(
                              pack.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) =>
                          setState(() => _selectedPackId = value),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      initialValue: _selectedModuleId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: '所属模块',
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('全部模块'),
                        ),
                        for (final module in ctrl.modules)
                          DropdownMenuItem<String?>(
                            value: module.id,
                            child: Text(module.name),
                          ),
                      ],
                      onChanged: (value) =>
                          setState(() => _selectedModuleId = value),
                    ),
                    const SizedBox(height: 16),
                    _SectionLabel('知识点筛选（仅限您导入的题库）'),
                    const SizedBox(height: 8),
                    if (kps.isEmpty)
                      Text(
                        '导入个人题库并标注/整理知识点后，此处可按知识点定向出卷。',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final kp in kps.take(30))
                            FilterChip(
                              label: Text(kp),
                              selected: _selectedKps.contains(kp),
                              onSelected: (selected) {
                                setState(() {
                                  if (selected) {
                                    _selectedKps.add(kp);
                                  } else {
                                    _selectedKps.remove(kp);
                                  }
                                });
                              },
                            ),
                        ],
                      ),
                    const SizedBox(height: 16),
                    _SectionLabel('抽题策略'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final strategy in ExamSelectionStrategy.values)
                          ChoiceChip(
                            label: Text(strategy.label),
                            selected: _strategy == strategy,
                            onSelected: (_) =>
                                setState(() => _strategy = strategy),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _SectionLabel('题量与分值'),
                    const SizedBox(height: 8),
                    _CountScoreRow(
                      label: '单选题',
                      count: _singleCount,
                      score: _singleScore,
                      onCountChanged: (val) => setState(() {
                        _singleCount = val;
                        _validationError = null;
                      }),
                      onScoreChanged: (val) =>
                          setState(() => _singleScore = val),
                    ),
                    const SizedBox(height: 10),
                    _CountScoreRow(
                      label: '多选题',
                      count: _multipleCount,
                      score: _multipleScore,
                      onCountChanged: (val) => setState(() {
                        _multipleCount = val;
                        _validationError = null;
                      }),
                      onScoreChanged: (val) =>
                          setState(() => _multipleScore = val),
                    ),
                    if (_validationError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _validationError!,
                        style: TextStyle(
                          color: scheme.error,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('排除AI推断/待复核答案'),
                      subtitle: const Text('仅包含原文提供或已人工复核答案的题目'),
                      value: _verifiedOnly,
                      onChanged: (value) =>
                          setState(() => _verifiedOnly = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('打乱题目顺序'),
                      value: _shuffleQuestions,
                      onChanged: (value) =>
                          setState(() => _shuffleQuestions = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('打乱选项顺序'),
                      subtitle: const Text('判分仍按原选项映射严格比对'),
                      value: _shuffleOptions,
                      onChanged: (value) =>
                          setState(() => _shuffleOptions = value),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _submit,
                    child: Text(
                      '开始组卷（共 ${_singleCount + _multipleCount} 题 · '
                      '${formatScoreValue(_singleCount * _singleScore + _multipleCount * _multipleScore)} 分）',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
    );
  }
}

class _CountScoreRow extends StatelessWidget {
  const _CountScoreRow({
    required this.label,
    required this.count,
    required this.score,
    required this.onCountChanged,
    required this.onScoreChanged,
  });

  final String label;
  final int count;
  final double score;
  final ValueChanged<int> onCountChanged;
  final ValueChanged<double> onScoreChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 48,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: count > 0 ? () => onCountChanged(count - 1) : null,
            icon: const Icon(Icons.remove_circle_outline),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 38),
            child: Text(
              '$count题',
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: count < 100 ? () => onCountChanged(count + 1) : null,
            icon: const Icon(Icons.add_circle_outline),
          ),
          const Spacer(),
          Builder(
            builder: (_) {
              final options = <double>{0.5, 1.0, 1.5, 2.0, 3.0, 4.0, score}
                  .toList()
                ..sort();
              return DropdownButton<double>(
                value: score,
                isDense: true,
                underline: const SizedBox.shrink(),
                items: options
                    .map(
                      (v) => DropdownMenuItem<double>(
                        value: v,
                        child: Text('${formatScoreValue(v)}分/题'),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  if (val != null) onScoreChanged(val);
                },
              );
            },
          ),
        ],
      ),
    );
  }
}
