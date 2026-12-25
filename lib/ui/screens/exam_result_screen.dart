import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/exam.dart';
import '../../models/mistake.dart';
import '../../models/question.dart';
import '../../services/openai_compat_client.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'similar_studio_screen.dart';

/// Callback invoked when the user asks to open AI Similar Question Studio for
/// a set of wrong question IDs.
typedef SimilarStudioCallback = void Function(
  BuildContext context,
  List<String> wrongQuestionIds,
);

enum _ReviewFilter { all, wrongOnly, flaggedOnly }

/// Exam score report, topic accuracy breakdown, and question-by-question review
/// screen backed by immutable [ExamItemSnapshot] records.
class ExamResultScreen extends StatefulWidget {
  const ExamResultScreen({
    super.key,
    required this.controller,
    required this.paperId,
    this.newlyMasteredIds = const [],
    this.onOpenSimilarStudio,
  });

  final AppController controller;
  final String paperId;
  final List<String> newlyMasteredIds;
  final SimilarStudioCallback? onOpenSimilarStudio;

  @override
  State<ExamResultScreen> createState() => _ExamResultScreenState();
}

class _ExamResultScreenState extends State<ExamResultScreen> {
  ExamPaper? _paper;
  ExamScoreBreakdown? _breakdown;
  Map<String, Question> _liveQuestions = {};
  Map<String, MistakeRecord> _mistakes = {};
  final Map<String, String> _analysisOverrides = {};
  final Set<String> _analyzingIds = {};
  final Set<String> _busyQuestionIds = {};
  List<String> _wrongQuestionIds = const [];
  _ReviewFilter _filter = _ReviewFilter.all;
  bool _isLoading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadResult();
  }

  Future<void> _loadResult() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final paper = await widget.controller.examRepo.getPaperById(widget.paperId);
      if (paper == null) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _loadError = '未找到该份考试记录，可能已被删除。';
        });
        return;
      }

      final breakdown = widget.controller.examEngine.gradeSnapshots(paper);
      final ids = paper.items.map((i) => i.questionId).toSet().toList();
      final liveList = await widget.controller.questionRepo.getQuestionsByIds(ids);
      final liveMap = {for (final q in liveList) q.id: q};

      final mistakeEntries = await Future.wait(
        ids.map((id) async {
          final record = await widget.controller.mistakeRepo.getByQuestionId(id);
          return MapEntry(id, record);
        }),
      );
      final mistakeMap = <String, MistakeRecord>{
        for (final entry in mistakeEntries)
          if (entry.value != null) entry.key: entry.value!,
      };

      final wrongIds = <String>[];
      final seenWrong = <String>{};
      for (final item in paper.items) {
        final isCorrect = breakdown.itemResults[item.questionId] ?? false;
        if (!isCorrect && seenWrong.add(item.questionId)) {
          wrongIds.add(item.questionId);
        }
      }

      if (!mounted) return;
      setState(() {
        _paper = paper;
        _breakdown = breakdown;
        _liveQuestions = liveMap;
        _mistakes = mistakeMap;
        _wrongQuestionIds = wrongIds;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = '加载考试结果失败：$e';
      });
    }
  }

  Future<void> _verifyInferredAnswer(ExamItemSnapshot snapshot) async {
    final qId = snapshot.questionId;
    if (_busyQuestionIds.contains(qId)) return;
    setState(() => _busyQuestionIds.add(qId));
    try {
      await widget.controller.questionRepo.verifyInferredAnswer(qId);
      final refreshed = await widget.controller.questionRepo.getQuestionById(qId);
      if (!mounted) return;
      setState(() {
        if (refreshed != null) {
          _liveQuestions[qId] = refreshed;
        }
      });
      _showSnack('已确认并标记为已复核');
    } catch (e) {
      if (!mounted) return;
      _showSnack('复核失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busyQuestionIds.remove(qId));
      }
    }
  }

  Future<void> _promoteToBank(ExamItemSnapshot snapshot) async {
    final qId = snapshot.questionId;
    if (_busyQuestionIds.contains(qId)) return;
    setState(() => _busyQuestionIds.add(qId));
    try {
      await widget.controller.questionRepo.promoteToBank(qId);
      final refreshed = await widget.controller.questionRepo.getQuestionById(qId);
      if (!mounted) return;
      setState(() {
        if (refreshed != null) {
          _liveQuestions[qId] = refreshed;
        }
      });
      unawaited(widget.controller.refreshDashboard());
      _showSnack('已保存到正式题库，原有作答与错题记录已保留');
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busyQuestionIds.remove(qId));
      }
    }
  }

  Future<void> _editMistakeNote(String questionId, MistakeRecord mistake) async {
    final savedNote = await showDialog<String>(
      context: context,
      builder: (_) => _MistakeNoteDialog(
        initialNote: (_mistakes[questionId] ?? mistake).note,
      ),
    );

    if (savedNote == null || !mounted) return;
    try {
      await widget.controller.mistakeRepo.updateNote(questionId, savedNote);
      final fallback = _mistakes[questionId] == null
          ? await widget.controller.mistakeRepo.getByQuestionId(questionId)
          : null;
      if (!mounted) return;
      setState(() {
        final latest = _mistakes[questionId] ?? fallback;
        if (latest != null) {
          _mistakes[questionId] = latest.copyWith(note: savedNote);
        }
      });
      _showSnack('笔记已保存');
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存笔记失败：$e');
    }
  }

  Future<void> _generateDeepAnalysis(ExamItemSnapshot snapshot) async {
    final qId = snapshot.questionId;
    if (_analyzingIds.contains(qId)) return;

    if (!widget.controller.settings.hasApiKey) {
      _showSnack('请先在「设置」页配置 API Key 后再使用 AI 深度拆解');
      return;
    }

    setState(() => _analyzingIds.add(qId));
    try {
      final liveQuestion = _liveQuestions[qId];
      final initialMistake = _mistakes[qId];
      final questionForAi = liveQuestion ?? _questionFromSnapshot(snapshot);
      final analysis =
          await widget.controller.aiSimilarService.generateAndCacheDeepAnalysis(
        question: questionForAi,
        mistake: initialMistake,
        settings: widget.controller.settings,
      );
      final fallback = _mistakes[qId] == null
          ? await widget.controller.mistakeRepo.getByQuestionId(qId)
          : null;
      if (!mounted) return;
      setState(() {
        _analysisOverrides[qId] = analysis;
        final latest = _mistakes[qId] ?? fallback;
        if (latest != null) {
          _mistakes[qId] = latest.copyWith(aiDeepAnalysis: analysis);
        }
      });
    } on AiClientException catch (e) {
      if (!mounted) return;
      _showSnack('AI 拆解失败：${e.message}');
    } catch (e) {
      if (!mounted) return;
      _showSnack('AI 拆解失败：$e');
    } finally {
      if (mounted) {
        setState(() => _analyzingIds.remove(qId));
      }
    }
  }

  Question _questionFromSnapshot(ExamItemSnapshot s) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return Question(
      id: s.questionId,
      packId: '',
      type: s.type,
      stem: s.stem,
      options: s.options,
      correctAnswers: s.correctAnswers,
      explanation: s.explanation,
      moduleId: s.moduleId,
      knowledgePoints: s.knowledgePoints,
      source: s.source,
      answerSource: s.answerSource,
      aiEnriched: false,
      inBank: s.inBankAtCreation,
      contentHash: '',
      createdAt: now,
      updatedAt: now,
    );
  }

  void _openSimilarStudio() {
    if (_wrongQuestionIds.isEmpty) return;
    final callback = widget.onOpenSimilarStudio;
    if (callback != null) {
      callback(context, List<String>.unmodifiable(_wrongQuestionIds));
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SimilarStudioScreen(
          controller: widget.controller,
          initialMistakeQuestionIds:
              List<String>.unmodifiable(_wrongQuestionIds),
        ),
      ),
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final paper = _paper;
    final breakdown = _breakdown;

    return Scaffold(
      appBar: AppBar(
        title: const Text('考试报告与解析'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null || paper == null || breakdown == null
              ? _ErrorState(
                  message: _loadError ?? '暂无考试数据',
                  onBack: () => Navigator.of(context).pop(),
                )
              : _buildContent(context, paper, breakdown),
      bottomNavigationBar: (!_isLoading &&
              paper != null &&
              _wrongQuestionIds.isNotEmpty)
          ? SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLowest,
                  border: Border(
                    top: BorderSide(color: QuizSemanticColors.of(context).cardBorder),
                  ),
                ),
                child: FilledButton.icon(
                  onPressed: _openSimilarStudio,
                  icon: const Icon(Icons.auto_awesome_outlined),
                  label: const Text('针对本次错题，AI 整理类似题'),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildContent(
    BuildContext context,
    ExamPaper paper,
    ExamScoreBreakdown breakdown,
  ) {
    final semantics = QuizSemanticColors.of(context);
    final flaggedSet = paper.flaggedIds.toSet();
    final indexedItems = [
      for (var i = 0; i < paper.items.length; i++)
        (index: i, snapshot: paper.items[i]),
    ];

    final filteredItems = indexedItems.where((entry) {
      final qId = entry.snapshot.questionId;
      final isCorrect = breakdown.itemResults[qId] ?? false;
      return switch (_filter) {
        _ReviewFilter.all => true,
        _ReviewFilter.wrongOnly => !isCorrect,
        _ReviewFilter.flaggedOnly => flaggedSet.contains(qId),
      };
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        _ScoreHeroCard(
          paper: paper,
          breakdown: breakdown,
          semantics: semantics,
        ),
        if (widget.newlyMasteredIds.isNotEmpty) ...[
          const SizedBox(height: 12),
          _NewlyMasteredBanner(
            count: widget.newlyMasteredIds.length,
            semantics: semantics,
          ),
        ],
        if (breakdown.moduleAccuracies.isNotEmpty ||
            breakdown.knowledgePointAccuracies.isNotEmpty) ...[
          const SizedBox(height: 16),
          _AccuracyBreakdownCard(
            moduleAccuracies: breakdown.moduleAccuracies,
            knowledgePointAccuracies: breakdown.knowledgePointAccuracies,
            semantics: semantics,
          ),
        ],
        const SizedBox(height: 16),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _FilterTabChip(
                label: '全部题目 (${paper.items.length})',
                selected: _filter == _ReviewFilter.all,
                onTap: () => setState(() => _filter = _ReviewFilter.all),
              ),
              const SizedBox(width: 8),
              _FilterTabChip(
                label: '仅看错题 (${_wrongQuestionIds.length})',
                selected: _filter == _ReviewFilter.wrongOnly,
                onTap: () => setState(() => _filter = _ReviewFilter.wrongOnly),
              ),
              const SizedBox(width: 8),
              _FilterTabChip(
                label: '存疑题 (${flaggedSet.length})',
                selected: _filter == _ReviewFilter.flaggedOnly,
                onTap: () => setState(() => _filter = _ReviewFilter.flaggedOnly),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (filteredItems.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    _filter == _ReviewFilter.wrongOnly
                        ? Icons.emoji_events_outlined
                        : Icons.inbox_outlined,
                    size: 36,
                    color: _filter == _ReviewFilter.wrongOnly
                        ? semantics.correct
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _filter == _ReviewFilter.wrongOnly
                        ? '本次没有错题，全部答对！'
                        : '该筛选条件下暂无题目',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          )
        else
          for (final entry in filteredItems) ...[
            _ReviewQuestionCard(
              displayNumber: entry.index + 1,
              snapshot: entry.snapshot,
              userAnswers: normalizeAnswers(
                paper.answers[entry.snapshot.questionId] ?? const [],
              ),
              isCorrect:
                  breakdown.itemResults[entry.snapshot.questionId] ?? false,
              isFlagged: flaggedSet.contains(entry.snapshot.questionId),
              liveQuestion: _liveQuestions[entry.snapshot.questionId],
              mistake: _mistakes[entry.snapshot.questionId],
              deepAnalysisOverride:
                  _analysisOverrides[entry.snapshot.questionId],
              isAnalyzing: _analyzingIds.contains(entry.snapshot.questionId),
              isBusy: _busyQuestionIds.contains(entry.snapshot.questionId),
              semantics: semantics,
              onVerify: () => _verifyInferredAnswer(entry.snapshot),
              onPromote: () => _promoteToBank(entry.snapshot),
              onEditNote: () {
                final mistake = _mistakes[entry.snapshot.questionId];
                if (mistake != null) {
                  _editMistakeNote(entry.snapshot.questionId, mistake);
                }
              },
              onAnalyze: () => _generateDeepAnalysis(entry.snapshot),
            ),
            const SizedBox(height: 12),
          ],
      ],
    );
  }
}

class _ScoreHeroCard extends StatelessWidget {
  const _ScoreHeroCard({
    required this.paper,
    required this.breakdown,
    required this.semantics,
  });

  final ExamPaper paper;
  final ExamScoreBreakdown breakdown;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accuracyPct = (breakdown.accuracy * 100).round();
    final gradientColors = isDark
        ? AppTheme.scoreHeroDarkGradient
        : AppTheme.scoreHeroLightGradient;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: gradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  paper.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '用时 ${formatElapsedDuration(paper.elapsedSeconds)}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatScoreValue(breakdown.totalScore),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 44,
                  fontWeight: FontWeight.w800,
                  height: 1.0,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6, left: 6),
                child: Text(
                  '/ ${formatScoreValue(breakdown.maxScore)} 分',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$accuracyPct%',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                      height: 1.0,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '正确率',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _HeroMiniStat(label: '答对', value: '${breakdown.correctCount}'),
                    _HeroMiniStat(label: '答错', value: '${breakdown.wrongCount}'),
                    _HeroMiniStat(
                      label: '未答',
                      value: '${breakdown.unansweredCount}',
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Divider(
                  color: Colors.white.withValues(alpha: 0.2),
                  height: 1,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '单选 ${breakdown.singleCorrect}/${breakdown.singleTotal} 题'
                        '（${formatScoreValue(breakdown.singleScore)}/${formatScoreValue(breakdown.singleMaxScore)}分）',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '多选 ${breakdown.multipleCorrect}/${breakdown.multipleTotal} 题'
                        '（${formatScoreValue(breakdown.multipleScore)}/${formatScoreValue(breakdown.multipleMaxScore)}分）',
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroMiniStat extends StatelessWidget {
  const _HeroMiniStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.85),
            fontSize: 12,
          ),
        ),
      ],
    );
  }
}

class _NewlyMasteredBanner extends StatelessWidget {
  const _NewlyMasteredBanner({
    required this.count,
    required this.semantics,
  });

  final int count;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: semantics.correctContainer,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: semantics.correct.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.celebration_outlined, color: semantics.correct),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '太棒了！本次共有 $count 道错题连续答对，已自动标记为「已掌握」',
              style: TextStyle(
                color: semantics.correct,
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccuracyBreakdownCard extends StatelessWidget {
  const _AccuracyBreakdownCard({
    required this.moduleAccuracies,
    required this.knowledgePointAccuracies,
    required this.semantics,
  });

  final List<TopicAccuracy> moduleAccuracies;
  final List<TopicAccuracy> knowledgePointAccuracies;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '薄弱点分析',
              style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '按正确率从低到高排序，优先攻克红黄项',
              style: textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (moduleAccuracies.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                '按模块',
                style: textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              for (final item in moduleAccuracies) ...[
                _AccuracyBarRow(item: item, semantics: semantics),
                const SizedBox(height: 8),
              ],
            ],
            if (knowledgePointAccuracies.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '按知识点',
                style: textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              for (final item in knowledgePointAccuracies.take(10)) ...[
                _AccuracyBarRow(item: item, semantics: semantics),
                const SizedBox(height: 8),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _AccuracyBarRow extends StatelessWidget {
  const _AccuracyBarRow({
    required this.item,
    required this.semantics,
  });

  final TopicAccuracy item;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    final ratio = item.accuracy.clamp(0.0, 1.0);
    final color = ratio < 0.6
        ? semantics.wrong
        : ratio < 0.8
            ? semantics.warning
            : semantics.correct;
    final pct = (ratio * 100).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                item.name,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${item.correctCount}/${item.totalCount}（$pct%）',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: 7,
            backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }
}

class _FilterTabChip extends StatelessWidget {
  const _FilterTabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
    );
  }
}

class _ReviewQuestionCard extends StatelessWidget {
  const _ReviewQuestionCard({
    required this.displayNumber,
    required this.snapshot,
    required this.userAnswers,
    required this.isCorrect,
    required this.isFlagged,
    required this.liveQuestion,
    required this.mistake,
    required this.deepAnalysisOverride,
    required this.isAnalyzing,
    required this.isBusy,
    required this.semantics,
    required this.onVerify,
    required this.onPromote,
    required this.onEditNote,
    required this.onAnalyze,
  });

  final int displayNumber;
  final ExamItemSnapshot snapshot;
  final List<String> userAnswers;
  final bool isCorrect;
  final bool isFlagged;
  final Question? liveQuestion;
  final MistakeRecord? mistake;
  final String? deepAnalysisOverride;
  final bool isAnalyzing;
  final bool isBusy;
  final QuizSemanticColors semantics;
  final VoidCallback onVerify;
  final VoidCallback onPromote;
  final VoidCallback onEditNote;
  final VoidCallback onAnalyze;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final expected = normalizeAnswers(snapshot.correctAnswers);
    final isUnanswered = userAnswers.isEmpty;
    final ordered = snapshot.orderedOptions;
    final canonicalKeys = ordered.map((o) => o.key).toList();
    final sortedKeys = List<String>.from(canonicalKeys)..sort();
    final wasShuffled = !listEquals(canonicalKeys, sortedKeys);

    final effectiveAnswerSource =
        liveQuestion?.answerSource ?? snapshot.answerSource;
    final showAiInferredBadge =
        effectiveAnswerSource == AnswerSource.aiInferred;
    final canVerify = liveQuestion != null && showAiInferredBadge;
    final canPromote = liveQuestion != null && !liveQuestion!.inBank;
    final isEphemeral = liveQuestion != null
        ? !liveQuestion!.inBank
        : !snapshot.inBankAtCreation;

    final typeColor = snapshot.type == QuestionType.single
        ? semantics.singleChoice
        : semantics.multipleChoice;
    final typeBg = snapshot.type == QuestionType.single
        ? semantics.singleChoiceContainer
        : semantics.multipleChoiceContainer;
    final statusColor = isCorrect ? semantics.correct : semantics.wrong;
    final statusBg =
        isCorrect ? semantics.correctContainer : semantics.wrongContainer;
    final statusLabel = isCorrect
        ? '正确'
        : isUnanswered
            ? '未作答'
            : '答错';

    final cachedAnalysis =
        (deepAnalysisOverride ?? mistake?.aiDeepAnalysis ?? '').trim();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '第 $displayNumber 题',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                _InlineBadge(
                  label: snapshot.type == QuestionType.single ? '单选' : '多选',
                  fg: typeColor,
                  bg: typeBg,
                ),
                _InlineBadge(
                  label: statusLabel,
                  fg: statusColor,
                  bg: statusBg,
                ),
                _InlineBadge(
                  label: isCorrect
                      ? '+${formatScoreValue(snapshot.score)}分'
                      : '0/${formatScoreValue(snapshot.score)}分',
                  fg: scheme.onSurfaceVariant,
                  bg: scheme.surfaceContainer,
                ),
                if (isFlagged)
                  _InlineBadge(
                    label: '存疑',
                    fg: semantics.warning,
                    bg: semantics.warningContainer,
                  ),
                if (isEphemeral)
                  _InlineBadge(
                    label: (liveQuestion != null &&
                            !liveQuestion!.inBank &&
                            liveQuestion!.source != QuestionSource.aiGenerated)
                        ? '仅错题本'
                        : '未入正式题库',
                    fg: semantics.academicNavy,
                    bg: scheme.secondaryContainer,
                  ),
                if (wasShuffled)
                  Text(
                    '（选项曾乱序，下按原字母标注）',
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              snapshot.stem,
              style: const TextStyle(
                fontSize: 15,
                height: 1.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            for (final option in ordered) ...[
              _ReviewOptionRow(
                option: option,
                isExpected: expected.contains(option.key),
                isSelected: userAnswers.contains(option.key),
                semantics: semantics,
              ),
              const SizedBox(height: 6),
            ],
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 16,
                    runSpacing: 4,
                    children: [
                      Text(
                        '你的答案：${isUnanswered ? '未作答' : userAnswers.join('')}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: isCorrect ? semantics.correct : semantics.wrong,
                        ),
                      ),
                      Text(
                        '正确答案：${expected.isEmpty ? '无' : expected.join('')}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: semantics.correct,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    snapshot.explanation.trim().isEmpty
                        ? '解析：暂无解析'
                        : '解析：${snapshot.explanation.trim()}',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
            if (snapshot.moduleName.isNotEmpty ||
                snapshot.knowledgePoints.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (snapshot.moduleName.isNotEmpty)
                    _InlineBadge(
                      label: snapshot.moduleName,
                      fg: semantics.academicNavy,
                      bg: scheme.secondaryContainer,
                    ),
                  for (final kp in snapshot.knowledgePoints)
                    _InlineBadge(
                      label: '# $kp',
                      fg: scheme.onSurfaceVariant,
                      bg: scheme.surfaceContainer,
                    ),
                ],
              ),
            ],
            if (showAiInferredBadge) ...[
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: semantics.warningContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: semantics.warning,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'AI推断答案，建议复核',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: semantics.warning,
                        ),
                      ),
                    ),
                    if (canVerify)
                      TextButton(
                        onPressed: isBusy ? null : onVerify,
                        child: const Text('确认无误'),
                      ),
                  ],
                ),
              ),
            ],
            if (mistake != null && mistake!.note.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: semantics.cardBorder),
                ),
                child: Text(
                  '我的笔记：${mistake!.note.trim()}',
                  style: const TextStyle(fontSize: 13, height: 1.45),
                ),
              ),
            ],
            if (cachedAnalysis.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: semantics.multipleChoiceContainer.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: semantics.multipleChoice.withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.psychology_outlined,
                          size: 16,
                          color: semantics.multipleChoice,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'AI 深度拆解',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: semantics.multipleChoice,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      cachedAnalysis,
                      style: const TextStyle(fontSize: 13, height: 1.55),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                  ),
                  onPressed: isAnalyzing ? null : onAnalyze,
                  icon: isAnalyzing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.psychology_outlined, size: 18),
                  label: Text(
                    isAnalyzing
                        ? '正在拆解…'
                        : cachedAnalysis.isNotEmpty
                            ? '重新生成深度拆解'
                            : 'AI 深度拆解易错点',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (mistake != null)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    onPressed: onEditNote,
                    icon: const Icon(Icons.edit_note_outlined, size: 18),
                    label: Text(
                      mistake!.note.trim().isEmpty ? '添加笔记' : '编辑笔记',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                if (canPromote)
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    onPressed: isBusy ? null : onPromote,
                    icon: const Icon(Icons.library_add_outlined, size: 18),
                    label: const Text(
                      '保存到正式题库',
                      style: TextStyle(fontSize: 13),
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

class _ReviewOptionRow extends StatelessWidget {
  const _ReviewOptionRow({
    required this.option,
    required this.isExpected,
    required this.isSelected,
    required this.semantics,
  });

  final QuestionOption option;
  final bool isExpected;
  final bool isSelected;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Color bg = Colors.transparent;
    Color borderColor = semantics.cardBorder;
    Color labelColor = scheme.onSurface;
    IconData? trailingIcon;
    Color? iconColor;

    if (isExpected) {
      bg = semantics.correctContainer.withValues(alpha: 0.55);
      borderColor = semantics.correct;
      labelColor = semantics.correct;
      trailingIcon = Icons.check_circle_outline;
      iconColor = semantics.correct;
    } else if (isSelected) {
      bg = semantics.wrongContainer.withValues(alpha: 0.6);
      borderColor = semantics.wrong;
      labelColor = semantics.wrong;
      trailingIcon = Icons.cancel_outlined;
      iconColor = semantics.wrong;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${option.key}.',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: labelColor,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              option.text,
              style: TextStyle(
                color: isExpected || isSelected ? labelColor : scheme.onSurface,
                fontSize: 13.5,
                height: 1.4,
              ),
            ),
          ),
          if (trailingIcon != null) ...[
            const SizedBox(width: 6),
            Icon(trailingIcon, size: 18, color: iconColor),
          ],
        ],
      ),
    );
  }
}

class _InlineBadge extends StatelessWidget {
  const _InlineBadge({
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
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

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onBack});

  final String message;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 42),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onBack,
              child: const Text('返回'),
            ),
          ],
        ),
      ),
    );
  }
}

class _MistakeNoteDialog extends StatefulWidget {
  const _MistakeNoteDialog({required this.initialNote});

  final String initialNote;

  @override
  State<_MistakeNoteDialog> createState() => _MistakeNoteDialogState();
}

class _MistakeNoteDialogState extends State<_MistakeNoteDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialNote);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('错题笔记'),
      content: TextField(
        controller: _controller,
        maxLines: 5,
        minLines: 3,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: '记录易混概念、错因或记忆口诀…',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('保存笔记'),
        ),
      ],
    );
  }
}
