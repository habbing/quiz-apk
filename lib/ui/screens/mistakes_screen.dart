import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/mistake.dart';
import '../../models/question.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import '../widgets/import_file_launcher.dart';
import 'exam_result_screen.dart';
import 'exam_taking_screen.dart';
import 'import_flow_screen.dart';
import 'mistake_detail_screen.dart';
import 'similar_studio_screen.dart';

/// Mistake notebook screen with active/mastered summary stats, top-3 weak
/// knowledge-point chips, multi-dimensional filters, sorting, and multi-select
/// redo / AI similar-question actions.
class MistakesScreen extends StatefulWidget {
  const MistakesScreen({
    super.key,
    required this.controller,
    this.onOpenSimilarStudio,
  });

  final AppController controller;
  final SimilarStudioCallback? onOpenSimilarStudio;

  @override
  State<MistakesScreen> createState() => _MistakesScreenState();
}

class _MistakesScreenState extends State<MistakesScreen> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  List<MistakeRecord> _records = const [];
  Map<String, Question> _questionsById = {};
  List<({String name, int count})> _weakKnowledgePoints = const [];
  int _activeCount = 0;
  int _masteredCount = 0;

  MistakeStatus? _selectedStatus;
  String? _selectedModuleId;
  String? _selectedKnowledgePoint;
  MistakeSortOrder _sortOrder = MistakeSortOrder.lastWrongAtDesc;
  String _searchQuery = '';

  bool _isMultiSelectMode = false;
  final Set<String> _selectedIds = {};
  bool _isLoading = true;
  bool _hasLoadedOnce = false;
  bool _isStartingRedo = false;
  bool _isPickingFile = false;

  bool _lastControllerLoading = false;
  int _lastActiveCount = -1;
  int _lastMasteredCount = -1;
  int _lastModuleCount = -1;
  int _querySeq = 0;

  @override
  void initState() {
    super.initState();
    _syncSnapshot();
    widget.controller.addListener(_onControllerChanged);
    _loadMistakes();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _syncSnapshot() {
    final ctrl = widget.controller;
    _lastControllerLoading = ctrl.isLoading;
    _lastActiveCount = ctrl.activeMistakeCount;
    _lastMasteredCount = ctrl.masteredMistakeCount;
    _lastModuleCount = ctrl.modules.length;
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final ctrl = widget.controller;
    final finishedRefresh = _lastControllerLoading && !ctrl.isLoading;
    final countersChanged = ctrl.activeMistakeCount != _lastActiveCount ||
        ctrl.masteredMistakeCount != _lastMasteredCount ||
        ctrl.modules.length != _lastModuleCount;

    if (_selectedModuleId != null &&
        !ctrl.modules.any((m) => m.id == _selectedModuleId)) {
      _selectedModuleId = null;
    }

    _syncSnapshot();
    if (finishedRefresh || countersChanged) {
      _loadMistakes();
    } else {
      setState(() {});
    }
  }

  bool get _hasActiveFilters =>
      _selectedStatus != null ||
      _selectedModuleId != null ||
      _selectedKnowledgePoint != null ||
      _searchQuery.isNotEmpty;

  Future<void> _loadMistakes() async {
    final seq = ++_querySeq;
    if (mounted && !_hasLoadedOnce) {
      setState(() => _isLoading = true);
    }
    try {
      final counts =
          await widget.controller.mistakeRepo.countActiveAndMastered();
      final weakKps = await widget.controller.mistakeRepo
          .getTopWeakKnowledgePoints(limit: 3);
      final records = await widget.controller.mistakeRepo.queryMistakes(
        MistakeFilter(
          status: _selectedStatus,
          moduleId: _selectedModuleId,
          knowledgePoint: _selectedKnowledgePoint,
          searchQuery: _searchQuery.isEmpty ? null : _searchQuery,
          sortBy: _sortOrder,
        ),
      );
      final questions = records.isEmpty
          ? const <Question>[]
          : await widget.controller.questionRepo
              .getQuestionsByIds(records.map((r) => r.questionId));
      final questionMap = {for (final q in questions) q.id: q};

      if (!mounted || seq != _querySeq) return;
      final visibleIds = {for (final r in records) r.questionId};
      setState(() {
        _activeCount = counts.active;
        _masteredCount = counts.mastered;
        _weakKnowledgePoints = weakKps;
        _records = records;
        _questionsById = questionMap;
        _selectedIds.retainAll(visibleIds);
        _isLoading = false;
        _hasLoadedOnce = true;
      });
    } catch (e) {
      if (!mounted || seq != _querySeq) return;
      setState(() {
        _isLoading = false;
        _hasLoadedOnce = true;
      });
      _showSnack('加载错题本失败：$e');
    }
  }

  Future<void> _refreshAll() async {
    await widget.controller.refreshDashboard();
    await _loadMistakes();
  }

  void _resetFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _selectedStatus = null;
      _selectedModuleId = null;
      _selectedKnowledgePoint = null;
      _searchQuery = '';
      _sortOrder = MistakeSortOrder.lastWrongAtDesc;
    });
    _loadMistakes();
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() => _searchQuery = value.trim());
      _loadMistakes();
    });
  }

  void _toggleMultiSelectMode() {
    setState(() {
      _isMultiSelectMode = !_isMultiSelectMode;
      if (!_isMultiSelectMode) {
        _selectedIds.clear();
      }
    });
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectedIds.length == _records.length && _records.isNotEmpty) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(_records.map((r) => r.questionId));
      }
    });
  }

  void _toggleItemSelected(String questionId) {
    setState(() {
      if (!_selectedIds.add(questionId)) {
        _selectedIds.remove(questionId);
      }
    });
  }

  void _enterMultiSelectWith(String questionId) {
    setState(() {
      _isMultiSelectMode = true;
      _selectedIds.add(questionId);
    });
  }

  Future<void> _openModulePicker() async {
    final modules = widget.controller.modules;
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
                child: Row(
                  children: [
                    Text(
                      '按模块筛选',
                      style: Theme.of(sheetContext)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ListTile(
                      leading: Icon(
                        _selectedModuleId == null
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                      ),
                      title: const Text('全部模块'),
                      onTap: () => Navigator.of(sheetContext).pop(''),
                    ),
                    for (final module in modules)
                      ListTile(
                        leading: Icon(
                          _selectedModuleId == module.id
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                        ),
                        title: Text(module.name),
                        onTap: () => Navigator.of(sheetContext).pop(module.id),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedModuleId = picked.isEmpty ? null : picked;
    });
    await _loadMistakes();
  }

  Future<void> _openMistakeDetail(String questionId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MistakeDetailScreen(
          controller: widget.controller,
          questionId: questionId,
          onOpenSimilarStudio: widget.onOpenSimilarStudio,
        ),
      ),
    );
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _redoSelectedMistakes() async {
    if (_isStartingRedo || _selectedIds.isEmpty) return;
    setState(() => _isStartingRedo = true);
    try {
      final selectedQuestions = await widget.controller.questionRepo
          .getQuestionsByIds(_selectedIds.toList());
      final paper = await widget.controller.examEngine.createPaperFromQuestions(
        title: '错题重做训练',
        questions: selectedQuestions,
        settings: widget.controller.settings,
        shuffleQuestions: false,
        shuffleOptions: widget.controller.settings.defaultShuffleOptions,
      );
      if (paper.items.isEmpty) {
        if (!mounted) return;
        _showSnack('选中的错题暂不可重做（可能已被删除或缺少答案）');
        return;
      }
      await widget.controller.examRepo.savePaper(paper);
      unawaited(widget.controller.refreshDashboard());
      if (!mounted) return;
      setState(() {
        _isMultiSelectMode = false;
        _selectedIds.clear();
      });
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ExamTakingScreen(
            controller: widget.controller,
            paperId: paper.id,
            onOpenSimilarStudio: widget.onOpenSimilarStudio,
          ),
        ),
      );
      if (mounted) {
        await _refreshAll();
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('创建错题重做试卷失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isStartingRedo = false);
      }
    }
  }

  Future<void> _openSimilarForSelected() async {
    if (_selectedIds.isEmpty) return;
    final ids = _selectedIds.toList();
    final callback = widget.onOpenSimilarStudio;
    if (callback != null) {
      callback(context, ids);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SimilarStudioScreen(
          controller: widget.controller,
          initialMistakeQuestionIds: ids,
        ),
      ),
    );
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _openSimilarForWeakKp(String kp) async {
    try {
      final activeMistakes = await widget.controller.mistakeRepo.queryMistakes(
        MistakeFilter(
          status: MistakeStatus.active,
          knowledgePoint: kp,
        ),
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SimilarStudioScreen(
            controller: widget.controller,
            initialMistakeQuestionIds:
                activeMistakes.map((m) => m.questionId).take(8).toList(),
            initialKnowledgePoints: [kp],
          ),
        ),
      );
      if (mounted) {
        await _refreshAll();
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('打开同类题工作室失败：$e');
    }
  }

  Future<void> _pickAndImportMistakeFile() async {
    if (_isPickingFile) return;
    setState(() => _isPickingFile = true);
    try {
      final imported = await pickAndLaunchFileImport(
        context,
        controller: widget.controller,
        targetMistakeBook: true,
        onMessage: _showSnack,
      );
      if (mounted && imported) {
        await _refreshAll();
      }
    } finally {
      if (mounted) {
        setState(() => _isPickingFile = false);
      }
    }
  }

  Future<void> _openPasteMistakeImport() async {
    if (_isPickingFile) return;
    final imported = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ImportFlowScreen(
          controller: widget.controller,
          initialPasteMode: true,
          targetMistakeBook: true,
        ),
      ),
    );
    if (mounted && imported == true) {
      await _refreshAll();
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final semantics = QuizSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final selectedModuleName = _selectedModuleId == null
        ? '全部模块'
        : widget.controller.moduleNameFor(_selectedModuleId!);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isMultiSelectMode ? '已选 ${_selectedIds.length} 题' : '错题本',
        ),
        actions: [
          if (_isMultiSelectMode) ...[
            TextButton(
              onPressed: _records.isEmpty ? null : _toggleSelectAll,
              child: Text(
                _selectedIds.length == _records.length && _records.isNotEmpty
                    ? '全不选'
                    : '全选',
              ),
            ),
            TextButton(
              onPressed: _toggleMultiSelectMode,
              child: const Text('取消'),
            ),
          ] else if (_records.isNotEmpty)
            TextButton.icon(
              onPressed: _toggleMultiSelectMode,
              icon: const Icon(Icons.checklist_rounded, size: 18),
              label: const Text('多选'),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshAll,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            _HeaderStatsCard(
              activeCount: _activeCount,
              masteredCount: _masteredCount,
              weakKnowledgePoints: _weakKnowledgePoints,
              selectedKnowledgePoint: _selectedKnowledgePoint,
              semantics: semantics,
              onTapWeakKp: (kp) {
                setState(() {
                  _selectedKnowledgePoint =
                      _selectedKnowledgePoint == kp ? null : kp;
                });
                _loadMistakes();
              },
            ),
            if (!_isMultiSelectMode) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 11,
                        ),
                      ),
                      onPressed:
                          _isPickingFile ? null : _pickAndImportMistakeFile,
                      icon: _isPickingFile
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          : const Icon(Icons.upload_file_outlined, size: 18),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '导入错题文件',
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 11,
                        ),
                      ),
                      onPressed:
                          _isPickingFile ? null : _openPasteMistakeImport,
                      icon: const Icon(Icons.content_paste_outlined, size: 18),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '粘贴错题',
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (_selectedKnowledgePoint != null) ...[
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: semantics.warningContainer.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.filter_alt_outlined,
                      size: 16,
                      color: semantics.warning,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '当前考点：$_selectedKnowledgePoint',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: semantics.warning,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () =>
                          _openSimilarForWeakKp(_selectedKnowledgePoint!),
                      child: const Text(
                        'AI 攻克',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '清除考点筛选',
                      onPressed: () {
                        setState(() => _selectedKnowledgePoint = null);
                        _loadMistakes();
                      },
                      icon: const Icon(Icons.close, size: 16),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索题干、选项、知识点或笔记…',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空搜索',
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchDebounce?.cancel();
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                          _loadMistakes();
                        },
                      ),
              ),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text('全部 (${_activeCount + _masteredCount})'),
                    selected: _selectedStatus == null,
                    onSelected: (_) {
                      setState(() => _selectedStatus = null);
                      _loadMistakes();
                    },
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text('待攻克 ($_activeCount)'),
                    selected: _selectedStatus == MistakeStatus.active,
                    onSelected: (_) {
                      setState(() => _selectedStatus = MistakeStatus.active);
                      _loadMistakes();
                    },
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text('已掌握 ($_masteredCount)'),
                    selected: _selectedStatus == MistakeStatus.mastered,
                    onSelected: (_) {
                      setState(() => _selectedStatus = MistakeStatus.mastered);
                      _loadMistakes();
                    },
                  ),
                  const SizedBox(width: 8),
                  ActionChip(
                    avatar: const Icon(Icons.folder_outlined, size: 16),
                    label: Text(selectedModuleName),
                    onPressed: _openModulePicker,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text(
                    '排序：',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('最近出错'),
                    selected: _sortOrder == MistakeSortOrder.lastWrongAtDesc,
                    onSelected: (_) {
                      if (_sortOrder == MistakeSortOrder.lastWrongAtDesc) {
                        return;
                      }
                      setState(
                        () => _sortOrder = MistakeSortOrder.lastWrongAtDesc,
                      );
                      _loadMistakes();
                    },
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('出错次数降序'),
                    selected: _sortOrder == MistakeSortOrder.wrongCountDesc,
                    onSelected: (_) {
                      if (_sortOrder == MistakeSortOrder.wrongCountDesc) return;
                      setState(
                        () => _sortOrder = MistakeSortOrder.wrongCountDesc,
                      );
                      _loadMistakes();
                    },
                  ),
                  const SizedBox(width: 8),
                  if (_hasActiveFilters)
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: _resetFilters,
                      child: const Text('重置', style: TextStyle(fontSize: 12.5)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_records.isEmpty)
              _EmptyMistakesView(
                hasAnyMistakes: _activeCount + _masteredCount > 0,
                hasFilters: _hasActiveFilters,
                onResetFilters: _resetFilters,
              )
            else
              for (final record in _records) ...[
                _MistakeListCard(
                  record: record,
                  question: _questionsById[record.questionId],
                  moduleName: _questionsById[record.questionId] == null
                      ? ''
                      : widget.controller
                          .moduleNameFor(_questionsById[record.questionId]!.moduleId),
                  multiSelectMode: _isMultiSelectMode,
                  selected: _selectedIds.contains(record.questionId),
                  semantics: semantics,
                  onTap: () {
                    if (_isMultiSelectMode) {
                      _toggleItemSelected(record.questionId);
                    } else {
                      _openMistakeDetail(record.questionId);
                    }
                  },
                  onLongPress: () => _enterMultiSelectWith(record.questionId),
                ),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
      bottomNavigationBar: _isMultiSelectMode
          ? SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLowest,
                  border: Border(
                    top: BorderSide(color: semantics.cardBorder),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          textStyle: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: (_selectedIds.isEmpty || _isStartingRedo)
                            ? null
                            : _redoSelectedMistakes,
                        icon: _isStartingRedo
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: scheme.onSurfaceVariant,
                                ),
                              )
                            : const Icon(Icons.replay_outlined, size: 18),
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '重做选中错题 (${_selectedIds.length})',
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          textStyle: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: _selectedIds.isEmpty
                            ? null
                            : _openSimilarForSelected,
                        icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'AI 整理类似题 (${_selectedIds.length})',
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null,
    );
  }
}

