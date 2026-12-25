import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../data/database_helper.dart';
import '../../models/import_job.dart';
import '../../models/module.dart';
import '../../models/question.dart';
import '../../services/ai_import_organizer.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'question_edit_screen.dart';

enum _ImportStage { intake, processing, preview }

/// Three-stage hybrid import flow (`intake` -> `processing` -> `preview`)
/// supporting file-extracted text, structured CSV/JSON candidates, pasted
/// text, and resumable Mode 2 chunked [ImportJob]s.
class ImportFlowScreen extends StatefulWidget {
  const ImportFlowScreen({
    super.key,
    required this.controller,
    this.resumeJob,
    this.initialPasteMode = false,
    this.targetMistakeBook = false,
    this.initialSourceName,
    this.initialRawText,
    this.initialStructuredCandidates,
  });

  final AppController controller;
  final ImportJob? resumeJob;
  final bool initialPasteMode;
  final bool targetMistakeBook;
  final String? initialSourceName;
  final String? initialRawText;
  final List<ParsedCandidateQuestion>? initialStructuredCandidates;

  /// Merges AI-enriched metadata back onto structured CSV/JSON candidates,
  /// matching by exact `contentHash` first and falling back to
  /// `normalizedStem` only when both the enriched and remaining original
  /// entries are unique for that stem.
  @visibleForTesting
  static List<ParsedCandidateQuestion> mergeStructuredMetadata(
    List<ParsedCandidateQuestion> originals,
    List<ParsedCandidateQuestion> enriched,
  ) {
    final enrichedByHash = <String, List<int>>{};
    final enrichedByStem = <String, List<int>>{};
    for (var i = 0; i < enriched.length; i++) {
      final item = enriched[i];
      if (item.contentHash.isNotEmpty) {
        enrichedByHash.putIfAbsent(item.contentHash, () => <int>[]).add(i);
      }
      final stemKey = normalizeStemForWarning(item.stem);
      if (stemKey.isNotEmpty) {
        enrichedByStem.putIfAbsent(stemKey, () => <int>[]).add(i);
      }
    }

    final matchedIndices = List<int?>.filled(originals.length, null);
    final usedEnriched = <int>{};

    // Pass 1: exact contentHash match (handles duplicate stems with different
    // options without cross-contaminating metadata).
    for (var i = 0; i < originals.length; i++) {
      final hash = originals[i].contentHash;
      if (hash.isEmpty) continue;
      final candidates = enrichedByHash[hash];
      if (candidates == null || candidates.isEmpty) continue;
      int? chosen;
      for (final idx in candidates) {
        if (!usedEnriched.contains(idx)) {
          chosen = idx;
          break;
        }
      }
      // Identical contentHash rows share exact type, stem, and options, so
      // reusing the first matching hash entry is safe when enriched deduplicated.
      chosen ??= candidates.first;
      matchedIndices[i] = chosen;
      usedEnriched.add(chosen);
    }

    // Count remaining unmatched originals per normalized stem so ambiguous
    // fallback matches are rejected.
    final unmatchedStemCounts = <String, int>{};
    for (var i = 0; i < originals.length; i++) {
      if (matchedIndices[i] != null) continue;
      final stemKey = normalizeStemForWarning(originals[i].stem);
      if (stemKey.isEmpty) continue;
      unmatchedStemCounts[stemKey] = (unmatchedStemCounts[stemKey] ?? 0) + 1;
    }

    // Pass 2: fallback to normalizedStem only if unmatched and unique in both
    // enriched and remaining unmatched originals.
    for (var i = 0; i < originals.length; i++) {
      if (matchedIndices[i] != null) continue;
      final stemKey = normalizeStemForWarning(originals[i].stem);
      if (stemKey.isEmpty) continue;
      if (unmatchedStemCounts[stemKey] != 1) continue;
      final stemMatches = enrichedByStem[stemKey];
      if (stemMatches == null || stemMatches.length != 1) continue;
      final idx = stemMatches.single;
      if (usedEnriched.contains(idx)) continue;
      matchedIndices[i] = idx;
      usedEnriched.add(idx);
    }

    final merged = <ParsedCandidateQuestion>[];
    for (var i = 0; i < originals.length; i++) {
      final orig = originals[i];
      final matchIdx = matchedIndices[i];
      if (matchIdx == null) {
        merged.add(orig);
        continue;
      }
      final patch = enriched[matchIdx];
      merged.add(
        orig.copyWith(
          moduleId: patch.moduleId.isNotEmpty ? patch.moduleId : orig.moduleId,
          suggestedModuleName: patch.suggestedModuleName.isNotEmpty
              ? patch.suggestedModuleName
              : orig.suggestedModuleName,
          knowledgePoints: patch.knowledgePoints.isNotEmpty
              ? patch.knowledgePoints
              : orig.knowledgePoints,
          explanation: patch.explanation.isNotEmpty
              ? patch.explanation
              : orig.explanation,
          correctAnswers: orig.correctAnswers.isNotEmpty
              ? orig.correctAnswers
              : patch.correctAnswers,
          answerSource: orig.correctAnswers.isNotEmpty
              ? orig.answerSource
              : patch.answerSource,
          aiEnriched: patch.aiEnriched,
          duplicateKind: patch.duplicateKind,
          duplicateQuestionId: patch.duplicateQuestionId,
          resolution: patch.resolution,
        ),
      );
    }
    return merged;
  }

