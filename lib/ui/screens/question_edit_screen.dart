import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/database_helper.dart';
import '../../models/question.dart';
import '../../state/app_controller.dart';
import '../theme.dart';

/// Editor form for viewing, correcting, verifying, or deleting a single
/// multiple-choice [Question]. When [persistToDb] is `false`, returns the
/// edited [Question] via `Navigator.pop` without touching SQLite (used by
/// import preview).
class QuestionEditScreen extends StatefulWidget {
  const QuestionEditScreen({
    super.key,
    required this.controller,
    required this.question,
    this.persistToDb = true,
  });

  final AppController controller;
  final Question question;
  final bool persistToDb;

  @override
  State<QuestionEditScreen> createState() => _QuestionEditScreenState();
}

class _QuestionEditScreenState extends State<QuestionEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _stemController;
  late final TextEditingController _explanationController;
  late final TextEditingController _kpInputController;

  late QuestionType _type;
  late String _moduleId;
  late AnswerSource _answerSource;
  late Set<String> _selectedAnswers;
  late List<String> _originalAnswersNormalized;
  late List<String> _knowledgePoints;
  late List<_OptionEntry> _options;

  bool _isSaving = false;
  bool _isDeleting = false;
  bool _isVerifying = false;
  String? _optionValidationError;

  @override
  void initState() {
    super.initState();
    final q = widget.question;
    _stemController = TextEditingController(text: q.stem);
    _explanationController = TextEditingController(text: q.explanation);
    _kpInputController = TextEditingController();

    _type = q.type;
    _moduleId = _resolveValidModuleId(q.moduleId);
    _answerSource = q.answerSource;
    _knowledgePoints = List<String>.from(q.knowledgePoints);

    // Re-key incoming options contiguously to A..H while preserving answer
    // mappings (e.g. ['A', 'C'] with answer ['C'] -> ['A', 'B'] with ['B']).
    final initialKeyMap = <String, String>{};
    _options = <_OptionEntry>[];
    for (var i = 0; i < q.options.length; i++) {
      final opt = q.options[i];
      final oldKey = opt.key.toUpperCase();
      final newKey = _keyForIndex(i);
      initialKeyMap.putIfAbsent(oldKey, () => newKey);
      _options.add(
        _OptionEntry(
          key: newKey,
          controller: TextEditingController(text: opt.text),
        ),
      );
    }

    final validKeys = _options.map((o) => o.key).toSet();
    final mappedAnswers = <String>{};
    for (final oldKey in normalizeAnswers(q.correctAnswers)) {
      final mapped = initialKeyMap[oldKey];
      if (mapped != null && validKeys.contains(mapped)) {
        mappedAnswers.add(mapped);
      }
    }
    _selectedAnswers = mappedAnswers;
    _originalAnswersNormalized = mappedAnswers.toList()..sort();
  }

  @override
  void dispose() {
    _stemController.dispose();
    _explanationController.dispose();
    _kpInputController.dispose();
    for (final entry in _options) {
      entry.controller.dispose();
    }
    super.dispose();
  }

  String _resolveValidModuleId(String candidate) {
    final modules = widget.controller.modules;
    if (modules.isEmpty) {
      return candidate.isNotEmpty ? candidate : DatabaseHelper.fallbackModuleId;
    }
    for (final m in modules) {
      if (m.id == candidate) return m.id;
    }
    for (final m in modules) {
      if (m.id == DatabaseHelper.fallbackModuleId) return m.id;
    }
    return modules.first.id;
  }

  String _keyForIndex(int index) => String.fromCharCode(0x41 + index);

  void _onTypeChanged(QuestionType next) {
    if (next == _type) return;
    setState(() {
      _type = next;
      if (_type == QuestionType.single && _selectedAnswers.length > 1) {
        final sorted = _selectedAnswers.toList()..sort();
        _selectedAnswers = {sorted.first};
      }
    });
  }

  void _toggleAnswer(String key) {
    setState(() {
      if (_type == QuestionType.single) {
        if (_selectedAnswers.contains(key) && _selectedAnswers.length == 1) {
          _selectedAnswers.clear();
        } else {
          _selectedAnswers = {key};
        }
      } else {
        if (_selectedAnswers.contains(key)) {
          _selectedAnswers.remove(key);
        } else {
          _selectedAnswers.add(key);
        }
      }
    });
  }

  void _addOption() {
    if (_options.length >= 8) return;
    setState(() {
      final nextKey = _keyForIndex(_options.length);
      _options.add(
        _OptionEntry(key: nextKey, controller: TextEditingController()),
      );
      _optionValidationError = null;
    });
  }

  void _removeOption(int index) {
    if (_options.length <= 2) {
      _showSnack('至少需要保留 2 个选项');
      return;
    }
    setState(() {
      final removed = _options.removeAt(index);
      removed.controller.dispose();
      // Re-key remaining options A..H and preserve selected answers.
      final updatedAnswers = <String>{};
      for (var i = 0; i < _options.length; i++) {
        final oldKey = _options[i].key;
        final newKey = _keyForIndex(i);
        _options[i].key = newKey;
        if (_selectedAnswers.contains(oldKey)) {
          updatedAnswers.add(newKey);
        }
      }
      _selectedAnswers = updatedAnswers;
      _optionValidationError = null;
    });
  }

  void _addKnowledgePointsFromInput([String? explicit]) {
    final raw = (explicit ?? _kpInputController.text).trim();
    if (raw.isEmpty) return;
    final parts = raw
        .split(RegExp(r'[,，;；、/|]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty);
    setState(() {
      for (final tag in parts) {
        if (!_knowledgePoints.contains(tag)) {
          _knowledgePoints.add(tag);
        }
      }
      if (explicit == null) {
        _kpInputController.clear();
      }
    });
  }

  Future<void> _confirmVerifyInferredAnswer() async {
    if (_isVerifying) return;
    setState(() => _isVerifying = true);
    try {
      if (widget.persistToDb) {
        await widget.controller.questionRepo
            .verifyInferredAnswer(widget.question.id);
        await widget.controller.refreshDashboard();
      }
      if (!mounted) return;
      setState(() {
        _answerSource = AnswerSource.verified;
      });
      _showSnack('已确认答案无误');
    } catch (e) {
      if (!mounted) return;
      _showSnack('确认失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isVerifying = false);
      }
    }
  }

  Future<void> _save() async {
    if (_isSaving || _isDeleting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    if (_options.length < 2) {
      setState(() {
        _optionValidationError = '选择题至少需要 2 个选项（请点击“添加选项”补充）';
      });
      return;
    }

    final builtOptions = <QuestionOption>[];
    final keyMap = <String, String>{};
    for (var i = 0; i < _options.length; i++) {
      final text = _options[i].controller.text.trim();
      if (text.isEmpty) {
        setState(() {
          _optionValidationError = '选项 ${_options[i].key} 内容不能为空';
        });
        return;
      }
      final newKey = _keyForIndex(i);
      keyMap[_options[i].key] = newKey;
      builtOptions.add(QuestionOption(key: newKey, text: text));
    }
    setState(() => _optionValidationError = null);

    // Commit any pending text sitting in the knowledge-point box.
    if (_kpInputController.text.trim().isNotEmpty) {
      _addKnowledgePointsFromInput();
    }

    final stem = _stemController.text.trim();
    final explanation = _explanationController.text.trim();
    final validKeys = builtOptions.map((o) => o.key).toSet();
    final sortedAnswers = _selectedAnswers
        .map((oldKey) => keyMap[oldKey])
        .whereType<String>()
        .where(validKeys.contains)
        .toSet()
        .toList()
      ..sort();

    final answersChanged =
        !listEquals(sortedAnswers, _originalAnswersNormalized);

    final AnswerSource resolvedAnswerSource;
    if (sortedAnswers.isEmpty) {
      resolvedAnswerSource = AnswerSource.missing;
    } else if (answersChanged) {
      resolvedAnswerSource = AnswerSource.verified;
    } else if (_answerSource == AnswerSource.missing) {
      resolvedAnswerSource = AnswerSource.verified;
    } else {
      resolvedAnswerSource = _answerSource;
    }

    final effectiveType =
        sortedAnswers.length > 1 ? QuestionType.multiple : _type;

    final updated = widget.question.copyWith(
      type: effectiveType,
      stem: stem,
      options: builtOptions,
      correctAnswers: sortedAnswers,
      explanation: explanation,
      moduleId: _moduleId,
      knowledgePoints: List<String>.unmodifiable(_knowledgePoints),
      answerSource: resolvedAnswerSource,
      contentHash: computeContentHash(
        type: effectiveType,
        stem: stem,
        options: builtOptions,
      ),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    if (!widget.persistToDb) {
      Navigator.of(context).pop(updated);
      return;
    }

    setState(() => _isSaving = true);
    try {
      await widget.controller.questionRepo.updateQuestion(updated);
      await widget.controller.refreshDashboard();
      if (!mounted) return;
      _showSnack('已保存题目修改');
      Navigator.of(context).pop(updated);
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _confirmDelete() async {
    if (!widget.persistToDb || _isDeleting || _isSaving) return;
    final linkedMistakes = await widget.controller.questionRepo
        .countLinkedMistakesForQuestion(widget.question.id);
    if (!mounted) return;

    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除题目'),
        content: Text(
          linkedMistakes > 0
              ? '确定删除该题目吗？将同时移除关联错题记录（共 $linkedMistakes 条），但保留历史试卷成绩单。'
              : '确定删除该题目吗？将同时移除关联错题记录，但保留历史试卷成绩单。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      await widget.controller.questionRepo.deleteQuestion(widget.question.id);
      await widget.controller.refreshDashboard();
      if (!mounted) return;
      _showSnack('已删除题目');
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      _showSnack('删除失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isDeleting = false);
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
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);
    final modules = widget.controller.modules;
    final existingKps = widget.controller.importedKnowledgePoints
        .where((kp) => !_knowledgePoints.contains(kp))
        .take(16)
        .toList();

    final sortedAnswers = _selectedAnswers.toList()..sort();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.persistToDb ? '编辑题目' : '编辑待导入题目'),
        actions: [
          if (widget.persistToDb)
            IconButton(
              tooltip: '删除题目',
              onPressed: (_isDeleting || _isSaving) ? null : _confirmDelete,
              icon: Icon(Icons.delete_outline, color: scheme.error),
            ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
          children: [
            if (_answerSource == AnswerSource.aiInferred) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: semantics.warningContainer,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: semantics.warning.withValues(alpha: 0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_outlined,
                          size: 20,
                          color: semantics.warning,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'AI 推断答案待复核',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: semantics.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '本题原文本缺失答案，当前答案由 AI 推断生成，请核对后点击下方按钮确认。',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: semantics.warning,
                        foregroundColor: semantics.onWarning,
                      ),
                      onPressed:
                          _isVerifying ? null : _confirmVerifyInferredAnswer,
                      icon: const Icon(Icons.verified_outlined, size: 18),
                      label: const Text('确认答案无误'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            Text(
              '题型',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            SegmentedButton<QuestionType>(
              segments: const [
                ButtonSegment(
                  value: QuestionType.single,
                  label: Text('单选'),
                  icon: Icon(Icons.radio_button_checked_outlined),
                ),
                ButtonSegment(
                  value: QuestionType.multiple,
                  label: Text('多选'),
                  icon: Icon(Icons.check_box_outlined),
                ),
              ],
              selected: {_type},
              onSelectionChanged: (values) {
                if (values.isNotEmpty) {
                  _onTypeChanged(values.first);
                }
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _stemController,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: '题干内容',
                hintText: '请输入完整题干',
                alignLabelWithHint: true,
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return '题干不能为空';
                }
                return null;
              },
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Text(
                  '选项与正确答案',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const Spacer(),
                Text(
                  sortedAnswers.isEmpty
                      ? '未设置答案'
                      : '当前答案：${sortedAnswers.join('、')}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: sortedAnswers.isEmpty
                        ? semantics.warning
                        : semantics.correct,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _type == QuestionType.single
                  ? '点击左侧字母或圆圈设为唯一正确答案'
                  : '点击左侧字母或复选框勾选全部正确答案',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            if (_options.isEmpty)
              Container(
                padding: const EdgeInsets.all(14),
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: semantics.wrongContainer,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: semantics.wrong.withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  '当前没有任何选项，请点击下方“添加选项”至少添加 2 个选项。',
                  style: TextStyle(fontSize: 13, color: scheme.onSurface),
                ),
              ),
            for (var i = 0; i < _options.length; i++) ...[
              _OptionEditorRow(
                entry: _options[i],
                isSingle: _type == QuestionType.single,
                isSelected: _selectedAnswers.contains(_options[i].key),
                canDelete: _options.length > 2,
                onToggleAnswer: () => _toggleAnswer(_options[i].key),
                onDelete: () => _removeOption(i),
                onChanged: () {
                  if (_optionValidationError != null) {
                    setState(() => _optionValidationError = null);
                  }
                },
              ),
              const SizedBox(height: 8),
            ],
            if (_optionValidationError != null) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _optionValidationError!,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.error,
                  ),
                ),
              ),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _options.length >= 8 ? null : _addOption,
                icon: const Icon(Icons.add, size: 18),
                label: Text(
                  _options.length >= 8 ? '已达上限（8 项）' : '添加选项（A–H）',
                ),
              ),
            ),
            const SizedBox(height: 18),
            TextFormField(
              controller: _explanationController,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: '答案解析',
                hintText: '填写解题思路或考点说明（可选）',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            if (modules.isNotEmpty)
              DropdownButtonFormField<String>(
                initialValue: _moduleId,
                decoration: const InputDecoration(
                  labelText: '所属模块',
                ),
                items: [
                  for (final m in modules)
                    DropdownMenuItem(
                      value: m.id,
                      child: Text(m.name),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _moduleId = value);
                  }
                },
              ),
            const SizedBox(height: 18),
            Text(
              '知识点标签',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            if (_knowledgePoints.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final kp in _knowledgePoints)
                    InputChip(
                      label: Text(kp),
                      onDeleted: () {
                        setState(() => _knowledgePoints.remove(kp));
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _kpInputController,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _addKnowledgePointsFromInput(),
                    decoration: const InputDecoration(
                      hintText: '输入知识点，可用逗号/顿号分隔',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _addKnowledgePointsFromInput,
                  child: const Text('添加'),
                ),
              ],
            ),
            if (existingKps.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '题库已有知识点（点击快速复用）：',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final kp in existingKps)
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(kp),
                      onPressed: () => _addKnowledgePointsFromInput(kp),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(
            color: Theme.of(context).cardTheme.color ?? scheme.surface,
            border: Border(top: BorderSide(color: semantics.cardBorder)),
          ),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_isSaving || _isDeleting) ? null : _save,
                  icon: _isSaving
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(widget.persistToDb ? '保存修改' : '应用修改'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionEntry {
  _OptionEntry({required this.key, required this.controller});

  String key;
  final TextEditingController controller;
}

class _OptionEditorRow extends StatelessWidget {
  const _OptionEditorRow({
    required this.entry,
    required this.isSingle,
    required this.isSelected,
    required this.canDelete,
    required this.onToggleAnswer,
    required this.onDelete,
    required this.onChanged,
  });

  final _OptionEntry entry;
  final bool isSingle;
  final bool isSelected;
  final bool canDelete;
  final VoidCallback onToggleAnswer;
  final VoidCallback onDelete;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);
    final activeBg =
        isSelected ? semantics.correctContainer : scheme.surfaceContainerLow;
    final activeFg = isSelected ? semantics.correct : scheme.onSurfaceVariant;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onToggleAnswer,
          child: Tooltip(
            message: isSelected ? '取消设为正确答案' : '设为正确答案',
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: activeBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isSelected
                      ? semantics.correct
                      : semantics.cardBorder,
                  width: isSelected ? 1.5 : 1,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    isSingle
                        ? (isSelected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off)
                        : (isSelected
                            ? Icons.check_box
                            : Icons.check_box_outline_blank),
                    size: 16,
                    color: activeFg,
                  ),
                  Text(
                    entry.key,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: activeFg,
                      height: 1.1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            controller: entry.controller,
            minLines: 1,
            maxLines: 3,
            onChanged: (_) => onChanged(),
            decoration: InputDecoration(
              hintText: '选项 ${entry.key} 内容',
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: canDelete ? '删除选项 ${entry.key}' : '至少保留 2 个选项',
          onPressed: onDelete,
          icon: Icon(
            Icons.remove_circle_outline,
            color: canDelete ? scheme.onSurfaceVariant : scheme.outlineVariant,
          ),
        ),
      ],
    );
  }
}
