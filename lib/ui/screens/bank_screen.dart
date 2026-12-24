import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/database_helper.dart';
import '../../models/import_job.dart';
import '../../models/module.dart';
import '../../models/question.dart';
import '../../services/ai_import_organizer.dart';
import '../../services/text_extractor.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import 'import_flow_screen.dart';
import 'question_edit_screen.dart';

/// Question bank management screen supporting file/paste import, resumable
/// Mode 2 import jobs, custom module management, multi-dimensional filters,
/// batch pack deletion, AI enrichment, and question editing.
class BankScreen extends StatefulWidget {
  const BankScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<BankScreen> createState() => _BankScreenState();
}

class _BankScreenState extends State<BankScreen> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  List<Question> _questions = const [];
  bool _isLoadingList = true;
  bool _isPickingFile = false;

  String? _selectedModuleId;
  QuestionType? _selectedType;
  QuestionSource? _selectedSource;
  String _selectedStatus = '';
  String? _selectedKnowledgePoint;
  String _searchQuery = '';

  int _lastBankCount = -1;
  int _lastPackCount = -1;
  int _lastModuleCount = -1;
  int _querySeq = 0;

  @override
  void initState() {
    super.initState();
    _syncSnapshotCounters();
    widget.controller.addListener(_onControllerChanged);
    _loadQuestions();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _syncSnapshotCounters() {
    _lastBankCount = widget.controller.formalBankCount;
    _lastPackCount = widget.controller.packs.length;
    _lastModuleCount = widget.controller.modules.length;
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final ctrl = widget.controller;
    final changed = ctrl.formalBankCount != _lastBankCount ||
        ctrl.packs.length != _lastPackCount ||
        ctrl.modules.length != _lastModuleCount;

    if (_selectedModuleId != null &&
        !ctrl.modules.any((m) => m.id == _selectedModuleId)) {
      _selectedModuleId = null;
    }
    if (_selectedKnowledgePoint != null &&
        !ctrl.importedKnowledgePoints.contains(_selectedKnowledgePoint)) {
      _selectedKnowledgePoint = null;
    }

    if (changed) {
      _syncSnapshotCounters();
      _loadQuestions();
    } else {
      setState(() {});
    }
  }

  bool get _hasActiveFilters =>
      _selectedModuleId != null ||
      _selectedType != null ||
      _selectedSource != null ||
      _selectedStatus.isNotEmpty ||
      _selectedKnowledgePoint != null ||
      _searchQuery.isNotEmpty;

  Future<void> _loadQuestions() async {
    final seq = ++_querySeq;
    if (mounted) {
      setState(() => _isLoadingList = true);
    }
    try {
      final results = await widget.controller.questionRepo.queryQuestions(
        inBankOnly: true,
        moduleId: _selectedModuleId,
        type: _selectedType,
        source: _selectedSource,
        statusFilter: _selectedStatus.isEmpty ? null : _selectedStatus,
        knowledgePoint: _selectedKnowledgePoint,
        searchQuery: _searchQuery.isEmpty ? null : _searchQuery,
      );
      if (!mounted || seq != _querySeq) return;
      setState(() {
        _questions = results;
        _isLoadingList = false;
      });
    } catch (e) {
      if (!mounted || seq != _querySeq) return;
      setState(() => _isLoadingList = false);
      _showSnack('加载题库失败：$e');
    }
  }

  Future<void> _refreshAll() async {
    await widget.controller.refreshDashboard();
    await _loadQuestions();
  }

  void _resetFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _selectedModuleId = null;
      _selectedType = null;
      _selectedSource = null;
      _selectedStatus = '';
      _selectedKnowledgePoint = null;
      _searchQuery = '';
    });
    _loadQuestions();
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() {
        _searchQuery = value.trim();
      });
      _loadQuestions();
    });
  }

  Future<void> _openPasteImport() async {
    final imported = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ImportFlowScreen(
          controller: widget.controller,
          initialPasteMode: true,
        ),
      ),
    );
    if (mounted && (imported == true || widget.controller.activeImportJob != null)) {
      await _refreshAll();
    } else if (mounted) {
      await _loadQuestions();
    }
  }

  Future<void> _openResumeImport(ImportJob job) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ImportFlowScreen(
          controller: widget.controller,
          resumeJob: job,
        ),
      ),
    );
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _pickAndImportFile() async {
    if (_isPickingFile) return;
    setState(() => _isPickingFile = true);
    File? tempPdfFile;
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['txt', 'md', 'docx', 'pdf', 'csv', 'json'],
        dialogTitle: '选择题库文件',
      );
      if (picked == null || !mounted) return;

      final fileName = picked.name;
      final ext = (picked.extension ?? p.extension(fileName).replaceFirst('.', ''))
          .toLowerCase();

      if (ext == 'doc') {
        _showSnack('暂不支持旧版 .doc 格式，请先另存为 .docx、.pdf 或 .txt 后再导入。');
        return;
      }

      String rawText = '';
      List<ParsedCandidateQuestion>? structured;

      if (ext == 'pdf') {
        String? pdfPath = picked.path;
        final needsTempPdfCopy = pdfPath == null ||
            pdfPath.isEmpty ||
            pdfPath.toLowerCase().startsWith('content://') ||
            p.extension(pdfPath).toLowerCase() != '.pdf';
        if (needsTempPdfCopy) {
          final bytes = await picked.readAsBytes();
          final tempDir = await getTemporaryDirectory();
          tempPdfFile = File(
            p.join(
              tempDir.path,
              'import_${DateTime.now().microsecondsSinceEpoch}.pdf',
            ),
          );
          await tempPdfFile.writeAsBytes(bytes, flush: true);
          pdfPath = tempPdfFile.path;
        }
        rawText = await widget.controller.textExtractor
            .extractFromFilePath(pdfPath);
      } else {
        final bytes = await picked.readAsBytes();
        if (ext == 'csv' || ext == 'json') {
          structured = widget.controller.textExtractor.tryExtractStructuredRows(
            fileName: fileName,
            bytes: bytes,
          );
        }
        rawText = await widget.controller.textExtractor.extractFromBytes(
          fileName: fileName,
          bytes: bytes,
        );
      }

      if (!mounted) return;
      if ((structured == null || structured.isEmpty) && rawText.trim().isEmpty) {
        _showSnack('文件内容为空，未提取到可导入文本。');
        return;
      }

      await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => ImportFlowScreen(
            controller: widget.controller,
            initialSourceName: fileName,
            initialRawText: rawText,
            initialStructuredCandidates:
                (structured != null && structured.isNotEmpty)
                    ? structured
                    : null,
          ),
        ),
      );
      if (mounted) {
        await _refreshAll();
      }
    } on ScannedPdfNotSupportedException catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('暂不支持扫描版 PDF'),
          content: Text(e.message),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } on UnsupportedError catch (e) {
      if (!mounted) return;
      _showSnack(e.message ?? '不支持该文件格式');
    } on FormatException catch (e) {
      if (!mounted) return;
      _showSnack(e.message);
    } on PlatformException catch (e) {
      if (!mounted) return;
      _showSnack(e.message ?? '文件读取失败，请重试');
    } on MissingPluginException {
      if (!mounted) return;
      _showSnack('当前环境不支持读取该文件类型，请使用粘贴文字或文本文件导入。');
    } catch (e) {
      if (!mounted) return;
      _showSnack('文件导入失败：$e');
    } finally {
      if (tempPdfFile != null) {
        try {
          if (await tempPdfFile.exists()) {
            await tempPdfFile.delete();
          }
        } catch (_) {
          // Ignore temp cleanup failures.
        }
      }
      if (mounted) {
        setState(() => _isPickingFile = false);
      }
    }
  }

  Future<void> _openQuestionEditor(Question q) async {
    await Navigator.of(context).push<Question>(
      MaterialPageRoute<Question>(
        builder: (_) => QuestionEditScreen(
          controller: widget.controller,
          question: q,
        ),
      ),
    );
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _openModuleManager() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ModuleManagerSheet(
        controller: widget.controller,
        onChanged: () {
          if (mounted) {
            _refreshAll();
          }
        },
      ),
    );
  }

  Future<void> _openPackManager() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PackManagerSheet(
        controller: widget.controller,
        onChanged: () {
          if (mounted) {
            _refreshAll();
          }
        },
      ),
    );
  }

  Future<void> _runBatchAiEnrich() async {
    final settings = widget.controller.settings;
    if (!settings.hasApiKey) {
      _showSnack('请先在“设置”中配置 API Key 后再使用 AI 补全。');
      return;
    }

    final allQuestions = await widget.controller.questionRepo.queryQuestions(
      inBankOnly: true,
    );
    final targets = allQuestions
        .where(
          (q) =>
              !q.aiEnriched ||
              q.correctAnswers.isEmpty ||
              q.answerSource == AnswerSource.missing,
        )
        .toList();

    if (!mounted) return;
    if (targets.isEmpty) {
      _showSnack('当前题库所有题目均已完成 AI 整理且答案完整。');
      return;
    }

    final token = ImportCancellationToken();
    final progressNotifier = ValueNotifier<ImportProgress>(
      ImportProgress(
        processed: 0,
        total: targets.length,
        stage: '准备整理 ${targets.length} 道题目…',
        usedAiDirectMode: false,
      ),
    );
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    final dialogRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      themes: InheritedTheme.capture(from: context, to: rootNavigator.context),
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: ValueListenableBuilder<ImportProgress>(
          valueListenable: progressNotifier,
          builder: (_, progress, _) {
            final value = progress.total > 0
                ? (progress.processed / progress.total).clamp(0.0, 1.0)
                : null;
            return AlertDialog(
              title: const Text('AI 补全未整理/缺答案题'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('已整理 ${progress.processed} / ${progress.total} 题'),
                  const SizedBox(height: 10),
                  LinearProgressIndicator(value: value),
                  const SizedBox(height: 8),
                  Text(
                    progress.stage,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => token.cancel(),
                  child: const Text('取消'),
                ),
              ],
            );
          },
        ),
      ),
    );
    var dialogOpen = true;
    var notifierDisposed = false;

    final dialogFuture = rootNavigator.push<void>(dialogRoute).whenComplete(() {
      dialogOpen = false;
    });
    unawaited(
      dialogRoute.completed.whenComplete(() {
        if (!notifierDisposed) {
          notifierDisposed = true;
          progressNotifier.dispose();
        }
      }),
    );

    ({int enriched, int failed})? result;
    Object? enrichError;
    try {
      result = await widget.controller.aiImportOrganizer.enrichExistingQuestions(
        questions: targets,
        settings: settings,
        cancelToken: token,
        onProgress: (p) {
          if (!notifierDisposed) {
            progressNotifier.value = p;
          }
        },
      );
    } catch (e) {
      enrichError = e;
    } finally {
      if (dialogOpen && rootNavigator.mounted && dialogRoute.isActive) {
        if (dialogRoute.isCurrent) {
          rootNavigator.pop();
        } else {
          rootNavigator.removeRoute(dialogRoute);
        }
        await dialogFuture;
      }
    }

    if (!mounted) return;
    if (enrichError != null) {
      _showSnack('AI 补全失败：$enrichError');
      return;
    }
    await _refreshAll();
    if (!mounted) return;
    final cancelNote = token.isCancelled ? '（已取消）' : '';
    final summary = result!;
    _showSnack(
      'AI 补全完成$cancelNote：成功 ${summary.enriched} 道，失败 ${summary.failed} 道',
    );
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
        final scheme = Theme.of(context).colorScheme;
        final semantics = QuizSemanticColors.of(context);
        final activeJob = ctrl.activeImportJob;
        final kpItems = ctrl.importedKnowledgePoints;
        final safeKpValue = (_selectedKnowledgePoint != null &&
                kpItems.contains(_selectedKnowledgePoint))
            ? _selectedKnowledgePoint
            : null;

        return Scaffold(
          appBar: AppBar(
            title: const Text('题库管理'),
            actions: [
              PopupMenuButton<_BankBatchAction>(
                tooltip: '批量操作',
                icon: const Icon(Icons.more_vert),
                onSelected: (action) {
                  switch (action) {
                    case _BankBatchAction.managePacks:
                      _openPackManager();
                    case _BankBatchAction.aiEnrich:
                      _runBatchAiEnrich();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: _BankBatchAction.managePacks,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.inventory_2_outlined),
                      title: Text('管理导入批次'),
                    ),
                  ),
                  PopupMenuItem(
                    value: _BankBatchAction.aiEnrich,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.auto_awesome_outlined),
                      title: Text('AI 补全未整理/缺答案题'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _refreshAll,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverList.list(
                    children: [
                      // Top import action buttons
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed:
                                  _isPickingFile ? null : _pickAndImportFile,
                              icon: _isPickingFile
                                  ? SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    )
                                  : const Icon(Icons.upload_file_outlined),
                              label: const Text('导入文件'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _openPasteImport,
                              icon: const Icon(Icons.content_paste_outlined),
                              label: const Text('粘贴文字'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '支持 .txt / .md / .docx / 文字版 .pdf / .csv / .json（不支持扫描版 PDF / OCR）',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (activeJob != null) ...[
                        const SizedBox(height: 12),
                        _ResumableImportBanner(
                          job: activeJob,
                          onResume: () => _openResumeImport(activeJob),
                        ),
                      ],
                      const SizedBox(height: 12),
                      // Horizontal module filter chips + manager trigger
                      SizedBox(
                        height: 42,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                label: const Text('全部'),
                                selected: _selectedModuleId == null,
                                onSelected: (_) {
                                  setState(() => _selectedModuleId = null);
                                  _loadQuestions();
                                },
                              ),
                            ),
                            for (final module in ctrl.modules)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: FilterChip(
                                  label: Text(module.name),
                                  selected: _selectedModuleId == module.id,
                                  onSelected: (_) {
                                    setState(() {
                                      _selectedModuleId =
                                          _selectedModuleId == module.id
                                              ? null
                                              : module.id;
                                    });
                                    _loadQuestions();
                                  },
                                ),
                              ),
                            ActionChip(
                              avatar: const Icon(Icons.tune, size: 16),
                              label: const Text('管理模块'),
                              onPressed: _openModuleManager,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      // Keyword search
                      TextField(
                        controller: _searchController,
                        onChanged: _onSearchChanged,
                        decoration: InputDecoration(
                          hintText: '搜索题干、选项、解析或知识点',
                          prefixIcon: const Icon(Icons.search, size: 20),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          suffixIcon: _searchController.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: '清空搜索',
                                  icon: const Icon(Icons.clear, size: 18),
                                  onPressed: () {
                                    _searchDebounce?.cancel();
                                    _searchController.clear();
                                    setState(() => _searchQuery = '');
                                    _loadQuestions();
                                  },
                                ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      // Type / Source / Status compact filter dropdowns
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<QuestionType?>(
                              key: ValueKey('type_${_selectedType?.name}'),
                              initialValue: _selectedType,
                              isDense: true,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: '题型',
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                              ),
                              items: const [
                                DropdownMenuItem(value: null, child: Text('全部')),
                                DropdownMenuItem(
                                  value: QuestionType.single,
                                  child: Text('单选'),
                                ),
                                DropdownMenuItem(
                                  value: QuestionType.multiple,
                                  child: Text('多选'),
                                ),
                              ],
                              onChanged: (v) {
                                setState(() => _selectedType = v);
                                _loadQuestions();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<QuestionSource?>(
                              key: ValueKey('src_${_selectedSource?.name}'),
                              initialValue: _selectedSource,
                              isDense: true,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: '来源',
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                              ),
                              items: const [
                                DropdownMenuItem(value: null, child: Text('全部')),
                                DropdownMenuItem(
                                  value: QuestionSource.imported,
                                  child: Text('导入'),
                                ),
                                DropdownMenuItem(
                                  value: QuestionSource.aiGenerated,
                                  child: Text('AI生成'),
                                ),
                                DropdownMenuItem(
                                  value: QuestionSource.builtin,
                                  child: Text('示例'),
                                ),
                              ],
                              onChanged: (v) {
                                setState(() => _selectedSource = v);
                                _loadQuestions();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              key: ValueKey('status_$_selectedStatus'),
                              initialValue: _selectedStatus,
                              isDense: true,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: '状态',
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: '',
                                  child: Text(
                                    '全部',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                DropdownMenuItem(
                                  value: 'un_enriched',
                                  child: Text(
                                    '未AI整理',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                DropdownMenuItem(
                                  value: 'ai_inferred',
                                  child: Text(
                                    '待复核答案',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                DropdownMenuItem(
                                  value: 'missing',
                                  child: Text(
                                    '缺答案',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              onChanged: (v) {
                                setState(() => _selectedStatus = v ?? '');
                                _loadQuestions();
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // Knowledge-point dropdown populated strictly from user's imported bank
                      DropdownButtonFormField<String?>(
                        key: ValueKey('kp_$safeKpValue'),
                        initialValue: safeKpValue,
                        isDense: true,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: '知识点筛选（仅来自已导入题库）',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          helperText: kpItems.isEmpty
                              ? '导入题库并提取知识点后，此处将自动显示可选标签'
                              : null,
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('全部知识点'),
                          ),
                          for (final kp in kpItems)
                            DropdownMenuItem<String?>(
                              value: kp,
                              child: Text(kp, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: kpItems.isEmpty
                            ? null
                            : (v) {
                                setState(() => _selectedKnowledgePoint = v);
                                _loadQuestions();
                              },
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '共 ${_questions.length} 道题目（正式题库总计 ${ctrl.formalBankCount} 道）',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (_hasActiveFilters)
                            TextButton(
                              onPressed: _resetFilters,
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                              ),
                              child: const Text('重置筛选'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                    ],
                  ),
                ),
                if (_isLoadingList)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.hourglass_top_outlined,
                              size: 36,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '正在加载题库…',
                              style: TextStyle(
                                fontSize: 14,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (_questions.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.library_books_outlined,
                              size: 46,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              _hasActiveFilters ? '没有符合筛选条件的题目' : '题库暂时为空',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _hasActiveFilters
                                  ? '可尝试调整筛选条件或重置筛选。'
                                  : '点击上方“导入文件”或“粘贴文字”添加您的政治选择题题库。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            if (_hasActiveFilters) ...[
                              const SizedBox(height: 12),
                              OutlinedButton(
                                onPressed: _resetFilters,
                                child: const Text('重置筛选'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                    sliver: SliverList.separated(
                      itemCount: _questions.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final q = _questions[index];
                        return _QuestionListCard(
                          question: q,
                          moduleName: ctrl.moduleNameFor(q.moduleId),
                          semantics: semantics,
                          onTap: () => _openQuestionEditor(q),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _BankBatchAction { managePacks, aiEnrich }

class _ResumableImportBanner extends StatelessWidget {
  const _ResumableImportBanner({
    required this.job,
    required this.onResume,
  });

  final ImportJob job;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantics = QuizSemanticColors.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: semantics.warningContainer,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: semantics.warning.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.history_toggle_off, color: semantics.warning),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '继续未完成的导入',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: semantics.warning,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${job.sourceName} · ${job.completedChunks}/${job.totalChunks} 段 · 已解析 ${job.parsedItems.length} 题',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.onSurface),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: semantics.warning,
              foregroundColor: semantics.onWarning,
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: onResume,
            child: const Text('继续'),
          ),
        ],
      ),
    );
  }
}

class _QuestionListCard extends StatelessWidget {
  const _QuestionListCard({
    required this.question,
    required this.moduleName,
    required this.semantics,
    required this.onTap,
  });

  final Question question;
  final String moduleName;
  final QuizSemanticColors semantics;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isMissingAnswer = question.correctAnswers.isEmpty ||
        question.answerSource == AnswerSource.missing;
    final isInferred = question.answerSource == AnswerSource.aiInferred;

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _MiniTag(
                    label: question.type == QuestionType.multiple ? '多选' : '单选',
                    bg: question.type == QuestionType.multiple
                        ? semantics.multipleChoiceContainer
                        : semantics.singleChoiceContainer,
                    fg: question.type == QuestionType.multiple
                        ? semantics.multipleChoice
                        : semantics.singleChoice,
                  ),
                  _MiniTag(
                    label: moduleName,
                    bg: scheme.surfaceContainerHigh,
                    fg: scheme.onSurfaceVariant,
                  ),
                  _MiniTag(
                    label: question.source.label,
                    bg: scheme.surfaceContainerLow,
                    fg: scheme.onSurfaceVariant,
                  ),
                  if (isInferred)
                    _MiniTag(
                      label: 'AI推断待复核',
                      bg: semantics.warningContainer,
                      fg: semantics.warning,
                    ),
                  if (isMissingAnswer)
                    _MiniTag(
                      label: '缺答案',
                      bg: semantics.wrongContainer,
                      fg: semantics.wrong,
                    ),
                  if (!question.aiEnriched)
                    _MiniTag(
                      label: '未AI整理',
                      bg: scheme.surfaceContainerHigh,
                      fg: scheme.onSurfaceVariant,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                question.stem,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    '${question.options.length} 项',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    isMissingAnswer
                        ? '答案：未设置'
                        : '答案：${question.correctAnswers.join()}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: isMissingAnswer
                          ? semantics.wrong
                          : semantics.correct,
                    ),
                  ),
                  if (question.knowledgePoints.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        question.knowledgePoints.take(3).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _ModuleManagerSheet extends StatefulWidget {
  const _ModuleManagerSheet({
    required this.controller,
    required this.onChanged,
  });

  final AppController controller;
  final VoidCallback onChanged;

  @override
  State<_ModuleManagerSheet> createState() => _ModuleManagerSheetState();
}

class _ModuleManagerSheetState extends State<_ModuleManagerSheet> {
  final TextEditingController _addController = TextEditingController();
  String? _errorText;
  bool _isBusy = false;

  @override
  void dispose() {
    _addController.dispose();
    super.dispose();
  }

  bool _isFallback(PoliticsModule m) =>
      m.id == DatabaseHelper.fallbackModuleId ||
      m.name == DatabaseHelper.fallbackModuleName;

  Future<void> _addModule() async {
    final name = _addController.text.trim();
    if (name.isEmpty) {
      setState(() => _errorText = '请输入模块名称');
      return;
    }
    setState(() {
      _isBusy = true;
      _errorText = null;
    });
    try {
      await widget.controller.questionRepo.addModule(name);
      _addController.clear();
      await widget.controller.refreshDashboard();
      widget.onChanged();
      if (mounted) setState(() {});
    } on ArgumentError catch (e) {
      if (mounted) setState(() => _errorText = e.message?.toString() ?? '添加失败');
    } catch (e) {
      if (mounted) setState(() => _errorText = '添加失败：$e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _renameModule(PoliticsModule module) async {
    final newName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameModuleDialog(initialName: module.name),
    );
    if (newName == null || newName == module.name || !mounted) return;

    setState(() {
      _isBusy = true;
      _errorText = null;
    });
    try {
      await widget.controller.questionRepo.renameModule(module.id, newName);
      await widget.controller.refreshDashboard();
      widget.onChanged();
      if (mounted) setState(() {});
    } on ArgumentError catch (e) {
      if (mounted) setState(() => _errorText = e.message?.toString() ?? '重命名失败');
    } catch (e) {
      if (mounted) setState(() => _errorText = '重命名失败：$e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _deleteModule(PoliticsModule module) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除模块“${module.name}”'),
        content: const Text('删除后，该模块下的全部题目将自动归入“其他/未分类”。确定删除吗？'),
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

    setState(() {
      _isBusy = true;
      _errorText = null;
    });
    try {
      await widget.controller.questionRepo.deleteModule(module.id);
      await widget.controller.refreshDashboard();
      widget.onChanged();
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _errorText = '删除失败：$e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final modules = widget.controller.modules;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.65,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '管理科目模块',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _addController,
                      onSubmitted: (_) => _addModule(),
                      decoration: InputDecoration(
                        hintText: '新增自定义模块名称',
                        errorText: _errorText,
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _isBusy ? null : _addModule,
                    child: const Text('添加'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListView.separated(
                  itemCount: modules.length,
                  separatorBuilder: (_, _) => const Divider(),
                  itemBuilder: (_, index) {
                    final m = modules[index];
                    final protectedFallback = _isFallback(m);
                    final canEdit = !protectedFallback && !m.isBuiltin;

                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        m.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: protectedFallback
                          ? Text(
                              '系统兜底模块，不可重命名或删除',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          : (m.isBuiltin
                              ? Text(
                                  '内置模块',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                )
                              : null),
                      trailing: canEdit
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: '重命名',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed:
                                      _isBusy ? null : () => _renameModule(m),
                                ),
                                IconButton(
                                  tooltip: '删除',
                                  icon: Icon(
                                    Icons.delete_outline,
                                    color: scheme.error,
                                  ),
                                  onPressed:
                                      _isBusy ? null : () => _deleteModule(m),
                                ),
                              ],
                            )
                          : Icon(
                              Icons.lock_outline,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RenameModuleDialog extends StatefulWidget {
  const _RenameModuleDialog({required this.initialName});

  final String initialName;

  @override
  State<_RenameModuleDialog> createState() => _RenameModuleDialogState();
}

class _RenameModuleDialogState extends State<_RenameModuleDialog> {
  late final TextEditingController _nameController;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _nameController.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = '模块名称不能为空');
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名模块'),
      content: TextField(
        controller: _nameController,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: '模块名称',
          errorText: _errorText,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _PackManagerSheet extends StatefulWidget {
  const _PackManagerSheet({
    required this.controller,
    required this.onChanged,
  });

  final AppController controller;
  final VoidCallback onChanged;

  @override
  State<_PackManagerSheet> createState() => _PackManagerSheetState();
}

class _PackManagerSheetState extends State<_PackManagerSheet> {
  Map<String, int> _packQuestionCounts = const {};
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadCounts();
  }

  Future<void> _loadCounts() async {
    final counts = <String, int>{};
    for (final pack in widget.controller.packs) {
      final qs = await widget.controller.questionRepo.queryQuestions(
        inBankOnly: false,
        packId: pack.id,
      );
      counts[pack.id] = qs.length;
    }
    if (!mounted) return;
    setState(() {
      _packQuestionCounts = counts;
      _isLoading = false;
    });
  }

  Future<void> _deletePack(QuestionPack pack) async {
    final linkedMistakes = await widget.controller.questionRepo
        .countLinkedMistakesForPack(pack.id);
    final qCount = _packQuestionCounts[pack.id] ?? 0;
    if (!mounted) return;

    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除导入批次“${pack.name}”'),
        content: Text(
          '确定删除该批次吗？将同时移除该批次下的 $qCount 道题目'
          '${linkedMistakes > 0 ? '以及关联的 $linkedMistakes 条错题记录' : ''}，'
          '但保留历史试卷成绩单。',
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

    await widget.controller.questionRepo.deletePack(pack.id);
    await widget.controller.refreshDashboard();
    widget.onChanged();
    await _loadCounts();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final packs = widget.controller.packs;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '管理导入批次',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : packs.isEmpty
                        ? Center(
                            child: Text(
                              '暂无导入批次',
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          )
                        : ListView.separated(
                            itemCount: packs.length,
                            separatorBuilder: (_, _) => const Divider(),
                            itemBuilder: (_, index) {
                              final pack = packs[index];
                              final count = _packQuestionCounts[pack.id] ?? 0;
                              final timeText =
                                  formatExamTimestamp(pack.createdAt);
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  pack.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '共 $count 题 · $timeText',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                trailing: IconButton(
                                  tooltip: '删除批次',
                                  icon: Icon(
                                    Icons.delete_outline,
                                    color: scheme.error,
                                  ),
                                  onPressed: () => _deletePack(pack),
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