  @override
  State<ImportFlowScreen> createState() => _ImportFlowScreenState();
}

class _ImportFlowScreenState extends State<ImportFlowScreen> {
  static const Uuid _uuid = Uuid();

  late final TextEditingController _packNameController;
  late final TextEditingController _pasteController;

  _ImportStage _stage = _ImportStage.intake;
  bool _useAi = true;
  bool _forceAiDirect = false;
  bool _isCancelling = false;
  bool _isCommitting = false;
  bool _alsoAddToBank = false;

  ImportCancellationToken? _cancelToken;
  int _progressProcessed = 0;
  int _progressTotal = 0;
  String _progressStage = '正在准备解析…';
  bool _usedAiDirectMode = false;

  List<ParsedCandidateQuestion> _candidates = const [];
  String? _warningMessage;
  String? _resumableJobId;
  ImportResolution _globalDuplicatePolicy = ImportResolution.skip;

  bool get _hasApiKey => widget.controller.settings.hasApiKey;

  bool get _hasStructuredCandidates =>
      widget.initialStructuredCandidates != null &&
      widget.initialStructuredCandidates!.isNotEmpty;

  bool get _isResumeMode => widget.resumeJob != null;

  bool get _isPasteInput =>
      !_isResumeMode &&
      !_hasStructuredCandidates &&
      (widget.initialPasteMode || (widget.initialRawText ?? '').isEmpty);

  @override
  void initState() {
    super.initState();
    _useAi = _hasApiKey;

    final defaultPackName = _deriveInitialPackName();
    _packNameController = TextEditingController(text: defaultPackName);
    _pasteController = TextEditingController(text: widget.initialRawText ?? '');
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _setWakelock(false);
    _packNameController.dispose();
    _pasteController.dispose();
    super.dispose();
  }

  String _deriveInitialPackName() {
    if (widget.resumeJob != null && widget.resumeJob!.sourceName.isNotEmpty) {
      return p.basenameWithoutExtension(widget.resumeJob!.sourceName);
    }
    if (widget.initialSourceName != null &&
        widget.initialSourceName!.trim().isNotEmpty) {
      final base = p.basenameWithoutExtension(widget.initialSourceName!.trim());
      return base.isNotEmpty ? base : widget.initialSourceName!.trim();
    }
    final ts = formatExamTimestamp(DateTime.now().millisecondsSinceEpoch);
    if (widget.targetMistakeBook) {
      return widget.initialPasteMode ? '错题粘贴导入 $ts' : '导入错题 $ts';
    }
    return widget.initialPasteMode ? '粘贴导入 $ts' : '导入题包 $ts';
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {
      // Ignore MissingPluginException / PlatformException in headless tests.
    }
  }

  void _onProgress(ImportProgress progress) {
    if (!mounted) return;
    setState(() {
      _progressProcessed = progress.processed;
      _progressTotal = progress.total;
      _progressStage = progress.stage;
      _usedAiDirectMode = progress.usedAiDirectMode;
    });
  }

  String _serializeStructuredForEnrich(List<ParsedCandidateQuestion> list) {
    final buffer = StringBuffer();
    for (var i = 0; i < list.length; i++) {
      final q = list[i];
      final typeTag = q.type == QuestionType.multiple ? '（多选）' : '（单选）';
      buffer.writeln('${i + 1}. $typeTag${q.stem}');
      for (final opt in q.options) {
        buffer.writeln('${opt.key}. ${opt.text}');
      }
      if (q.correctAnswers.isNotEmpty) {
        buffer.writeln('答案：${q.correctAnswers.join()}');
      }
      if (q.explanation.trim().isNotEmpty) {
        buffer.writeln('解析：${q.explanation.trim()}');
      }
      buffer.writeln();
    }
    return buffer.toString();
  }