class _HeaderStatsCard extends StatelessWidget {
  const _HeaderStatsCard({
    required this.activeCount,
    required this.masteredCount,
    required this.weakKnowledgePoints,
    required this.selectedKnowledgePoint,
    required this.semantics,
    required this.onTapWeakKp,
  });

  final int activeCount;
  final int masteredCount;
  final List<({String name, int count})> weakKnowledgePoints;
  final String? selectedKnowledgePoint;
  final QuizSemanticColors semantics;
  final ValueChanged<String> onTapWeakKp;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: _MiniMetricTile(
                    label: '待攻克',
                    value: '$activeCount',
                    color: semantics.wrong,
                    bg: semantics.wrongContainer.withValues(alpha: 0.45),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _MiniMetricTile(
                    label: '已掌握',
                    value: '$masteredCount',
                    color: semantics.correct,
                    bg: semantics.correctContainer.withValues(alpha: 0.45),
                  ),
                ),
              ],
            ),
            if (weakKnowledgePoints.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                '高频薄弱知识点（点击筛选）',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final kp in weakKnowledgePoints)
                    FilterChip(
                      label: Text(
                        '${kp.name} · 错${kp.count}次',
                        style: const TextStyle(fontSize: 12),
                      ),
                      selected: selectedKnowledgePoint == kp.name,
                      onSelected: (_) => onTapWeakKp(kp.name),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniMetricTile extends StatelessWidget {
  const _MiniMetricTile({
    required this.label,
    required this.value,
    required this.color,
    required this.bg,
  });

  final String label;
  final String value;
  final Color color;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: color,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

class _MistakeListCard extends StatelessWidget {
  const _MistakeListCard({
    required this.record,
    required this.question,
    required this.moduleName,
    required this.multiSelectMode,
    required this.selected,
    required this.semantics,
    required this.onTap,
    required this.onLongPress,
  });

  final MistakeRecord record;
  final Question? question;
  final String moduleName;
  final bool multiSelectMode;
  final bool selected;
  final QuizSemanticColors semantics;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final q = question;
    final isMastered = record.status == MistakeStatus.mastered;
    final isSingle = q?.type == QuestionType.single;
    final wrongText = record.lastWrongChoices.isEmpty
        ? '未作答'
        : record.lastWrongChoices.join('');

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.fromLTRB(multiSelectMode ? 6 : 14, 12, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (multiSelectMode)
                Padding(
                  padding: const EdgeInsets.only(right: 4, top: 2),
                  child: Checkbox(
                    value: selected,
                    onChanged: (_) => onTap(),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (q != null)
                          _TagBadge(
                            label: isSingle ? '单选' : '多选',
                            fg: isSingle
                                ? semantics.singleChoice
                                : semantics.multipleChoice,
                            bg: isSingle
                                ? semantics.singleChoiceContainer
                                : semantics.multipleChoiceContainer,
                          ),
                        _TagBadge(
                          label: isMastered ? '已掌握' : '待攻克',
                          fg: isMastered ? semantics.correct : semantics.warning,
                          bg: isMastered
                              ? semantics.correctContainer
                              : semantics.warningContainer,
                        ),
                        _TagBadge(
                          label: '错 ${record.wrongCount} 次',
                          fg: semantics.wrong,
                          bg: semantics.wrongContainer,
                        ),
                        if (q != null && !q.inBank)
                          _TagBadge(
                            label: q.source == QuestionSource.aiGenerated
                                ? 'AI临时题'
                                : '仅错题本',
                            fg: semantics.academicNavy,
                            bg: scheme.secondaryContainer,
                          ),
                        if (moduleName.isNotEmpty)
                          _TagBadge(
                            label: moduleName,
                            fg: scheme.onSurfaceVariant,
                            bg: scheme.surfaceContainer,
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      q?.stem ?? '题目已不可用（ID: ${record.questionId}）',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.45,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (q != null && q.knowledgePoints.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final kp in q.knowledgePoints.take(4))
                            Text(
                              '# $kp',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: semantics.academicNavy,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  '上次错选：$wrongText',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: semantics.wrong,
                                  ),
                                ),
                              ),
                              if (record.note.trim().isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.sticky_note_2_outlined,
                                  size: 14,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ],
                              if (record.aiDeepAnalysis.trim().isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.psychology_outlined,
                                  size: 14,
                                  color: semantics.multipleChoice,
                                ),
                              ],
                            ],
                          ),
                          if (record.lastWrongAt > 0)
                            Text(
                              formatExamTimestamp(record.lastWrongAt),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TagBadge extends StatelessWidget {
  const _TagBadge({
    required this.label,
    required this.fg,
    required this.bg,
  });

  final String label;
  final Color fg;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _EmptyMistakesView extends StatelessWidget {
  const _EmptyMistakesView({
    required this.hasAnyMistakes,
    required this.hasFilters,
    required this.onResetFilters,
  });

  final bool hasAnyMistakes;
  final bool hasFilters;
  final VoidCallback onResetFilters;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            Icon(
              hasAnyMistakes
                  ? Icons.filter_list_off_outlined
                  : Icons.menu_book_outlined,
              size: 44,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            Text(
              hasAnyMistakes ? '当前筛选条件下暂无错题' : '暂无错题记录',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hasAnyMistakes
                  ? '试试切换状态、模块或清空搜索关键词。'
                  : '在刷题交卷时答错或未作答的题目（含 AI 临时题）会自动收录到这里，也可点击上方“导入错题文件”或“粘贴错题”直接导入。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
            if (hasFilters) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: onResetFilters,
                child: const Text('重置筛选'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
