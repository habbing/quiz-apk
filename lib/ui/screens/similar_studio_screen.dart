import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/ai_similar.dart';
import '../../models/mistake.dart';
import '../../models/question.dart';
import '../../services/openai_compat_client.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'exam_taking_screen.dart';

/// Spoiler-free AI Similar-Question Studio combining AI-generated similar MCQs
/// (persisted via `sessionRepo`) and zero-API local same-topic unpracticed
/// bank matching.
class SimilarStudioScreen extends StatefulWidget {
  const SimilarStudioScreen({
    super.key,
    required this.controller,
    this.initialMistakeQuestionIds = const [],
    this.initialKnowledgePoints = const [],
  });

  final AppController controller;
  final List<String> initialMistakeQuestionIds;
  final List<String> initialKnowledgePoints;

  @override
  State<SimilarStudioScreen> createState() => _SimilarStudioScreenState();
}

class _SimilarStudioScreenState extends State<SimilarStudioScreen>
    with SingleTickerProviderStateMixin {
  static const List<int> _countOptions = [3, 5, 10, 15];
  static const List<String> _quickTagOptions = [
    '专攻易混概念',
    '强化多选干扰项',
    '换角度考查',
    '结合时政材料',
  ];

  late final TabController _tabController;
  final TextEditingController _promptController = TextEditingController();

  List<Question> _sourceQuestions = [];
  List<String> _availableKnowledgePoints = [];
  Set<String> _selectedKnowledgePoints = {};

  int _requestedCount = 5;
  SimilarTypePreference _typePreference = SimilarTypePreference.matchMistakes;
  SimilarDifficulty _difficulty = SimilarDifficulty.examLike;
  final Set<String> _selectedQuickTags = {};

  AiSimilarSession? _aiSession;
  List<SimilarCandidate> _localCandidates = [];
  final Set<String> _revealedCandidateIds = {};

  bool _saveAiToBank = false;
  bool _isInitializing = true;
  bool _isGenerating = false;
  bool _isLoadingLocal = false;
  bool _isStartingPractice = false;
  bool _formExpanded = true;
  String? _aiError;
  int _localQuerySeq = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });
    _initialize();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      final latestSession =
          await widget.controller.sessionRepo.getLatestSimilarSession();

      List<Question> loadedSources = [];
      if (widget.initialMistakeQuestionIds.isNotEmpty) {
        loadedSources = await widget.controller.questionRepo
            .getQuestionsByIds(widget.initialMistakeQuestionIds);
      } else if (widget.initialKnowledgePoints.isNotEmpty) {
        final targetSet = widget.initialKnowledgePoints
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toSet();
        final activeMistakes = await widget.controller.mistakeRepo
            .queryMistakes(const MistakeFilter(status: MistakeStatus.active));
        if (activeMistakes.isNotEmpty) {
          final mistakeQs = await widget.controller.questionRepo
              .getQuestionsByIds(activeMistakes.map((m) => m.questionId));
          loadedSources = mistakeQs
              .where(
                (q) => q.knowledgePoints
                    .any((kp) => targetSet.contains(kp.trim())),
              )
              .take(8)
              .toList();
        }
      } else if (latestSession != null &&
          latestSession.sourceQuestionIds.isNotEmpty) {
        loadedSources = await widget.controller.questionRepo
            .getQuestionsByIds(latestSession.sourceQuestionIds);
      }

      final kps = _collectKnowledgePoints(
        sources: loadedSources,
        explicit: widget.initialKnowledgePoints,
      );

      if (!mounted) return;
      setState(() {
        _aiSession = latestSession;
        _sourceQuestions = loadedSources;
        _availableKnowledgePoints = kps;
        _selectedKnowledgePoints = Set<String>.from(kps);
        _isInitializing = false;
      });

      await _refreshLocalCandidates();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isInitializing = false);
      _showSnack('初始化同类题工作室失败：$e');
    }
  }

  List<String> _collectKnowledgePoints({
    required List<Question> sources,
    required List<String> explicit,
  }) {
    final seen = <String>{};
    final result = <String>[];
    for (final kp in explicit) {
      final trimmed = kp.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        result.add(trimmed);
      }
    }
    for (final q in sources) {
      for (final kp in q.knowledgePoints) {
        final trimmed = kp.trim();
        if (trimmed.isNotEmpty && seen.add(trimmed)) {
          result.add(trimmed);
        }
      }
    }
    return result;
  }

  Future<void> _refreshLocalCandidates() async {
    final seq = ++_localQuerySeq;
    if (_sourceQuestions.isEmpty && _selectedKnowledgePoints.isEmpty) {
      if (mounted) {
        setState(() {
          _localCandidates = const [];
          _isLoadingLocal = false;
        });
      }
      return;
    }

    if (mounted) {
      setState(() => _isLoadingLocal = true);
    }
    try {
      final previousSelection = {
        for (final c in _localCandidates) c.id: c.selected,
      };
      final matches =
          await widget.controller.aiSimilarService.findLocalUnpracticedSimilar(
        sourceQuestions: _sourceQuestions,
        targetKnowledgePoints: _selectedKnowledgePoints.toList(),
      );
      if (!mounted || seq != _localQuerySeq) return;
      setState(() {
        _localCandidates = [
          for (final c in matches)
            c.copyWith(selected: previousSelection[c.id] ?? true),
        ];
        _isLoadingLocal = false;
      });
    } catch (e) {
      if (!mounted || seq != _localQuerySeq) return;
      setState(() => _isLoadingLocal = false);
      _showSnack('本地同考点匹配失败：$e');
    }
  }

  void _removeSourceQuestion(String questionId) {
    final nextSources =
        _sourceQuestions.where((q) => q.id != questionId).toList();
    final remainingKps = _collectKnowledgePoints(
      sources: nextSources,
      explicit: widget.initialKnowledgePoints,
    );
    setState(() {
      _sourceQuestions = nextSources;
      _availableKnowledgePoints = remainingKps;
      _selectedKnowledgePoints.retainAll(remainingKps);
    });
    _refreshLocalCandidates();
  }

  Future<void> _openAddSourceMistakesSheet() async {
    try {
      final records = await widget.controller.mistakeRepo.queryMistakes(
        const MistakeFilter(sortBy: MistakeSortOrder.lastWrongAtDesc),
      );
      if (!mounted) return;
      if (records.isEmpty) {
        _showSnack('错题本暂时为空，请先刷题积累错题后再选择源错题');
        return;
      }
      final questions = await widget.controller.questionRepo
          .getQuestionsByIds(records.map((r) => r.questionId));
      if (!mounted) return;

      final selectedIds = await showModalBottomSheet<List<String>>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _PickSourceMistakesSheet(
          questions: questions,
          mistakes: {for (final r in records) r.questionId: r},
          initialSelectedIds: _sourceQuestions.map((q) => q.id).toSet(),
        ),
      );
      if (selectedIds == null || !mounted) return;

      final byId = {for (final q in questions) q.id: q};
      final nextSources = [
        for (final id in selectedIds)
          if (byId[id] != null) byId[id]!,
      ];
      final nextKps = _collectKnowledgePoints(
        sources: nextSources,
        explicit: widget.initialKnowledgePoints,
      );
      setState(() {
        _sourceQuestions = nextSources;
        _availableKnowledgePoints = nextKps;
        _selectedKnowledgePoints = Set<String>.from(nextKps);
      });
      await _refreshLocalCandidates();
    } catch (e) {
      if (!mounted) return;
      _showSnack('加载错题列表失败：$e');
    }
  }

  void _removeKnowledgePoint(String kp) {
    setState(() {
      _availableKnowledgePoints =
          _availableKnowledgePoints.where((e) => e != kp).toList();
      _selectedKnowledgePoints.remove(kp);
    });
    _refreshLocalCandidates();
  }

  void _toggleKnowledgePoint(String kp, bool selected) {
    setState(() {
      if (selected) {
        _selectedKnowledgePoints.add(kp);
      } else {
        _selectedKnowledgePoints.remove(kp);
      }
    });
    _refreshLocalCandidates();
  }

  Future<void> _generateSimilarQuestions() async {
    if (_isGenerating) return;
    if (_sourceQuestions.isEmpty) {
      _showSnack('请至少选择一道源错题作为 AI 出题依据');
      return;
    }
    if (!widget.controller.settings.hasApiKey) {
      _showSnack('请先在「设置」页配置 API Key 后再使用 AI 生成类似题');
      return;
    }

    setState(() {
      _isGenerating = true;
      _aiError = null;
    });
    try {
      final request = SimilarQuestionRequest(
        sourceQuestionIds: _sourceQuestions.map((q) => q.id).toList(),
        targetKnowledgePoints: _selectedKnowledgePoints.toList(),
        count: _requestedCount,
        typePreference: _typePreference,
        difficulty: _difficulty,
        quickTags: _selectedQuickTags.toList(),
        customPrompt: _promptController.text.trim(),
      );
      final session = await widget.controller.aiSimilarService
          .generateSimilarQuestions(
        request: request,
        settings: widget.controller.settings,
      );
      if (!mounted) return;
      final oldAiIds = {for (final c in _aiCandidates) c.id};
      setState(() {
        _revealedCandidateIds.removeAll(oldAiIds);
        _aiSession = session;
        _formExpanded = false;
      });
      _tabController.animateTo(0);
      _showSnack('已生成 ${session.candidates.length} 道 AI 类似题，答案默认隐藏防剧透');
    } on AiClientException catch (e) {
      if (!mounted) return;
      setState(() => _aiError = e.message);
      _showSnack('生成失败：${e.message}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _aiError = '$e');
      _showSnack('生成失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isGenerating = false);
      }
    }
  }

  Future<void> _persistAiSession(AiSimilarSession session) async {
    try {
      await widget.controller.sessionRepo.saveSimilarSession(session);
    } catch (_) {
      // Non-fatal persistence error; keep UI responsive.
    }
  }

  void _toggleCandidateSelected(SimilarCandidate candidate, bool selected) {
    if (candidate.isAiGenerated && _aiSession != null) {
      final updatedList = [
        for (final c in _aiSession!.candidates)
          c.id == candidate.id ? c.copyWith(selected: selected) : c,
      ];
      final updatedSession = _aiSession!.copyWith(candidates: updatedList);
      setState(() => _aiSession = updatedSession);
      unawaited(_persistAiSession(updatedSession));
    } else {
      setState(() {
        _localCandidates = [
          for (final c in _localCandidates)
            c.id == candidate.id ? c.copyWith(selected: selected) : c,
        ];
      });
    }
  }

  void _setAllSelectedInCurrentTab(bool selected) {
    if (_tabController.index == 0) {
      final session = _aiSession;
      if (session == null || session.candidates.isEmpty) return;
      final updatedList = [
        for (final c in session.candidates) c.copyWith(selected: selected),
      ];
      final updatedSession = session.copyWith(candidates: updatedList);
      setState(() => _aiSession = updatedSession);
      unawaited(_persistAiSession(updatedSession));
    } else {
      if (_localCandidates.isEmpty) return;
      setState(() {
        _localCandidates = [
          for (final c in _localCandidates) c.copyWith(selected: selected),
        ];
      });
    }
  }

  void _toggleRevealAnswer(String candidateId) {
    setState(() {
      if (!_revealedCandidateIds.add(candidateId)) {
        _revealedCandidateIds.remove(candidateId);
      }
    });
  }

  List<SimilarCandidate> get _aiCandidates =>
      _aiSession?.candidates ?? const <SimilarCandidate>[];

  List<SimilarCandidate> get _checkedAiCandidates =>
      _aiCandidates.where((c) => c.selected).toList();

  List<SimilarCandidate> get _checkedLocalCandidates =>
      _localCandidates.where((c) => c.selected).toList();

  List<SimilarCandidate> get _allCheckedCandidates => [
        ..._checkedAiCandidates,
        ..._checkedLocalCandidates,
      ];

  Future<void> _startPractice() async {
    final checked = _allCheckedCandidates;
    if (_isStartingPractice || checked.isEmpty) return;

    setState(() => _isStartingPractice = true);
    try {
      final paper = await widget.controller.aiSimilarService
          .startPracticeFromSelectedCandidates(
        selectedCandidates: checked,
        saveAiToBank: _saveAiToBank,
        settings: widget.controller.settings,
      );
      unawaited(widget.controller.refreshDashboard());
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ExamTakingScreen(
            controller: widget.controller,
            paperId: paper.id,
          ),
        ),
      );
      if (mounted) {
        await widget.controller.refreshDashboard();
        await _refreshLocalCandidates();
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('开始练习失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isStartingPractice = false);
      }
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool get _isSessionFromDifferentSources {
    final session = _aiSession;
    if (session == null || _sourceQuestions.isEmpty) return false;
    final sessionSet = session.sourceQuestionIds.toSet();
    final currentSet = _sourceQuestions.map((q) => q.id).toSet();
    if (sessionSet.length != currentSet.length) return true;
    return !sessionSet.containsAll(currentSet);
  }

  @override
  Widget build(BuildContext context) {
    final semantics = QuizSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final checkedAiCount = _checkedAiCandidates.length;
    final checkedLocalCount = _checkedLocalCandidates.length;
    final totalChecked = checkedAiCount + checkedLocalCount;

    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 同类题工作室'),
      ),
      body: _isInitializing
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                _buildSourcesSection(semantics, scheme),
                const SizedBox(height: 12),
                _buildRequirementForm(semantics, scheme),
                const SizedBox(height: 14),
                _buildCandidateTabs(semantics, scheme),
                const SizedBox(height: 10),
                if (_tabController.index == 0)
                  _buildAiCandidatesSection(semantics, scheme)
                else
                  _buildLocalCandidatesSection(semantics, scheme),
              ],
            ),
      bottomNavigationBar: _isInitializing
          ? null
          : SafeArea(
              child: Material(
                color: scheme.surfaceContainerLowest,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: semantics.cardBorder),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CheckboxListTile(
                          value: _saveAiToBank,
                          onChanged: (v) =>
                              setState(() => _saveAiToBank = v ?? false),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: const Text(
                            '同时将选中的 AI 题保存到正式题库',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            '默认不勾选：仅临时练习，错题仍会自动记入错题本',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (checkedAiCount > 0 && checkedLocalCount > 0) ...[
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              '已合并选择：AI 生成 $checkedAiCount 题 · 题库匹配 $checkedLocalCount 题',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed:
                                (totalChecked == 0 || _isStartingPractice)
                                    ? null
                                    : _startPractice,
                            icon: _isStartingPractice
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  )
                                : const Icon(Icons.play_arrow_rounded),
                            label: Text('开始做选中的题 ($totalChecked)'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildSourcesSection(
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.gps_fixed_outlined,
                  size: 18,
                  color: semantics.academicNavy,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '源错题与薄弱考点（${_sourceQuestions.length} 题）',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _openAddSourceMistakesSheet,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('选择错题', style: TextStyle(fontSize: 12.5)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_sourceQuestions.isEmpty)
              Text(
                '尚未选择源错题，点击右上角「选择错题」可锚定需要攻克的题目。',
                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final q in _sourceQuestions)
                    InputChip(
                      label: Text(
                        '${q.type == QuestionType.single ? '单选' : '多选'} · ${_truncate(q.stem, 14)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onDeleted: () => _removeSourceQuestion(q.id),
                    ),
                ],
              ),
            if (_availableKnowledgePoints.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '锚定知识点（仅源自本题库已有标签，可取消勾选）：',
                style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final kp in _availableKnowledgePoints)
                    FilterChip(
                      label: Text(kp, style: const TextStyle(fontSize: 12)),
                      selected: _selectedKnowledgePoints.contains(kp),
                      onSelected: (selected) =>
                          _toggleKnowledgePoint(kp, selected),
                      deleteIcon: const Icon(Icons.close, size: 14),
                      onDeleted: () => _removeKnowledgePoint(kp),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRequirementForm(
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    final hasAiCandidates = _aiCandidates.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _formExpanded = !_formExpanded),
              child: Row(
                children: [
                  Icon(Icons.tune_outlined, size: 18, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'AI 出题要求',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (!_formExpanded)
                    Text(
                      '$_requestedCount 题 · ${_typePreference.label} · ${_difficulty.label}',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  Icon(
                    _formExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
            if (_formExpanded) ...[
              const SizedBox(height: 12),
              Text(
                '题量',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final count in _countOptions)
                    ChoiceChip(
                      label: Text('$count 题'),
                      selected: _requestedCount == count,
                      onSelected: (_) =>
                          setState(() => _requestedCount = count),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '题型偏好',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final pref in SimilarTypePreference.values)
                    ChoiceChip(
                      label: Text(pref.label),
                      selected: _typePreference == pref,
                      onSelected: (_) =>
                          setState(() => _typePreference = pref),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '难度',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final diff in SimilarDifficulty.values)
                    ChoiceChip(
                      label: Text(diff.label),
                      selected: _difficulty == diff,
                      onSelected: (_) => setState(() => _difficulty = diff),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '强化方向（可多选）',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final tag in _quickTagOptions)
                    FilterChip(
                      label: Text(tag, style: const TextStyle(fontSize: 12.5)),
                      selected: _selectedQuickTags.contains(tag),
                      onSelected: (selected) {
                        setState(() {
                          if (selected) {
                            _selectedQuickTags.add(tag);
                          } else {
                            _selectedQuickTags.remove(tag);
                          }
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _promptController,
                maxLines: 2,
                minLines: 1,
                decoration: const InputDecoration(
                  hintText: '补充要求（可选），例如：重点辨析时间节点与“根本/核心”措辞',
                ),
              ),
              const SizedBox(height: 12),
              if (!widget.controller.settings.hasApiKey)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: semantics.warningContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 16,
                          color: semantics.warning,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '尚未配置 API Key，可先切换至「题库同考点未做题」离线练习。',
                            style: TextStyle(
                              fontSize: 12,
                              color: semantics.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed:
                      _isGenerating ? null : _generateSimilarQuestions,
                  icon: _isGenerating
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : const Icon(Icons.auto_awesome_outlined),
                  label: Text(
                    _isGenerating
                        ? '正在生成类似题…'
                        : hasAiCandidates
                            ? '再生成一批'
                            : '生成类似题',
                  ),
                ),
              ),
            ] else ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 40),
                      ),
                      onPressed: () => setState(() => _formExpanded = true),
                      icon: const Icon(Icons.tune_outlined, size: 17),
                      label: const Text('调整要求'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                      ),
                      onPressed:
                          _isGenerating ? null : _generateSimilarQuestions,
                      icon: _isGenerating
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          : const Icon(Icons.refresh, size: 17),
                      label: Text(_isGenerating ? '生成中…' : '再生成一批'),
                    ),
                  ),
                ],
              ),
            ],
            if (_aiError != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: semantics.wrongContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _aiError!,
                  style: TextStyle(fontSize: 12.5, color: semantics.wrong),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCandidateTabs(
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: semantics.cardBorder),
      ),
      child: TabBar(
        controller: _tabController,
        dividerColor: Colors.transparent,
        indicatorSize: TabBarIndicatorSize.tab,
        indicator: BoxDecoration(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(10),
        ),
        labelColor: scheme.onPrimaryContainer,
        unselectedLabelColor: scheme.onSurfaceVariant,
        labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        tabs: [
          Tab(text: 'AI 生成类似题 (${_aiCandidates.length})'),
          Tab(text: '题库同考点未做题 (${_localCandidates.length})'),
        ],
      ),
    );
  }

  Widget _buildAiCandidatesSection(
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    final session = _aiSession;
    final candidates = _aiCandidates;

    if (candidates.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 38,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              const Text(
                '暂无 AI 生成的类似题',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                '选定源错题与偏好后点击「生成类似题」，候选题目将默认隐藏答案以防剧透，且自动保存在本地避免切换页面丢失。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_isSessionFromDifferentSources)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: semantics.warningContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '当前展示上次生成的候选题；如需针对新选定的错题重新出题，请点击「再生成一批」。',
                style: TextStyle(fontSize: 12, color: semantics.warning),
              ),
            ),
          ),
        _SelectionToolbar(
          totalCount: candidates.length,
          selectedCount: _checkedAiCandidates.length,
          metaText: session != null && session.createdAt > 0
              ? '生成于 ${formatExamTimestamp(session.createdAt)}'
              : null,
          onSelectAll: () => _setAllSelectedInCurrentTab(true),
          onClearAll: () => _setAllSelectedInCurrentTab(false),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < candidates.length; i++) ...[
          _CandidateCard(
            index: i + 1,
            candidate: candidates[i],
            revealed: _revealedCandidateIds.contains(candidates[i].id),
            semantics: semantics,
            onToggleSelected: (v) =>
                _toggleCandidateSelected(candidates[i], v),
            onToggleReveal: () => _toggleRevealAnswer(candidates[i].id),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildLocalCandidatesSection(
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    if (_isLoadingLocal) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_localCandidates.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Icon(
                Icons.library_books_outlined,
                size: 38,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              const Text(
                '暂未匹配到同考点未做题',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                '这里会零 API 成本地从正式题库中筛选同考点、同模块且尚未做过的题目。你可以尝试补充更多源错题或前往题库导入新题。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SelectionToolbar(
          totalCount: _localCandidates.length,
          selectedCount: _checkedLocalCandidates.length,
          metaText: '零 API 成本 · 本地智能匹配',
          onSelectAll: () => _setAllSelectedInCurrentTab(true),
          onClearAll: () => _setAllSelectedInCurrentTab(false),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < _localCandidates.length; i++) ...[
          _CandidateCard(
            index: i + 1,
            candidate: _localCandidates[i],
            revealed: _revealedCandidateIds.contains(_localCandidates[i].id),
            semantics: semantics,
            onToggleSelected: (v) =>
                _toggleCandidateSelected(_localCandidates[i], v),
            onToggleReveal: () =>
                _toggleRevealAnswer(_localCandidates[i].id),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  String _truncate(String input, int maxChars) {
    final cleaned = input.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.length <= maxChars) return cleaned;
    return '${cleaned.substring(0, maxChars)}…';
  }
}

class _SelectionToolbar extends StatelessWidget {
  const _SelectionToolbar({
    required this.totalCount,
    required this.selectedCount,
    required this.onSelectAll,
    required this.onClearAll,
    this.metaText,
  });

  final int totalCount;
  final int selectedCount;
  final VoidCallback onSelectAll;
  final VoidCallback onClearAll;
  final String? metaText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Text(
            metaText == null
                ? '已选 $selectedCount / $totalCount 题'
                : '已选 $selectedCount / $totalCount · $metaText',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: onSelectAll,
          child: const Text('全选', style: TextStyle(fontSize: 12.5)),
        ),
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: onClearAll,
          child: const Text('全不选', style: TextStyle(fontSize: 12.5)),
        ),
      ],
    );
  }
}

class _CandidateCard extends StatelessWidget {
  const _CandidateCard({
    required this.index,
    required this.candidate,
    required this.revealed,
    required this.semantics,
    required this.onToggleSelected,
    required this.onToggleReveal,
  });

  final int index;
  final SimilarCandidate candidate;
  final bool revealed;
  final QuizSemanticColors semantics;
  final ValueChanged<bool> onToggleSelected;
  final VoidCallback onToggleReveal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final expected = normalizeAnswers(candidate.correctAnswers);
    final isSingle = candidate.type == QuestionType.single;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  value: candidate.selected,
                  onChanged: (v) => onToggleSelected(v ?? false),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '#$index',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                          _SmallBadge(
                            label: isSingle ? '单选' : '多选',
                            fg: isSingle
                                ? semantics.singleChoice
                                : semantics.multipleChoice,
                            bg: isSingle
                                ? semantics.singleChoiceContainer
                                : semantics.multipleChoiceContainer,
                          ),
                          _SmallBadge(
                            label: candidate.isAiGenerated ? 'AI生成' : '题库匹配',
                            fg: candidate.isAiGenerated
                                ? semantics.warning
                                : semantics.academicNavy,
                            bg: candidate.isAiGenerated
                                ? semantics.warningContainer
                                : scheme.secondaryContainer,
                          ),
                          if (candidate.moduleName.isNotEmpty)
                            _SmallBadge(
                              label: candidate.moduleName,
                              fg: scheme.onSurfaceVariant,
                              bg: scheme.surfaceContainer,
                            ),
                        ],
                      ),
                      if (candidate.targetKnowledgePoint.isNotEmpty ||
                          candidate.similarityReason.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (candidate.targetKnowledgePoint.isNotEmpty)
                                Text(
                                  '对应考点：${candidate.targetKnowledgePoint}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: semantics.academicNavy,
                                  ),
                                ),
                              if (candidate.similarityReason.isNotEmpty)
                                Text(
                                  '相似说明：${candidate.similarityReason}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                    height: 1.4,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Text(
                        candidate.stem,
                        style: const TextStyle(
                          fontSize: 14.5,
                          height: 1.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final option in candidate.options)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${option.key}.',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: revealed &&
                                          expected.contains(option.key)
                                      ? semantics.correct
                                      : scheme.onSurface,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  option.text,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    height: 1.4,
                                    color: revealed &&
                                            expected.contains(option.key)
                                        ? semantics.correct
                                        : scheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (revealed) ...[
                        const SizedBox(height: 6),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: semantics.correctContainer
                                .withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: semantics.correct.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '参考答案：${expected.isEmpty ? '暂缺' : expected.join('')}',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: semantics.correct,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                candidate.explanation.trim().isEmpty
                                    ? '解析：暂无解析'
                                    : '解析：${candidate.explanation.trim()}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.45,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          onPressed: onToggleReveal,
                          icon: Icon(
                            revealed
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 16,
                          ),
                          label: Text(
                            revealed ? '收起答案' : '预览答案',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ),
                    ],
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

class _SmallBadge extends StatelessWidget {
  const _SmallBadge({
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
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _PickSourceMistakesSheet extends StatefulWidget {
  const _PickSourceMistakesSheet({
    required this.questions,
    required this.mistakes,
    required this.initialSelectedIds,
  });

  final List<Question> questions;
  final Map<String, MistakeRecord> mistakes;
  final Set<String> initialSelectedIds;

  @override
  State<_PickSourceMistakesSheet> createState() =>
      _PickSourceMistakesSheetState();
}

class _PickSourceMistakesSheetState extends State<_PickSourceMistakesSheet> {
  late final Set<String> _selectedIds;

  @override
  void initState() {
    super.initState();
    _selectedIds = Set<String>.from(widget.initialSelectedIds);
  }

  @override
  Widget build(BuildContext context) {
    final semantics = QuizSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.of(context).size.height * 0.78;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择源错题（已选 ${_selectedIds.length}）',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 38),
                    ),
                    onPressed: () =>
                        Navigator.of(context).pop(_selectedIds.toList()),
                    child: const Text('确定'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.questions.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final q = widget.questions[index];
                  final m = widget.mistakes[q.id];
                  final checked = _selectedIds.contains(q.id);
                  return CheckboxListTile(
                    value: checked,
                    onChanged: (v) {
                      setState(() {
                        if (v == true) {
                          _selectedIds.add(q.id);
                        } else {
                          _selectedIds.remove(q.id);
                        }
                      });
                    },
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      q.stem,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5),
                    ),
                    subtitle: Wrap(
                      spacing: 8,
                      children: [
                        Text(
                          q.type == QuestionType.single ? '单选' : '多选',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: q.type == QuestionType.single
                                ? semantics.singleChoice
                                : semantics.multipleChoice,
                          ),
                        ),
                        if (m != null)
                          Text(
                            '错 ${m.wrongCount} 次 · ${m.status.label}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