  Future<void> _startOrganize({bool previewOnlyResume = false}) async {
    final effectiveUseAi = _useAi && _hasApiKey;
    final token = ImportCancellationToken();
    _cancelToken = token;

    setState(() {
      _stage = _ImportStage.processing;
      _isCancelling = false;
      _progressProcessed = 0;
      _progressTotal = 0;
      _progressStage = previewOnlyResume ? '正在检查重复题目…' : '正在准备解析题目…';
      _usedAiDirectMode = false;
      _warningMessage = null;
    });

    await _setWakelock(true);
    try {
      final ImportPreviewResult result;
      final sourceName = _packNameController.text.trim().isNotEmpty
          ? _packNameController.text.trim()
          : (widget.initialSourceName ??
              (widget.targetMistakeBook ? '导入错题' : '导入题包'));

      final duplicateInBankOnly = !widget.targetMistakeBook;

      if (widget.resumeJob != null) {
        if (previewOnlyResume) {
          final annotated = await widget.controller.aiImportOrganizer
              .annotateDuplicates(
            widget.resumeJob!.parsedItems,
            inBankOnly: duplicateInBankOnly,
          );
          result = ImportPreviewResult(
            candidates: annotated,
            enrichedCount: annotated.where((c) => c.aiEnriched).length,
            unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
            warningMessage:
                '当前仅预览已暂存的 ${annotated.length} 道题目（原任务已完成 ${widget.resumeJob!.completedChunks}/${widget.resumeJob!.totalChunks} 段）。',
            resumableJobId: widget.resumeJob!.id,
          );
        } else {
          result = await widget.controller.aiImportOrganizer.resumeImportJob(
            job: widget.resumeJob!,
            settings: widget.controller.settings,
            duplicateInBankOnly: duplicateInBankOnly,
            cancelToken: token,
            onProgress: _onProgress,
          );
        }
      } else if (_hasStructuredCandidates) {
        final structured = widget.initialStructuredCandidates!;
        if (!effectiveUseAi) {
          _onProgress(
            ImportProgress(
              processed: structured.length,
              total: structured.length,
              stage: '正在检查重复题目…',
              usedAiDirectMode: false,
            ),
          );
          final annotated = await widget.controller.aiImportOrganizer
              .annotateDuplicates(
            structured,
            inBankOnly: duplicateInBankOnly,
          );
          result = ImportPreviewResult(
            candidates: annotated,
            enrichedCount: 0,
            unenrichedCount: annotated.length,
          );
        } else {
          final serialized = _serializeStructuredForEnrich(structured);
          final organized = await widget.controller.aiImportOrganizer
              .organizeText(
            sourceName: sourceName,
            rawText: serialized,
            settings: widget.controller.settings,
            forceAiDirect: false,
            useAi: true,
            duplicateInBankOnly: duplicateInBankOnly,
            cancelToken: token,
            onProgress: _onProgress,
          );
          final merged = ImportFlowScreen.mergeStructuredMetadata(
            structured,
            organized.candidates,
          );
          final reAnnotated = await widget.controller.aiImportOrganizer
              .annotateDuplicates(
            merged,
            inBankOnly: duplicateInBankOnly,
          );
          result = ImportPreviewResult(
            candidates: reAnnotated,
            enrichedCount: reAnnotated.where((c) => c.aiEnriched).length,
            unenrichedCount: reAnnotated.where((c) => !c.aiEnriched).length,
            warningMessage: organized.warningMessage,
            resumableJobId: organized.resumableJobId,
          );
        }
      } else {
        final rawText = _isPasteInput
            ? _pasteController.text
            : (widget.initialRawText ?? '');
        result = await widget.controller.aiImportOrganizer.organizeText(
          sourceName: sourceName,
          rawText: rawText,
          settings: widget.controller.settings,
          forceAiDirect: effectiveUseAi && _forceAiDirect,
          useAi: effectiveUseAi,
          duplicateInBankOnly: duplicateInBankOnly,
          cancelToken: token,
          onProgress: _onProgress,
        );
      }

      await widget.controller.refreshDashboard();
      if (!mounted) return;
      setState(() {
        _candidates = result.candidates;
        _warningMessage = result.warningMessage;
        _resumableJobId = result.resumableJobId;
        _globalDuplicatePolicy = ImportResolution.skip;
        _stage = _ImportStage.preview;
        _isCancelling = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _ImportStage.intake;
        _isCancelling = false;
      });
      _showSnack('整理失败：$e');
    } finally {
      await _setWakelock(false);
    }
  }

  void _requestCancelProcessing() {
    if (_isCancelling) return;
    _cancelToken?.cancel();
    setState(() {
      _isCancelling = true;
      _progressStage = '正在取消并保留已整理题目…';
    });
  }

