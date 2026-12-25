import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/exam.dart';
import '../../models/question.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'exam_result_screen.dart';

/// Spoiler-free exam taking screen persisting answers, flags, and elapsed time
/// locally on every selection, page switch, and lifecycle pause.
class ExamTakingScreen extends StatefulWidget {
  const ExamTakingScreen({
    super.key,
    required this.controller,
    required this.paperId,
    this.onOpenSimilarStudio,
  });

  final AppController controller;
  final String paperId;
  final SimilarStudioCallback? onOpenSimilarStudio;

  @override
  State<ExamTakingScreen> createState() => _ExamTakingScreenState();
}

class _ExamTakingScreenState extends State<ExamTakingScreen>
    with WidgetsBindingObserver {
  final PageController _pageController = PageController();

  ExamPaper? _paper;
  Map<String, List<String>> _answers = {};
  Set<String> _flaggedIds = {};
  int _currentIndex = 0;
  int _elapsedSeconds = 0;

  bool _isLoading = true;
  bool _isSubmitting = false;
  bool _submitted = false;
  bool _allowPop = false;
  String? _loadError;

  Timer? _timer;
  Timer? _autoNextTimer;
  bool _appPaused = false;
  bool _persistInFlight = false;
  bool _persistDirty = false;
  Completer<void>? _persistIdleCompleter;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPaper();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _autoNextTimer?.cancel();
    _pageController.dispose();
    if (_paper != null &&
        !_submitted &&
        !_isSubmitting &&
        _paper!.status == ExamPaperStatus.inProgress &&
        widget.controller.db.isOpen) {
      unawaited(_persistProgress());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _appPaused = true;
      unawaited(_persistProgress());
    } else if (state == AppLifecycleState.resumed) {
      _appPaused = false;
    }
  }

  Future<void> _loadPaper() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final paper = await widget.controller.examRepo.getPaperById(widget.paperId);
      if (!mounted) return;
      if (paper == null) {
        setState(() {
          _isLoading = false;
          _loadError = '未找到该份试卷，可能已被删除。';
        });
        return;
      }
      if (paper.status == ExamPaperStatus.submitted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          Navigator.of(context).pushReplacement(
            MaterialPageRoute<void>(
              builder: (_) => ExamResultScreen(
                controller: widget.controller,
                paperId: paper.id,
                onOpenSimilarStudio: widget.onOpenSimilarStudio,
              ),
            ),
          );
        });
        return;
      }
      if (paper.items.isEmpty) {
        setState(() {
          _isLoading = false;
          _loadError = '该试卷不包含任何有效题目。';
        });
        return;
      }

      setState(() {
        _paper = paper;
        _answers = {
          for (final entry in paper.answers.entries)
            entry.key: List<String>.from(normalizeAnswers(entry.value)),
        };
        _flaggedIds = paper.flaggedIds.toSet();
        _elapsedSeconds = paper.elapsedSeconds;
        _isLoading = false;
      });
      _startTimer();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = '加载试卷失败：$e';
      });
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _appPaused || _submitted || _isSubmitting) return;
      setState(() {
        _elapsedSeconds++;
      });
    });
  }

  Map<String, List<String>> _snapshotAnswers() {
    return {
      for (final entry in _answers.entries)
        if (entry.value.isNotEmpty) entry.key: List<String>.from(entry.value),
    };
  }

  ExamPaper _buildCurrentPaper() {
    final base = _paper!;
    return base.copyWith(
      answers: _snapshotAnswers(),
      flaggedIds: _flaggedIds.toList(),
      elapsedSeconds: _elapsedSeconds,
    );
  }

  /// Serializes `in_progress` saves and refuses to write once submission begins
  /// or if the database already records the paper as `submitted`.
  Future<void> _persistProgress() async {
    if (_paper == null ||
        _submitted ||
        _isSubmitting ||
        !widget.controller.db.isOpen) {
      return;
    }
    if (_persistInFlight) {
      _persistDirty = true;
      return _persistIdleCompleter?.future ?? Future.value();
    }

    _persistInFlight = true;
    _persistIdleCompleter = Completer<void>();
    try {
      do {
        _persistDirty = false;
        if (_submitted ||
            _isSubmitting ||
            _paper == null ||
            !widget.controller.db.isOpen) {
          break;
        }
        final currentPaper = _paper!;
        final persisted =
            await widget.controller.examRepo.getPaperById(currentPaper.id);
        if (persisted?.status == ExamPaperStatus.submitted) {
          _submitted = true;
          _paper = persisted;
          break;
        }
        if (_submitted ||
            _isSubmitting ||
            _paper == null ||
            !widget.controller.db.isOpen) {
          break;
        }
        await widget.controller.examRepo.savePaper(_buildCurrentPaper());
      } while (_persistDirty && !_submitted && !_isSubmitting);
    } finally {
      _persistInFlight = false;
      final completer = _persistIdleCompleter;
      _persistIdleCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<void> _waitForPendingPersist() async {
    final pending = _persistIdleCompleter;
    if (pending != null && !pending.isCompleted) {
      await pending.future;
    }
  }

  void _selectOption(ExamItemSnapshot item, QuestionOption option) {
    if (_isSubmitting || _submitted) return;
    _autoNextTimer?.cancel();

    final qId = item.questionId;
    final canonicalKey = option.key;
    final current = List<String>.from(_answers[qId] ?? const []);

    if (item.type == QuestionType.single) {
      setState(() {
        _answers[qId] = normalizeAnswers([canonicalKey]);
      });
      unawaited(_persistProgress());
      if (widget.controller.settings.autoNextOnSingle &&
          _currentIndex < _paper!.items.length - 1) {
        _autoNextTimer = Timer(const Duration(milliseconds: 220), () {
          if (!mounted || _isSubmitting || _submitted) return;
          _goToPage(_currentIndex + 1);
        });
      }
    } else {
      if (current.contains(canonicalKey)) {
        current.remove(canonicalKey);
      } else {
        current.add(canonicalKey);
      }
      final normalized = normalizeAnswers(current);
      setState(() {
        if (normalized.isEmpty) {
          _answers.remove(qId);
        } else {
          _answers[qId] = normalized;
        }
      });
      unawaited(_persistProgress());
    }
  }

  void _toggleFlag(String questionId) {
    if (_isSubmitting || _submitted) return;
    setState(() {
      if (!_flaggedIds.remove(questionId)) {
        _flaggedIds.add(questionId);
      }
    });
    unawaited(_persistProgress());
  }

  void _goToPage(int index) {
    final paper = _paper;
    if (paper == null) return;
    final clamped = index.clamp(0, paper.items.length - 1);
    _autoNextTimer?.cancel();
    if (_pageController.hasClients) {
      _pageController.jumpToPage(clamped);
    }
    if (clamped != _currentIndex) {
      setState(() {
        _currentIndex = clamped;
      });
    }
    unawaited(_persistProgress());
  }

  int _countAnswered(ExamPaper paper) {
    var count = 0;
    for (final item in paper.items) {
      if ((_answers[item.questionId] ?? const []).isNotEmpty) {
        count++;
      }
    }
    return count;
  }

  Future<void> _openAnswerSheet() async {
    final paper = _paper;
    if (paper == null || _isSubmitting || _submitted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final semantics = QuizSemanticColors.of(sheetContext);
        final scheme = Theme.of(sheetContext).colorScheme;
        final answeredCount = _countAnswered(paper);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      '答题卡',
                      style: Theme.of(sheetContext)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '已答 $answeredCount / ${paper.items.length}',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  children: [
                    _LegendItem(
                      color: semantics.academicNavy,
                      label: '已答',
                    ),
                    _LegendItem(
                      color: scheme.surfaceContainerHigh,
                      label: '未答',
                    ),
                    _LegendItem(
                      color: semantics.warning,
                      label: '存疑',
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(sheetContext).size.height * 0.48,
                  ),
                  child: GridView.builder(
                    shrinkWrap: true,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 6,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                    ),
                    itemCount: paper.items.length,
                    itemBuilder: (_, index) {
                      final item = paper.items[index];
                      final isAnswered =
                          (_answers[item.questionId] ?? const []).isNotEmpty;
                      final isFlagged = _flaggedIds.contains(item.questionId);
                      final isCurrent = index == _currentIndex;

                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _goToPage(index);
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            color: isAnswered
                                ? scheme.secondaryContainer
                                : scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isCurrent
                                  ? scheme.primary
                                  : isFlagged
                                      ? semantics.warning
                                      : semantics.cardBorder,
                              width: isCurrent ? 2 : 1,
                            ),
                          ),
                          child: Stack(
                            children: [
                              Center(
                                child: Text(
                                  '${index + 1}',
                                  style: TextStyle(
                                    fontWeight: isCurrent
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: isAnswered
                                        ? semantics.academicNavy
                                        : scheme.onSurface,
                                  ),
                                ),
                              ),
                              if (isFlagged)
                                Positioned(
                                  right: 4,
                                  top: 4,
                                  child: Icon(
                                    Icons.flag,
                                    size: 11,
                                    color: semantics.warning,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _isSubmitting
                      ? null
                      : () {
                          Navigator.of(sheetContext).pop();
                          _confirmAndSubmit();
                        },
                  child: const Text('立即交卷'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmAndSubmit() async {
    final paper = _paper;
    if (paper == null || _isSubmitting || _submitted) return;

    final unansweredCount = paper.items
        .where((item) => (_answers[item.questionId] ?? const []).isEmpty)
        .length;

    if (unansweredCount > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认交卷'),
          content: Text('还有 $unansweredCount 题未作答，确认交卷吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('去检查'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('仍然交卷'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    await _submitExam();
  }

  Future<void> _submitExam() async {
    final paper = _paper;
    if (paper == null || _isSubmitting || _submitted) return;

    setState(() {
      _isSubmitting = true;
    });
    _timer?.cancel();
    _autoNextTimer?.cancel();

    try {
      await _waitForPendingPersist();
      final paperToSubmit = _buildCurrentPaper();
      final result = await widget.controller.examEngine.submitExam(
        paper: paperToSubmit,
        settings: widget.controller.settings,
      );
      _submitted = true;
      _paper = result.submittedPaper;
      try {
        await widget.controller.refreshDashboard();
      } catch (_) {
        // Dashboard refreshes again when returning to QuizHomeScreen.
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => ExamResultScreen(
            controller: widget.controller,
            paperId: result.submittedPaper.id,
            newlyMasteredIds: result.newlyMasteredQuestionIds,
            onOpenSimilarStudio: widget.onOpenSimilarStudio,
          ),
        ),
      );
    } catch (e) {
      ExamPaper? persisted;
      if (widget.controller.db.isOpen) {
        try {
          persisted = await widget.controller.examRepo.getPaperById(paper.id);
        } catch (_) {
          // Fall back to standard error handling if status cannot be verified.
        }
      }
      if (persisted?.status == ExamPaperStatus.submitted) {
        _submitted = true;
        _paper = persisted;
        try {
          await widget.controller.refreshDashboard();
        } catch (_) {
          // Dashboard refreshes again when returning to QuizHomeScreen.
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('试卷已交卷，但错题记录同步出现异常：$e')),
          );
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => ExamResultScreen(
              controller: widget.controller,
              paperId: persisted!.id,
              onOpenSimilarStudio: widget.onOpenSimilarStudio,
            ),
          ),
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
      });
      _startTimer();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('交卷失败：$e')));
    }
  }

  Future<void> _handleBackRequest() async {
    if (_isSubmitting) return;
    await _persistProgress();
    if (!mounted) return;
    setState(() {
      _allowPop = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final paper = _paper;
    final semantics = QuizSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: _allowPop || _paper == null || _submitted,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_isSubmitting) {
          _handleBackRequest();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            paper?.title ?? '正在加载试卷',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (paper != null) ...[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: semantics.cardBorder),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.timer_outlined,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      formatElapsedDuration(_elapsedSeconds),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  onPressed: _isSubmitting ? null : _confirmAndSubmit,
                  child: Text(
                    _isSubmitting ? '交卷中…' : '交卷',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: _isSubmitting ? scheme.outline : scheme.primary,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null || paper == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.error_outline, size: 40),
                          const SizedBox(height: 12),
                          Text(
                            _loadError ?? '试卷数据异常',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('返回'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: [
                      LinearProgressIndicator(
                        value: (_currentIndex + 1) / paper.items.length,
                        minHeight: 3,
                        backgroundColor: scheme.surfaceContainer,
                      ),
                      Expanded(
                        child: PageView.builder(
                          controller: _pageController,
                          itemCount: paper.items.length,
                          onPageChanged: (index) {
                            _autoNextTimer?.cancel();
                            setState(() {
                              _currentIndex = index;
                            });
                            unawaited(_persistProgress());
                          },
                          itemBuilder: (_, index) {
                            final item = paper.items[index];
                            return _QuestionPage(
                              index: index,
                              total: paper.items.length,
                              item: item,
                              selectedCanonicalKeys:
                                  _answers[item.questionId] ?? const [],
                              isFlagged: _flaggedIds.contains(item.questionId),
                              semantics: semantics,
                              onSelectOption: (opt) => _selectOption(item, opt),
                              onToggleFlag: () => _toggleFlag(item.questionId),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
        bottomNavigationBar: paper == null
            ? null
            : SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLowest,
                    border: Border(
                      top: BorderSide(color: semantics.cardBorder),
                    ),
                  ),
                  child: Row(
                    children: [
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                        ),
                        onPressed: _currentIndex > 0 && !_isSubmitting
                            ? () => _goToPage(_currentIndex - 1)
                            : null,
                        child: const Text('上一题'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextButton.icon(
                          onPressed: _isSubmitting ? null : _openAnswerSheet,
                          icon: const Icon(Icons.grid_view_rounded, size: 18),
                          label: Text(
                            '答题卡 ${_countAnswered(paper)}/${paper.items.length}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (_currentIndex < paper.items.length - 1)
                        FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          onPressed: _isSubmitting
                              ? null
                              : () => _goToPage(_currentIndex + 1),
                          child: const Text('下一题'),
                        )
                      else
                        FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          onPressed: _isSubmitting ? null : _confirmAndSubmit,
                          child: Text(_isSubmitting ? '交卷中…' : '交卷'),
                        ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

class _QuestionPage extends StatelessWidget {
  const _QuestionPage({
    required this.index,
    required this.total,
    required this.item,
    required this.selectedCanonicalKeys,
    required this.isFlagged,
    required this.semantics,
    required this.onSelectOption,
    required this.onToggleFlag,
  });

  final int index;
  final int total;
  final ExamItemSnapshot item;
  final List<String> selectedCanonicalKeys;
  final bool isFlagged;
  final QuizSemanticColors semantics;
  final ValueChanged<QuestionOption> onSelectOption;
  final VoidCallback onToggleFlag;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isSingle = item.type == QuestionType.single;
    final typeFg = isSingle ? semantics.singleChoice : semantics.multipleChoice;
    final typeBg = isSingle
        ? semantics.singleChoiceContainer
        : semantics.multipleChoiceContainer;
    final orderedOptions = item.orderedOptions;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: typeBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isSingle ? '单选' : '多选',
                  style: TextStyle(
                    color: typeFg,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${index + 1} / $total',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${formatScoreValue(item.score)}分',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              FilterChip(
                label: Text(isFlagged ? '已存疑' : '标记存疑'),
                avatar: Icon(
                  isFlagged ? Icons.flag : Icons.outlined_flag,
                  size: 16,
                  color: isFlagged ? semantics.warning : scheme.onSurfaceVariant,
                ),
                selected: isFlagged,
                selectedColor: semantics.warningContainer,
                labelStyle: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isFlagged ? semantics.warning : scheme.onSurfaceVariant,
                ),
                onSelected: (_) => onToggleFlag(),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.stem,
                    style: const TextStyle(
                      fontSize: 16.5,
                      height: 1.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!isSingle) ...[
                    const SizedBox(height: 8),
                    Text(
                      '多选题提示：全部选对得满分，少选、多选或错选均得 0 分',
                      style: TextStyle(
                        fontSize: 12,
                        color: semantics.multipleChoice,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          for (var optIndex = 0; optIndex < orderedOptions.length; optIndex++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _OptionCard(
                displaySlotLabel: String.fromCharCode(0x41 + optIndex),
                text: orderedOptions[optIndex].text,
                isSingle: isSingle,
                isSelected:
                    selectedCanonicalKeys.contains(orderedOptions[optIndex].key),
                semantics: semantics,
                onTap: () => onSelectOption(orderedOptions[optIndex]),
              ),
            ),
        ],
      ),
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.displaySlotLabel,
    required this.text,
    required this.isSingle,
    required this.isSelected,
    required this.semantics,
    required this.onTap,
  });

  final String displaySlotLabel;
  final String text;
  final bool isSingle;
  final bool isSelected;
  final QuizSemanticColors semantics;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = isSingle ? semantics.singleChoice : semantics.multipleChoice;
    final accentBg = isSingle
        ? semantics.singleChoiceContainer
        : semantics.multipleChoiceContainer;

    return Material(
      color: isSelected
          ? accentBg.withValues(alpha: 0.55)
          : scheme.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected ? accent : semantics.cardBorder,
              width: isSelected ? 1.6 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: isSelected ? accent : scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(isSingle ? 14 : 7),
                ),
                child: Center(
                  child: Text(
                    displaySlotLabel,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: isSelected
                          ? (isSingle
                              ? semantics.onSingleChoice
                              : semantics.onMultipleChoice)
                          : scheme.onSurface,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    text,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.45,
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w400,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Icon(
                  isSingle
                      ? (isSelected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked)
                      : (isSelected
                          ? Icons.check_box
                          : Icons.check_box_outline_blank),
                  size: 20,
                  color: isSelected ? accent : scheme.outline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 5),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}
