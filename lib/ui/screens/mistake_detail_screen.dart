import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/mistake.dart';
import '../../models/question.dart';
import '../../services/openai_compat_client.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'exam_result_screen.dart';
import 'question_edit_screen.dart';
import 'similar_studio_screen.dart';

/// Detail view for a single mistake record supporting wrong-vs-correct option
/// highlighting, persistent personal notes, cached AI deep analysis, mastery
/// toggling, question editing, and in-place promotion of non-bank questions
/// (`in_bank = 0`).
class MistakeDetailScreen extends StatefulWidget {
  const MistakeDetailScreen({
    super.key,
    required this.controller,
    required this.questionId,
    this.onOpenSimilarStudio,
  });

  final AppController controller;
  final String questionId;
  final SimilarStudioCallback? onOpenSimilarStudio;

  @override
  State<MistakeDetailScreen> createState() => _MistakeDetailScreenState();
}

class _MistakeDetailScreenState extends State<MistakeDetailScreen> {
  final TextEditingController _noteController = TextEditingController();

  Question? _question;
  MistakeRecord? _mistake;
  String? _analysisOverride;
  bool _isLoading = true;
  bool _isSavingNote = false;
  bool _isAnalyzing = false;
  bool _isTogglingStatus = false;
  bool _isPromoting = false;
  bool _isVerifying = false;
  bool _isEditingQuestion = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final question =
          await widget.controller.questionRepo.getQuestionById(widget.questionId);
      final mistake =
          await widget.controller.mistakeRepo.getByQuestionId(widget.questionId);
      if (!mounted) return;
      if (question == null || mistake == null) {
        setState(() {
          _isLoading = false;
          _loadError = '未找到该条错题记录，可能已被删除。';
        });
        return;
      }
      _noteController.text = mistake.note;
      setState(() {
        _question = question;
        _mistake = mistake;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = '加载错题详情失败：$e';
      });
    }
  }

  Future<void> _saveNote() async {
    if (_isSavingNote || _mistake == null) return;
    final note = _noteController.text.trim();
    setState(() => _isSavingNote = true);
    try {
      await widget.controller.mistakeRepo.updateNote(widget.questionId, note);
      final refreshed =
          await widget.controller.mistakeRepo.getByQuestionId(widget.questionId);
      if (!mounted) return;
      setState(() {
        final latest = _mistake ?? refreshed;
        if (latest != null) {
          _mistake = latest.copyWith(note: note);
        }
      });
      _showSnack('笔记已保存');
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存笔记失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isSavingNote = false);
      }
    }
  }

  Future<void> _generateDeepAnalysis() async {
    final question = _question;
    if (_isAnalyzing || question == null) return;

    if (!widget.controller.settings.hasApiKey) {
      _showSnack('请先在「设置」页配置 API Key 后再使用 AI 深度拆解');
      return;
    }

    setState(() => _isAnalyzing = true);
    try {
      final analysis =
          await widget.controller.aiSimilarService.generateAndCacheDeepAnalysis(
        question: question,
        mistake: _mistake,
        settings: widget.controller.settings,
      );
      final refreshed =
          await widget.controller.mistakeRepo.getByQuestionId(widget.questionId);
      if (!mounted) return;
      setState(() {
        _analysisOverride = analysis;
        // Re-read latest in-memory record before copyWith so concurrent note
        // or status edits are never overwritten by a stale snapshot.
        final latest = _mistake ?? refreshed;
        if (latest != null) {
          _mistake = latest.copyWith(aiDeepAnalysis: analysis);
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
        setState(() => _isAnalyzing = false);
      }
    }
  }

  Future<void> _toggleStatus() async {
    final mistake = _mistake;
    if (_isTogglingStatus || mistake == null) return;
    final nextStatus = mistake.status == MistakeStatus.mastered
        ? MistakeStatus.active
        : MistakeStatus.mastered;

    setState(() => _isTogglingStatus = true);
    try {
      await widget.controller.mistakeRepo
          .setStatus(widget.questionId, nextStatus);
      final refreshed =
          await widget.controller.mistakeRepo.getByQuestionId(widget.questionId);
      if (!mounted) return;
      setState(() {
        final latest = _mistake ?? refreshed;
        if (latest != null) {
          _mistake = latest.copyWith(status: nextStatus);
        }
      });
      unawaited(widget.controller.refreshDashboard());
      _showSnack(
        nextStatus == MistakeStatus.mastered ? '已标记为「已掌握」' : '已重新激活至「待攻克」',
      );
    } catch (e) {
      if (!mounted) return;
      _showSnack('更新状态失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isTogglingStatus = false);
      }
    }
  }

  Future<void> _promoteToBank() async {
    final question = _question;
    if (_isPromoting || question == null || question.inBank) return;

    setState(() => _isPromoting = true);
    try {
      await widget.controller.questionRepo.promoteToBank(widget.questionId);
      final refreshed =
          await widget.controller.questionRepo.getQuestionById(widget.questionId);
      if (!mounted) return;
      setState(() {
        if (refreshed != null) {
          _question = refreshed;
        }
      });
      unawaited(widget.controller.refreshDashboard());
      _showSnack('已保存到正式题库，原有作答与错题记录已保留');
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存至正式题库失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isPromoting = false);
      }
    }
  }

  Future<void> _verifyInferredAnswer() async {
    final question = _question;
    if (_isVerifying || question == null) return;

    setState(() => _isVerifying = true);
    try {
      await widget.controller.questionRepo
          .verifyInferredAnswer(widget.questionId);
      final refreshed =
          await widget.controller.questionRepo.getQuestionById(widget.questionId);
      if (!mounted) return;
      setState(() {
        if (refreshed != null) {
          _question = refreshed;
        }
      });
      _showSnack('已确认并标记为已复核');
    } catch (e) {
      if (!mounted) return;
      _showSnack('复核失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isVerifying = false);
      }
    }
  }

  void _openSimilarStudio() {
    final callback = widget.onOpenSimilarStudio;
    if (callback != null) {
      callback(context, [widget.questionId]);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SimilarStudioScreen(
          controller: widget.controller,
          initialMistakeQuestionIds: [widget.questionId],
        ),
      ),
    );
  }

  Future<void> _editQuestion() async {
    final question = _question;
    if (_isLoading ||
        _isPromoting ||
        _isVerifying ||
        _isTogglingStatus ||
        _isEditingQuestion ||
        question == null) {
      return;
    }
    setState(() => _isEditingQuestion = true);
    try {
      final edited = await Navigator.of(context).push<Question>(
        MaterialPageRoute<Question>(
          builder: (_) => QuestionEditScreen(
            controller: widget.controller,
            question: question,
          ),
        ),
      );
      if (!mounted) return;
      if (edited != null) {
        setState(() {
          _question = edited;
        });
        unawaited(widget.controller.refreshDashboard());
        return;
      }
      final latest = await widget.controller.questionRepo
          .getQuestionById(widget.questionId);
      if (!mounted) return;
      if (latest == null) {
        Navigator.of(context).pop();
      } else if (latest != _question) {
        setState(() {
          _question = latest;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isEditingQuestion = false);
      }
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final question = _question;
    final mistake = _mistake;
    final semantics = QuizSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('错题详情'),
        actions: [
          if (!_isLoading && question != null && mistake != null)
            IconButton(
              tooltip: '编辑题目',
              icon: const Icon(Icons.edit_outlined),
              onPressed: (_isPromoting ||
                      _isVerifying ||
                      _isTogglingStatus ||
                      _isEditingQuestion)
                  ? null
                  : _editQuestion,
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null || question == null || mistake == null
              ? _ErrorView(
                  message: _loadError ?? '暂无错题数据',
                  onBack: () => Navigator.of(context).pop(),
                )
              : _buildBody(context, question, mistake, semantics, scheme),
      bottomNavigationBar:
          (!_isLoading && question != null && mistake != null)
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
                            onPressed: _isTogglingStatus ? null : _toggleStatus,
                            icon: _isTogglingStatus
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  )
                                : Icon(
                                    mistake.status == MistakeStatus.mastered
                                        ? Icons.replay_outlined
                                        : Icons.check_circle_outline,
                                    size: 18,
                                  ),
                            label: Text(
                              mistake.status == MistakeStatus.mastered
                                  ? '重新激活'
                                  : '标记已掌握',
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _openSimilarStudio,
                            icon: const Icon(
                              Icons.auto_awesome_outlined,
                              size: 18,
                            ),
                            label: const Text('AI 练类似题'),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : null,
    );
  }

  Widget _buildBody(
    BuildContext context,
    Question question,
    MistakeRecord mistake,
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    final expected = normalizeAnswers(question.correctAnswers);
    final wrongChoices = normalizeAnswers(mistake.lastWrongChoices);
    final isMastered = mistake.status == MistakeStatus.mastered;
    final moduleName = widget.controller.moduleNameFor(question.moduleId);
    final cachedAnalysis =
        (_analysisOverride ?? mistake.aiDeepAnalysis).trim();

    final typeFg = question.type == QuestionType.single
        ? semantics.singleChoice
        : semantics.multipleChoice;
    final typeBg = question.type == QuestionType.single
        ? semantics.singleChoiceContainer
        : semantics.multipleChoiceContainer;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        // Stats & status banner
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: isMastered
                ? semantics.correctContainer.withValues(alpha: 0.55)
                : semantics.wrongContainer.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: (isMastered ? semantics.correct : semantics.wrong)
                  .withValues(alpha: 0.3),
            ),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Badge(
                label: isMastered ? '已掌握' : '待攻克',
                fg: isMastered ? semantics.correct : semantics.wrong,
                bg: isMastered
                    ? semantics.correctContainer
                    : semantics.wrongContainer,
              ),
              Text(
                '累计出错 ${mistake.wrongCount} 次',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: semantics.wrong,
                ),
              ),
              Text(
                '连对 ${mistake.correctStreak} 次',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              if (mistake.lastWrongAt > 0)
                Text(
                  '最近出错：${formatExamTimestamp(mistake.lastWrongAt)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        if (!question.inBank) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: semantics.academicNavy.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  question.source == QuestionSource.aiGenerated
                      ? Icons.auto_awesome_outlined
                      : Icons.bookmark_border_outlined,
                  size: 18,
                  color: semantics.academicNavy,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    question.source == QuestionSource.aiGenerated
                        ? '这是一道 AI 临时题，暂未纳入正式题库统计与常规组卷。'
                        : '这是一道仅保存在错题本的导入错题，暂未纳入正式题库统计与常规组卷。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: _isPromoting ? null : _promoteToBank,
                  child: _isPromoting
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : const Text(
                          '保存到正式题库',
                          style: TextStyle(fontSize: 12.5),
                        ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        // Question & highlighted options card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _Badge(
                      label: question.type == QuestionType.single ? '单选' : '多选',
                      fg: typeFg,
                      bg: typeBg,
                    ),
                    if (!question.inBank)
                      _Badge(
                        label: question.source == QuestionSource.aiGenerated
                            ? 'AI临时题'
                            : '仅错题本',
                        fg: semantics.academicNavy,
                        bg: scheme.secondaryContainer,
                      ),
                    if (moduleName.isNotEmpty)
                      _Badge(
                        label: moduleName,
                        fg: semantics.academicNavy,
                        bg: scheme.secondaryContainer,
                      ),
                    for (final kp in question.knowledgePoints)
                      _Badge(
                        label: '# $kp',
                        fg: scheme.onSurfaceVariant,
                        bg: scheme.surfaceContainer,
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  question.stem,
                  style: const TextStyle(
                    fontSize: 15.5,
                    height: 1.55,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 14),
                for (final option in question.options) ...[
                  _DetailOptionRow(
                    option: option,
                    isCorrect: expected.contains(option.key),
                    isLastWrongChoice: wrongChoices.contains(option.key),
                    showMissedTag: question.type == QuestionType.multiple &&
                        wrongChoices.isNotEmpty,
                    semantics: semantics,
                  ),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 16,
                        runSpacing: 6,
                        children: [
                          Text(
                            '上次错选：${wrongChoices.isEmpty ? '未作答' : wrongChoices.join('')}',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: semantics.wrong,
                            ),
                          ),
                          Text(
                            '正确答案：${expected.isEmpty ? '暂缺' : expected.join('')}',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: semantics.correct,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        question.explanation.trim().isEmpty
                            ? '解析：暂无解析'
                            : '解析：${question.explanation.trim()}',
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.55,
                          color: scheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
                if (question.answerSource == AnswerSource.aiInferred) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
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
                        TextButton(
                          onPressed: _isVerifying ? null : _verifyInferredAnswer,
                          child: const Text('确认无误'),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // AI Deep Analysis card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.psychology_outlined,
                      size: 20,
                      color: semantics.multipleChoice,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'AI 深度拆解',
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                      ),
                      onPressed: _isAnalyzing ? null : _generateDeepAnalysis,
                      icon: _isAnalyzing
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          : const Icon(Icons.auto_awesome_outlined, size: 16),
                      label: Text(
                        _isAnalyzing
                            ? '拆解中…'
                            : cachedAnalysis.isNotEmpty
                                ? '重新生成'
                                : 'AI 深度拆解易错点',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (cachedAnalysis.isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: semantics.multipleChoiceContainer
                          .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color:
                            semantics.multipleChoice.withValues(alpha: 0.25),
                      ),
                    ),
                    child: SelectableText(
                      cachedAnalysis,
                      style: const TextStyle(fontSize: 13.5, height: 1.6),
                    ),
                  )
                else
                  Text(
                    '点击上方按钮，AI 将结合你上次的错选选项与本题已有知识点，剖析思维误区与干扰项（结果会自动缓存在本地）。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Persistent personal note card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.edit_note_outlined,
                      size: 20,
                      color: semantics.academicNavy,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '个人笔记',
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _noteController,
                  maxLines: 5,
                  minLines: 3,
                  decoration: const InputDecoration(
                    hintText: '记录易混概念、错因、时间节点或记忆口诀…',
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 40),
                    ),
                    onPressed: _isSavingNote ? null : _saveNote,
                    icon: _isSavingNote
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: Text(_isSavingNote ? '保存中…' : '保存笔记'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DetailOptionRow extends StatelessWidget {
  const _DetailOptionRow({
    required this.option,
    required this.isCorrect,
    required this.isLastWrongChoice,
    required this.showMissedTag,
    required this.semantics,
  });

  final QuestionOption option;
  final bool isCorrect;
  final bool isLastWrongChoice;
  final bool showMissedTag;
  final QuizSemanticColors semantics;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Color bg = Colors.transparent;
    Color borderColor = semantics.cardBorder;
    Color textColor = scheme.onSurface;
    IconData? icon;
    String? tag;
    Color? tagColor;

    if (isCorrect) {
      bg = semantics.correctContainer.withValues(alpha: 0.55);
      borderColor = semantics.correct;
      textColor = semantics.correct;
      icon = Icons.check_circle_outline;
      if (isLastWrongChoice) {
        tag = '正确·已选';
      } else if (showMissedTag) {
        tag = '漏选';
      } else {
        tag = '正确答案';
      }
      tagColor = semantics.correct;
    } else if (isLastWrongChoice) {
      bg = semantics.wrongContainer.withValues(alpha: 0.6);
      borderColor = semantics.wrong;
      textColor = semantics.wrong;
      icon = Icons.cancel_outlined;
      tag = '上次错选';
      tagColor = semantics.wrong;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
              fontSize: 14,
              color: textColor,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              option.text,
              style: TextStyle(
                fontSize: 14,
                height: 1.45,
                color: isCorrect || isLastWrongChoice
                    ? textColor
                    : scheme.onSurface,
              ),
            ),
          ),
          if (tag != null && tagColor != null) ...[
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tag,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: tagColor,
                  ),
                ),
                if (icon != null) ...[
                  const SizedBox(width: 4),
                  Icon(icon, size: 17, color: tagColor),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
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

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onBack});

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