  Future<void> _discardResumeJob() async {
    final job = widget.resumeJob;
    if (job == null) return;
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃未完成的导入'),
        content: Text('确定放弃「${job.sourceName}」的已保存进度吗？此操作无法撤销。'),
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
            child: const Text('确认放弃'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.controller.sessionRepo.deleteImportJob(job.id);
    await widget.controller.refreshDashboard();
    if (!mounted) return;
    _showSnack('已放弃未完成的导入任务');
    Navigator.of(context).pop(false);
  }

  void _applyGlobalDuplicatePolicy(ImportResolution policy) {
    setState(() {
      _globalDuplicatePolicy = policy;
      _candidates = [
        for (final c in _candidates)
          if (c.duplicateKind == DuplicateKind.exactContent)
            c.copyWith(resolution: policy)
          else
            c,
      ];
    });
  }

  void _setCandidateResolution(int index, ImportResolution resolution) {
    setState(() {
      final list = List<ParsedCandidateQuestion>.from(_candidates);
      list[index] = list[index].copyWith(resolution: resolution);
      _candidates = list;
    });
  }

  void _toggleCandidateExcluded(int index) {
    setState(() {
      final list = List<ParsedCandidateQuestion>.from(_candidates);
      list[index] = list[index].copyWith(excluded: !list[index].excluded);
      _candidates = list;
    });
  }

  Future<void> _editCandidate(int index) async {
    final c = _candidates[index];
    final now = DateTime.now().millisecondsSinceEpoch;
    final moduleId = _resolveModuleId(c.moduleId);
    final asQuestion = Question(
      id: c.localId,
      packId: '',
      type: c.type,
      stem: c.stem,
      options: c.options,
      correctAnswers: c.correctAnswers,
      explanation: c.explanation,
      moduleId: moduleId,
      knowledgePoints: c.knowledgePoints,
      source: QuestionSource.imported,
      answerSource: c.answerSource,
      aiEnriched: c.aiEnriched,
      inBank: !widget.targetMistakeBook || _alsoAddToBank,
      contentHash: c.contentHash,
      createdAt: now,
      updatedAt: now,
    );

    final edited = await Navigator.of(context).push<Question>(
      MaterialPageRoute<Question>(
        builder: (_) => QuestionEditScreen(
          controller: widget.controller,
          question: asQuestion,
          persistToDb: false,
        ),
      ),
    );
    if (edited == null || !mounted) return;

    final updatedCandidate = c.copyWith(
      type: edited.type,
      stem: edited.stem,
      options: edited.options,
      correctAnswers: edited.correctAnswers,
      explanation: edited.explanation,
      moduleId: edited.moduleId,
      suggestedModuleName: widget.controller.moduleNameFor(edited.moduleId),
      knowledgePoints: edited.knowledgePoints,
      answerSource: edited.answerSource,
      contentHash: edited.contentHash,
      normalizedStem: normalizeStemForWarning(edited.stem),
    );

    final rechecked = await widget.controller.aiImportOrganizer
        .annotateDuplicates(
      [updatedCandidate],
      inBankOnly: !widget.targetMistakeBook,
    );
    if (!mounted) return;

    setState(() {
      final list = List<ParsedCandidateQuestion>.from(_candidates);
      final updated = rechecked.first;
      final keepPriorResolution =
          edited.contentHash == c.contentHash &&
          updated.duplicateKind == c.duplicateKind;
      list[index] = updated.copyWith(
        excluded: c.excluded,
        resolution: keepPriorResolution ? c.resolution : updated.resolution,
      );
      _candidates = list;
    });
  }

  String _resolveModuleId(String candidate) {
    final modules = widget.controller.modules;
    for (final m in modules) {
      if (m.id == candidate) return m.id;
    }
    return DatabaseHelper.fallbackModuleId;
  }

  Future<void> _confirmImport() async {
    if (_isCommitting) return;
    final active = _candidates.where((c) => !c.excluded).toList();
    final blocked = active.where((c) => c.hasOptionError).toList();
    if (blocked.isNotEmpty) {
      _showSnack('仍有 ${blocked.length} 道题目选项少于 2 个，请先编辑修复或排除');
      return;
    }

    final toInsert = <Question>[];
    final toOverwrite = <Question>[];
    final skippedDuplicateIds = <String>[];
    var skippedCount = 0;

    final now = DateTime.now().millisecondsSinceEpoch;
    final saveInBank = !widget.targetMistakeBook || _alsoAddToBank;
    final packId = 'pack_${_uuid.v4()}';
    final effectivePackId =
        saveInBank ? packId : DatabaseHelper.mistakeImportPackId;
    final packName = _packNameController.text.trim().isNotEmpty
        ? _packNameController.text.trim()
        : _deriveInitialPackName();

    for (final c in active) {
      if (c.duplicateKind == DuplicateKind.exactContent &&
          c.resolution == ImportResolution.skip) {
        skippedCount++;
        final dupId = c.duplicateQuestionId ?? '';
        if (widget.targetMistakeBook && dupId.isNotEmpty) {
          skippedDuplicateIds.add(dupId);
        }
        continue;
      }

      final hash = c.contentHash.isNotEmpty
          ? c.contentHash
          : computeContentHash(type: c.type, stem: c.stem, options: c.options);
      final q = Question(
        id: 'q_${_uuid.v4()}',
        packId: effectivePackId,
        type: c.type,
        stem: c.stem.trim(),
        options: c.options,
        correctAnswers: normalizeAnswers(c.correctAnswers),
        explanation: c.explanation.trim(),
        moduleId: _resolveModuleId(c.moduleId),
        knowledgePoints: c.knowledgePoints,
        source: QuestionSource.imported,
        answerSource: c.answerSource,
        aiEnriched: c.aiEnriched,
        inBank: saveInBank,
        contentHash: hash,
        createdAt: now,
        updatedAt: now,
      );

      if (c.duplicateKind == DuplicateKind.exactContent &&
          c.resolution == ImportResolution.overwrite) {
        toOverwrite.add(q);
      } else {
        toInsert.add(q);
      }
    }

    final hasMistakeOnlySkips =
        widget.targetMistakeBook && skippedDuplicateIds.isNotEmpty;
    if (toInsert.isEmpty && toOverwrite.isEmpty && !hasMistakeOnlySkips) {
      _showSnack(
        widget.targetMistakeBook
            ? '没有可导入错题本的题目（已全部排除）'
            : '没有需要入库的题目（已全部跳过或排除）',
      );
      return;
    }

    setState(() => _isCommitting = true);
    try {
      final pack = (saveInBank && (toInsert.isNotEmpty || toOverwrite.isNotEmpty))
          ? QuestionPack(
              id: packId,
              name: packName,
              sourceType: widget.targetMistakeBook
                  ? (_isPasteInput ? 'mistake_paste' : 'mistake_import')
                  : (widget.initialPasteMode ? 'paste' : 'import'),
              createdAt: now,
            )
          : null;

      final result = await widget.controller.questionRepo.commitImportBatch(
        pack: pack,
        toInsert: toInsert,
        toOverwrite: toOverwrite,
        recordMistakes: widget.targetMistakeBook,
        extraMistakeQuestionIds: skippedDuplicateIds,
        now: now,
      );
      final overwrittenIds = result.overwrittenIds;

      final String summary;
      if (widget.targetMistakeBook) {
        final stats = result.mistakeStats ??
            (added: 0, reactivated: 0, alreadyActive: 0);
        final totalMistakes =
            stats.added + stats.reactivated + stats.alreadyActive;
        if (totalMistakes == 0) {
          summary = '未找到可导入错题本的已有题目（可能已被删除）';
        } else {
          final parts = <String>['已导入错题本'];
          if (stats.added > 0) parts.add('新增错题 ${stats.added} 道');
          if (stats.reactivated > 0) parts.add('重激活 ${stats.reactivated} 道');
          if (stats.alreadyActive > 0) {
            parts.add('更新活跃 ${stats.alreadyActive} 道');
          }
          if (saveInBank && toInsert.isNotEmpty) {
            parts.add('同步入库 ${toInsert.length} 道新题');
          }
          if (overwrittenIds.isNotEmpty) {
            parts.add('覆盖更新 ${overwrittenIds.length} 道');
          }
          summary = parts.join('，');
        }
      } else {
        final parts = <String>['已入库 ${toInsert.length} 道新题'];
        if (toOverwrite.isNotEmpty) {
          parts.add('覆盖更新 ${toOverwrite.length} 道');
        }
        if (skippedCount > 0) {
          parts.add('跳过重复 $skippedCount 道');
        }
        summary = parts.join('，');
      }

      await widget.controller.refreshDashboard();
      if (!mounted) return;

      _showSnack(summary);
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      _showSnack(widget.targetMistakeBook ? '导入错题本失败：$e' : '入库失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isCommitting = false);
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
    final title = switch (_stage) {
      _ImportStage.intake => _isResumeMode
          ? '继续未完成的导入'
          : (widget.targetMistakeBook
              ? (_isPasteInput ? '粘贴错题导入' : '导入错题')
              : (_isPasteInput ? '粘贴文字导入' : '导入题库')),
      _ImportStage.processing =>
        widget.targetMistakeBook ? '正在整理错题' : '正在整理题目',
      _ImportStage.preview =>
        widget.targetMistakeBook ? '错题导入预览' : '导入预览确认',
    };

    return PopScope(
      canPop: _stage != _ImportStage.processing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _stage == _ImportStage.processing) {
          _requestCancelProcessing();
        }
      },
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: switch (_stage) {
          _ImportStage.intake => _buildIntakeStage(context),
          _ImportStage.processing => _buildProcessingStage(context),
          _ImportStage.preview => _buildPreviewStage(context),
        },
        bottomNavigationBar: _stage == _ImportStage.preview
            ? _buildPreviewBottomBar(context)
            : null,
      ),
    );
  }

  Widget _buildIntakeStage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);
    final rawText = widget.initialRawText ?? '';
    final canSubmit = _isResumeMode ||
        _hasStructuredCandidates ||
        !_isPasteInput ||
        _pasteController.text.trim().isNotEmpty;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
      children: [
        if (_isResumeMode) ...[
          Card(
            color: semantics.warningContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: semantics.warning.withValues(alpha: 0.45)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.history_toggle_off, color: semantics.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '检测到未完成的 AI 分段导入任务',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: semantics.warning,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '来源：${widget.resumeJob!.sourceName}',
                    style: TextStyle(color: scheme.onSurface),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '已完成 ${widget.resumeJob!.completedChunks} / ${widget.resumeJob!.totalChunks} 段，已暂存 ${widget.resumeJob!.parsedItems.length} 道题目。',
                    style: TextStyle(fontSize: 13, color: scheme.onSurface),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ] else if (_hasStructuredCandidates) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.table_chart_outlined, color: scheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.initialSourceName ?? '结构化题库文件',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '已直接识别 ${widget.initialStructuredCandidates!.length} 道结构化选择题，支持离线查重直接入库，也可开启 AI 补充模块、知识点与解析。',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ] else if (!_isPasteInput) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.description_outlined, color: scheme.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.initialSourceName ?? '已选文档',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '已提取 ${rawText.length} 个字符',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (rawText.trim().isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        rawText.trim().length > 260
                            ? '${rawText.trim().substring(0, 260)}…'
                            : rawText.trim(),
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ] else ...[
          TextField(
            controller: _pasteController,
            minLines: 8,
            maxLines: 14,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: widget.targetMistakeBook
                  ? '粘贴错题文本（仅支持单选/多选）'
                  : '粘贴题目文本（仅支持单选/多选）',
              alignLabelWithHint: true,
              hintText:
                  '示例：\n1. 辩证唯物主义认为物质的唯一特性是（ ）。\nA. 运动\nB. 客观实在性\nC. 可知性\nD. 永恒性\n答案：B\n解析：客观实在性是物质的唯一特性。',
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              '当前 ${_pasteController.text.length} 字',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _packNameController,
          decoration: InputDecoration(
            labelText: '题包 / 导入批次名称',
            hintText: '例如：2026 肖1000题马原',
            helperText: widget.targetMistakeBook
                ? '仅在预览页开启“同时加入正式题库”时创建正式题包'
                : null,
          ),
        ),
        const SizedBox(height: 16),
        if (!_isResumeMode) ...[
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  value: _hasApiKey && _useAi,
                  onChanged: _hasApiKey
                      ? (v) => setState(() => _useAi = v)
                      : null,
                  title: const Text(
                    '启用 AI 智能分类与补全解析',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    _hasApiKey
                        ? '自动归类模块、提炼知识点、补全解析并推断缺失答案'
                        : '未配置 API Key，将使用本地规则离线解析（可在设置中配置后开启）',
                    style: TextStyle(
                      fontSize: 12,
                      color: _hasApiKey
                          ? scheme.onSurfaceVariant
                          : semantics.warning,
                    ),
                  ),
                ),
                if (!_hasStructuredCandidates) ...[
                  const Divider(),
                  SwitchListTile(
                    value: _hasApiKey && _useAi && _forceAiDirect,
                    onChanged: (_hasApiKey && _useAi)
                        ? (v) => setState(() => _forceAiDirect = v)
                        : null,
                    title: const Text(
                      '强制 AI 分段解析（适合杂乱排版）',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '跳过本地正则，按段调用 AI 直接提取单选/多选题，支持中断续传',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: semantics.cardBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '知识点仅从您导入的题目内容及已有题库中提炼复用，不引入任何外部考纲目录。',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: canSubmit ? () => _startOrganize() : null,
            icon: const Icon(Icons.auto_fix_high_outlined),
            label: const Text('开始整理'),
          ),
        ] else ...[
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _hasApiKey ? () => _startOrganize() : null,
            icon: const Icon(Icons.play_arrow_outlined),
            label: const Text('继续 AI 解析'),
          ),
          if (!_hasApiKey) ...[
            const SizedBox(height: 6),
            Text(
              '未配置 API Key，暂时无法继续 AI 解析；您仍可直接预览并导入已暂存题目。',
              style: TextStyle(fontSize: 12, color: semantics.warning),
            ),
          ],
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: widget.resumeJob!.parsedItems.isEmpty
                ? null
                : () => _startOrganize(previewOnlyResume: true),
            icon: const Icon(Icons.preview_outlined),
            label: Text('预览已暂存题目（${widget.resumeJob!.parsedItems.length} 道）'),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: _discardResumeJob,
            icon: Icon(Icons.delete_outline, color: scheme.error, size: 18),
            label: Text('放弃此任务', style: TextStyle(color: scheme.error)),
          ),
        ],
      ],
    );
  }

  Widget _buildProcessingStage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progressValue = _progressTotal > 0
        ? (_progressProcessed / _progressTotal).clamp(0.0, 1.0)
        : null;
    final countText = _usedAiDirectMode
        ? '已解析 $_progressProcessed / $_progressTotal 段'
        : '已整理 $_progressProcessed / $_progressTotal 题';

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_awesome, size: 42, color: scheme.primary),
                const SizedBox(height: 14),
                Text(
                  widget.targetMistakeBook ? '正在整理错题…' : '正在整理题目…',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  _progressTotal > 0 ? countText : '正在分析文本结构…',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: progressValue),
                const SizedBox(height: 10),
                Text(
                  _progressStage,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: _isCancelling ? null : _requestCancelProcessing,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: Text(_isCancelling ? '正在取消…' : '取消并保留已整理题目'),
                ),
                const SizedBox(height: 8),
                Text(
                  '处理期间已尝试保持屏幕常亮，避免任务中断',
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewStage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);

    final active = _candidates.where((c) => !c.excluded).toList();
    final singleCount =
        active.where((c) => c.type == QuestionType.single).length;
    final multiCount =
        active.where((c) => c.type == QuestionType.multiple).length;
    final exactDupCount = active
        .where((c) => c.duplicateKind == DuplicateKind.exactContent)
        .length;
    final blockedCount = active.where((c) => c.hasOptionError).length;
    final excludedCount = _candidates.length - active.length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 120),
      children: [
        if (_warningMessage != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: semantics.warningContainer,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: semantics.warning.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded,
                    size: 18, color: semantics.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _warningMessage!,
                    style: TextStyle(fontSize: 13, color: scheme.onSurface),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_resumableJobId != null) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              widget.targetMistakeBook
                  ? '提示：本次分段任务尚未全部完成，已自动保存断点。若稍后从题库页点击“继续未完成的导入”，将按普通题库模式入库（不会自动加入错题本），建议现在直接导入已整理题目。'
                  : '提示：本次分段任务尚未全部完成，已自动保存断点，可稍后在题库页点击“继续未完成的导入”。',
              style: TextStyle(
                fontSize: 12,
                color: widget.targetMistakeBook
                    ? semantics.warning
                    : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '整理结果汇总',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _SummaryBadge(
                      label: '单选 $singleCount 道',
                      bg: semantics.singleChoiceContainer,
                      fg: semantics.singleChoice,
                    ),
                    _SummaryBadge(
                      label: '多选 $multiCount 道',
                      bg: semantics.multipleChoiceContainer,
                      fg: semantics.multipleChoice,
                    ),
                    _SummaryBadge(
                      label: '精确重复 $exactDupCount 道',
                      bg: exactDupCount > 0
                          ? semantics.warningContainer
                          : scheme.surfaceContainerLow,
                      fg: exactDupCount > 0
                          ? semantics.warning
                          : scheme.onSurfaceVariant,
                    ),
                    _SummaryBadge(
                      label: '异常需处理 $blockedCount 道',
                      bg: blockedCount > 0
                          ? semantics.wrongContainer
                          : semantics.correctContainer,
                      fg: blockedCount > 0
                          ? semantics.wrong
                          : semantics.correct,
                    ),
                    if (excludedCount > 0)
                      _SummaryBadge(
                        label: '已排除 $excludedCount 道',
                        bg: scheme.surfaceContainerHigh,
                        fg: scheme.onSurfaceVariant,
                      ),
                  ],
                ),
                if (exactDupCount > 0) ...[
                  const SizedBox(height: 14),
                  Text(
                    '精确重复题全局处理策略：',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('跳过重复'),
                        selected:
                            _globalDuplicatePolicy == ImportResolution.skip,
                        onSelected: (_) =>
                            _applyGlobalDuplicatePolicy(ImportResolution.skip),
                      ),
                      ChoiceChip(
                        label: const Text('覆盖更新已有题'),
                        selected: _globalDuplicatePolicy ==
                            ImportResolution.overwrite,
                        onSelected: (_) => _applyGlobalDuplicatePolicy(
                          ImportResolution.overwrite,
                        ),
                      ),
                      ChoiceChip(
                        label: const Text('仍作为新题导入'),
                        selected:
                            _globalDuplicatePolicy == ImportResolution.keepBoth,
                        onSelected: (_) => _applyGlobalDuplicatePolicy(
                          ImportResolution.keepBoth,
                        ),
                      ),
                    ],
                  ),
                  if (widget.targetMistakeBook) ...[
                    const SizedBox(height: 8),
                    Text(
                      '提示：错题本模式下，即使选择“跳过重复”，对应已有题仍会自动加入或重新激活至错题本。',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (widget.targetMistakeBook) ...[
          Card(
            child: SwitchListTile(
              value: _alsoAddToBank,
              onChanged: _isCommitting
                  ? null
                  : (v) => setState(() => _alsoAddToBank = v),
              title: const Text(
                '同时加入正式题库',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                '关闭时仅保存在错题本，不影响正式题库总数，可在错题详情页随时一键转入正式题库；开启时仅对新增与覆盖更新的题目生效（跳过重复不改变原题库归属）。',
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_candidates.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    Icons.search_off_outlined,
                    size: 40,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '未能提取到有效选择题',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '请返回检查文本格式，或在设置中配置 API Key 后开启“强制 AI 分段解析”。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () =>
                        setState(() => _stage = _ImportStage.intake),
                    child: const Text('返回修改'),
                  ),
                ],
              ),
            ),
          )
        else
          for (var i = 0; i < _candidates.length; i++) ...[
            _CandidatePreviewCard(
              index: i,
              candidate: _candidates[i],
              moduleName:
                  widget.controller.moduleNameFor(_candidates[i].moduleId),
              targetMistakeBook: widget.targetMistakeBook,
              onEdit: () => _editCandidate(i),
              onToggleExclude: () => _toggleCandidateExcluded(i),
              onResolutionChanged: (r) => _setCandidateResolution(i, r),
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _buildPreviewBottomBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);

    final active = _candidates.where((c) => !c.excluded).toList();
    final blockedCount = active.where((c) => c.hasOptionError).length;
    final int actionCount;
    if (widget.targetMistakeBook) {
      var newCount = 0;
      final uniqueTargetDupIds = <String>{};
      for (final c in active) {
        final isExactDup = c.duplicateKind == DuplicateKind.exactContent;
        final dupId = c.duplicateQuestionId ?? '';
        if (isExactDup &&
            (c.resolution == ImportResolution.skip ||
                c.resolution == ImportResolution.overwrite)) {
          if (dupId.isNotEmpty) {
            uniqueTargetDupIds.add(dupId);
          } else if (c.resolution == ImportResolution.overwrite) {
            newCount++;
          }
        } else {
          newCount++;
        }
      }
      actionCount = newCount + uniqueTargetDupIds.length;
    } else {
      actionCount = active
          .where(
            (c) => !(c.duplicateKind == DuplicateKind.exactContent &&
                c.resolution == ImportResolution.skip),
          )
          .length;
    }

    final canCommit = !_isCommitting && blockedCount == 0 && actionCount > 0;

    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        decoration: BoxDecoration(
          color: Theme.of(context).cardTheme.color ?? scheme.surface,
          border: Border(top: BorderSide(color: semantics.cardBorder)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (blockedCount > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '存在 $blockedCount 道选项少于 2 个的异常题目，请先点击“编辑”修复或“排除”后再导入。',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: scheme.error,
                  ),
                ),
              )
            else if (actionCount == 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  widget.targetMistakeBook
                      ? '当前没有可导入错题本的题目（已全部排除）。'
                      : '当前没有可入库的题目（已全部跳过或排除）。',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            FilledButton.icon(
              onPressed: canCommit ? _confirmImport : null,
              icon: _isCommitting
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  : const Icon(Icons.check_circle_outline),
              label: Text(
                widget.targetMistakeBook
                    ? '确认导入错题本（$actionCount 道）'
                    : '确认入库（$actionCount 道）',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryBadge extends StatelessWidget {
  const _SummaryBadge({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _CandidatePreviewCard extends StatelessWidget {
  const _CandidatePreviewCard({
    required this.index,
    required this.candidate,
    required this.moduleName,
    this.targetMistakeBook = false,
    required this.onEdit,
    required this.onToggleExclude,
    required this.onResolutionChanged,
  });

  final int index;
  final ParsedCandidateQuestion candidate;
  final String moduleName;
  final bool targetMistakeBook;
  final VoidCallback onEdit;
  final VoidCallback onToggleExclude;
  final ValueChanged<ImportResolution> onResolutionChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);
    final isBlocked = !candidate.excluded && candidate.hasOptionError;
    final isExactDup = !candidate.excluded &&
        candidate.duplicateKind == DuplicateKind.exactContent;
    final isStemOnly = !candidate.excluded &&
        candidate.duplicateKind == DuplicateKind.stemOnly;

    final cardColor = candidate.excluded
        ? scheme.surfaceContainerLow
        : (isBlocked
            ? semantics.wrongContainer.withValues(alpha: 0.45)
            : Theme.of(context).cardTheme.color);
    final borderColor = isBlocked
        ? scheme.error
        : (isExactDup
            ? semantics.warning.withValues(alpha: 0.55)
            : semantics.cardBorder);

    return Card(
      color: cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor, width: isBlocked ? 1.5 : 1),
      ),
      child: Opacity(
        opacity: candidate.excluded ? 0.68 : 1.0,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '#${index + 1}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  _SummaryBadge(
                    label: candidate.type == QuestionType.multiple ? '多选' : '单选',
                    bg: candidate.type == QuestionType.multiple
                        ? semantics.multipleChoiceContainer
                        : semantics.singleChoiceContainer,
                    fg: candidate.type == QuestionType.multiple
                        ? semantics.multipleChoice
                        : semantics.singleChoice,
                  ),
                  _SummaryBadge(
                    label: moduleName,
                    bg: scheme.surfaceContainerHigh,
                    fg: scheme.onSurfaceVariant,
                  ),
                  if (candidate.excluded)
                    _SummaryBadge(
                      label: '已排除',
                      bg: scheme.surfaceContainerHighest,
                      fg: scheme.onSurfaceVariant,
                    ),
                  if (isBlocked)
                    _SummaryBadge(
                      label: '选项少于 2 个',
                      bg: scheme.error,
                      fg: scheme.onError,
                    ),
                  if (isExactDup)
                    _SummaryBadge(
                      label: '精确重复',
                      bg: semantics.warning,
                      fg: semantics.onWarning,
                    ),
                  if (isStemOnly)
                    _SummaryBadge(
                      label: '仅题干相似（选项不同）',
                      bg: semantics.warningContainer,
                      fg: semantics.warning,
                    ),
                  if (!candidate.excluded && candidate.isMissingAnswer)
                    _SummaryBadge(
                      label: '缺答案',
                      bg: semantics.wrongContainer,
                      fg: semantics.wrong,
                    ),
                  if (!candidate.excluded &&
                      candidate.answerSource == AnswerSource.aiInferred)
                    _SummaryBadge(
                      label: 'AI推断答案',
                      bg: semantics.warningContainer,
                      fg: semantics.warning,
                    ),
                  if (!candidate.excluded && !candidate.aiEnriched)
                    _SummaryBadge(
                      label: '未AI整理',
                      bg: scheme.surfaceContainerHigh,
                      fg: scheme.onSurfaceVariant,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                candidate.stem.isEmpty ? '（空题干）' : candidate.stem,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                  height: 1.45,
                ),
              ),
              if (candidate.options.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final opt in candidate.options)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      '${opt.key}. ${opt.text}',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                  ),
              ],
              if (isBlocked) ...[
                const SizedBox(height: 6),
                Text(
                  targetMistakeBook
                      ? '该题仅解析到 ${candidate.options.length} 个选项，无法直接导入错题本，请编辑补充至少 2 个选项或排除。'
                      : '该题仅解析到 ${candidate.options.length} 个选项，无法直接入库，请编辑补充至少 2 个选项或排除。',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                children: [
                  Text(
                    candidate.correctAnswers.isEmpty
                        ? '答案：缺失'
                        : '答案：${candidate.correctAnswers.join()}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: candidate.correctAnswers.isEmpty
                          ? semantics.wrong
                          : semantics.correct,
                    ),
                  ),
                  if (candidate.knowledgePoints.isNotEmpty)
                    Text(
                      '知识点：${candidate.knowledgePoints.join('、')}',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              if (candidate.explanation.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '解析：${candidate.explanation.trim()}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (isExactDup) ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<ImportResolution>(
                  key: ValueKey(
                    '${candidate.localId}_${candidate.resolution.storageValue}',
                  ),
                  initialValue: candidate.resolution,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: '重复题处理方式',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: ImportResolution.skip,
                      child: Text('跳过重复'),
                    ),
                    DropdownMenuItem(
                      value: ImportResolution.overwrite,
                      child: Text('覆盖更新已有题'),
                    ),
                    DropdownMenuItem(
                      value: ImportResolution.keepBoth,
                      child: Text('仍作为新题导入'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      onResolutionChanged(value);
                    }
                  },
                ),
              ],
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: onEdit,
                    icon: const Icon(Icons.edit_outlined, size: 17),
                    label: const Text('编辑'),
                  ),
                  const SizedBox(width: 4),
                  TextButton.icon(
                    onPressed: onToggleExclude,
                    icon: Icon(
                      candidate.excluded
                          ? Icons.restore_outlined
                          : Icons.block_outlined,
                      size: 17,
                      color: candidate.excluded
                          ? semantics.correct
                          : scheme.error,
                    ),
                    label: Text(
                      candidate.excluded ? '恢复' : '排除',
                      style: TextStyle(
                        color: candidate.excluded
                            ? semantics.correct
                            : scheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
