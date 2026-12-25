import 'dart:convert';
import 'dart:math' as math;

import 'package:uuid/uuid.dart';

import '../data/database_helper.dart';
import '../data/question_repository.dart';
import '../data/session_repository.dart';
import '../models/app_settings.dart';
import '../models/import_job.dart';
import '../models/module.dart';
import '../models/question.dart';
import 'local_question_parser.dart';
import 'openai_compat_client.dart';

/// Progress snapshot emitted during AI import enrichment or chunked parsing.
class ImportProgress {
  const ImportProgress({
    required this.processed,
    required this.total,
    required this.stage,
    required this.usedAiDirectMode,
  });

  final int processed;
  final int total;
  final String stage;
  final bool usedAiDirectMode;
}

/// Preview payload returned after local parse, Mode 1 enrichment, or Mode 2
/// direct chunked AI parsing.
class ImportPreviewResult {
  const ImportPreviewResult({
    required this.candidates,
    required this.enrichedCount,
    required this.unenrichedCount,
    this.warningMessage,
    this.resumableJobId,
  });

  final List<ParsedCandidateQuestion> candidates;
  final int enrichedCount;
  final int unenrichedCount;
  final String? warningMessage;
  final String? resumableJobId;
}

/// Cooperative cancellation flag shared with an in-flight import run.
class ImportCancellationToken {
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
  }

  bool get isCancelled => _cancelled;
}

/// Coordinates local question parsing, Mode 1 batched AI enrichment, Mode 2
/// chunked AI direct parsing with resumable checkpoints, and duplicate checks.
class AiImportOrganizer {
  AiImportOrganizer({
    required this.localParser,
    required this.aiClient,
    required this.questionRepo,
    required this.sessionRepo,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  final LocalQuestionParser localParser;
  final OpenAiCompatClient aiClient;
  final QuestionRepository questionRepo;
  final SessionRepository sessionRepo;
  final Uuid _uuid;

  static const int mode1BatchSize = 12;
  static const int mode2ChunkSize = 2400;
  static const int mode2ChunkOverlap = 200;

  /// Verbatim system-prompt rule enforcing strict user-bank-only knowledge
  /// point extraction and reuse.
  static const String knowledgePointProvenanceRule =
      '知识点(knowledgePoints)必须严格只从题目自身内容提炼，并优先复用下方列出的用户已有题库知识点名称；严禁引入外部考纲或搜索补充未在题库中出现的知识点。';

  /// Splits [rawText] into overlapping windows suitable for Mode 2 AI direct
  /// parsing, preferring newline boundaries so questions stay intact.
  static List<String> splitTextIntoChunks(
    String rawText, {
    int chunkSize = mode2ChunkSize,
    int overlap = mode2ChunkOverlap,
  }) {
    final normalized = rawText
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    if (normalized.trim().isEmpty) return const [];
    if (normalized.length <= chunkSize) return [normalized];

    final effectiveOverlap = overlap.clamp(0, chunkSize - 1);
    final minBreakOffset = math.max(effectiveOverlap + 1, chunkSize ~/ 2);
    final chunks = <String>[];
    var start = 0;

    while (start < normalized.length) {
      var end = start + chunkSize;
      if (end >= normalized.length) {
        chunks.add(normalized.substring(start));
        break;
      }

      final minSearch = start + minBreakOffset;
      final nlEnd = normalized.lastIndexOf('\n', end - 1);
      if (nlEnd >= minSearch) {
        end = nlEnd + 1;
      }

      chunks.add(normalized.substring(start, end));

      var nextStart = end - effectiveOverlap;
      if (nextStart <= start) {
        nextStart = end;
      } else if (effectiveOverlap > 0) {
        final backLimit = math.max(start + 1, nextStart - effectiveOverlap);
        final nlStart = normalized.lastIndexOf('\n', nextStart);
        if (nlStart >= backLimit && nlStart + 1 < end) {
          nextStart = nlStart + 1;
        }
      }
      start = nextStart;
    }

    return chunks;
  }

  /// Parses and optionally enriches [rawText] using Mode 1 (local parse +
  /// batched AI enrichment) or Mode 2 (chunked direct AI parsing).
  Future<ImportPreviewResult> organizeText({
    required String sourceName,
    required String rawText,
    required AppSettings settings,
    bool forceAiDirect = false,
    bool useAi = true,
    bool duplicateInBankOnly = true,
    ImportCancellationToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    final localResult = localParser.parse(rawText);
    final aiAvailable = useAi && settings.hasApiKey;

    if (!aiAvailable) {
      final annotated = await annotateDuplicates(
        localResult.questions,
        inBankOnly: duplicateInBankOnly,
      );
      String? warning;
      if (annotated.isEmpty) {
        warning = '本地未能识别出题目；如需 AI 智能解析，请先在设置中配置 API Key。';
      } else if (forceAiDirect) {
        warning = '未配置 API Key 或未启用 AI，已回退为本地规则解析。';
      } else if (localResult.recommendAiDirectParse) {
        warning = '当前文本结构不够规整，建议配置 API Key 后使用 AI 分段解析。';
      }
      return ImportPreviewResult(
        candidates: annotated,
        enrichedCount: 0,
        unenrichedCount: annotated.length,
        warningMessage: warning,
      );
    }

    final useDirectMode =
        forceAiDirect ||
        localResult.recommendAiDirectParse ||
        localResult.questions.isEmpty;

    if (useDirectMode) {
      return _runAiDirectChunks(
        jobId: _uuid.v4(),
        sourceName: sourceName,
        rawText: rawText,
        settings: settings,
        initialCompletedChunks: 0,
        initialItems: const [],
        duplicateInBankOnly: duplicateInBankOnly,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }

    return _runMode1Enrichment(
      candidates: localResult.questions,
      settings: settings,
      duplicateInBankOnly: duplicateInBankOnly,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Resumes a previously paused or failed Mode 2 chunked [ImportJob] from
  /// `job.completedChunks`, deduplicating overlapping questions by
  /// `contentHash`, and deleting the job row upon full completion.
  Future<ImportPreviewResult> resumeImportJob({
    required ImportJob job,
    required AppSettings settings,
    bool duplicateInBankOnly = true,
    ImportCancellationToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    if (!settings.hasApiKey) {
      final annotated = await annotateDuplicates(
        job.parsedItems,
        inBankOnly: duplicateInBankOnly,
      );
      return ImportPreviewResult(
        candidates: annotated,
        enrichedCount: annotated.where((c) => c.aiEnriched).length,
        unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
        warningMessage: '请先在设置中配置 API Key 后再继续 AI 解析。',
        resumableJobId: job.id,
      );
    }

    return _runAiDirectChunks(
      jobId: job.id,
      sourceName: job.sourceName,
      rawText: job.rawText,
      settings: settings,
      initialCompletedChunks: job.completedChunks,
      initialItems: job.parsedItems,
      duplicateInBankOnly: duplicateInBankOnly,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  /// Batch-enriches existing database [questions] in groups of 12, persisting
  /// each enriched row in-place via [QuestionRepository.updateQuestion].
  Future<({int enriched, int failed})> enrichExistingQuestions({
    required List<Question> questions,
    required AppSettings settings,
    ImportCancellationToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    if (questions.isEmpty) return (enriched: 0, failed: 0);
    if (!settings.hasApiKey) return (enriched: 0, failed: questions.length);

    final modules = await questionRepo.getModules();
    final existingKps = await questionRepo.getImportedKnowledgePoints();
    final systemPrompt = _buildEnrichSystemPrompt(
      modules: modules,
      existingKnowledgePoints: existingKps,
    );
    final moduleLookup = _ModuleLookup(modules);

    var enriched = 0;
    var failed = 0;
    final total = questions.length;
    final totalBatches = (total / mode1BatchSize).ceil();

    for (var batchIndex = 0; batchIndex < totalBatches; batchIndex++) {
      if (cancelToken?.isCancelled == true) break;

      final start = batchIndex * mode1BatchSize;
      final end = math.min(start + mode1BatchSize, total);
      final batch = questions.sublist(start, end);

      onProgress?.call(
        ImportProgress(
          processed: start,
          total: total,
          stage: 'AI 整理第 ${batchIndex + 1}/$totalBatches 批…',
          usedAiDirectMode: false,
        ),
      );

      final userPayload = jsonEncode({
        'questions': [
          for (final q in batch)
            {
              'localId': q.id,
              'type': q.type.storageValue,
              'stem': q.stem,
              'options': q.options.map((o) => o.toJson()).toList(),
              'correctAnswers': q.correctAnswers,
              'explanation': q.explanation,
            },
        ],
      });

      final List<Map<String, dynamic>> responseItems;
      try {
        responseItems = await _callBatchJsonWithRetry(
          settings: settings,
          systemPrompt: systemPrompt,
          userPrompt: userPayload,
          cancelToken: cancelToken,
        );
      } on AiClientException catch (e) {
        if (e.statusCode == 401 || e.statusCode == 403) {
          failed += total - start;
          break;
        }
        failed += batch.length;
        continue;
      } catch (_) {
        failed += batch.length;
        continue;
      }

      final byId = _mapEnrichmentItemsById(
        responseItems,
        orderedIds: batch.map((q) => q.id).toList(),
      );
      final now = DateTime.now().millisecondsSinceEpoch;

      for (final q in batch) {
        final patch = byId[q.id];
        if (patch == null) {
          failed++;
          continue;
        }
        final merged = _mergeQuestionEnrichment(
          original: q,
          patch: patch,
          moduleLookup: moduleLookup,
          updatedAt: now,
        );
        await questionRepo.updateQuestion(merged);
        enriched++;
      }

      onProgress?.call(
        ImportProgress(
          processed: end,
          total: total,
          stage: '已完成 $end/$total 题整理',
          usedAiDirectMode: false,
        ),
      );
    }

    return (enriched: enriched, failed: failed);
  }

  /// Checks bank questions (or all questions when [inBankOnly] is `false`) for
  /// exact-content and stem-only duplicates, explicitly setting
  /// `ImportResolution.skip` for exact matches and `ImportResolution.keepBoth`
  /// for stem-only warnings.
  Future<List<ParsedCandidateQuestion>> annotateDuplicates(
    List<ParsedCandidateQuestion> candidates, {
    bool inBankOnly = true,
  }) async {
    if (candidates.isEmpty) return const [];

    final normalizedCandidates = [
      for (final c in candidates)
        c.copyWith(
          contentHash: c.contentHash.isNotEmpty
              ? c.contentHash
              : computeContentHash(
                  type: c.type,
                  stem: c.stem,
                  options: c.options,
                ),
          normalizedStem: c.normalizedStem.isNotEmpty
              ? c.normalizedStem
              : normalizeStemForWarning(c.stem),
        ),
    ];

    final exactMatches = await questionRepo.findByContentHashes(
      normalizedCandidates.map((c) => c.contentHash),
      inBankOnly: inBankOnly,
    );
    final stemMatches = await questionRepo.findByNormalizedStems(
      normalizedCandidates.map((c) => c.normalizedStem),
      inBankOnly: inBankOnly,
    );

    return [
      for (final candidate in normalizedCandidates)
        () {
          final exact = exactMatches[candidate.contentHash];
          if (exact != null) {
            return candidate.copyWith(
              duplicateKind: DuplicateKind.exactContent,
              duplicateQuestionId: exact.id,
              resolution: ImportResolution.skip,
            );
          }
          final stemOnly = stemMatches[candidate.normalizedStem];
          if (stemOnly != null) {
            return candidate.copyWith(
              duplicateKind: DuplicateKind.stemOnly,
              duplicateQuestionId: stemOnly.id,
              resolution: ImportResolution.keepBoth,
            );
          }
          return candidate.copyWith(
            duplicateKind: DuplicateKind.none,
            duplicateQuestionId: null,
            resolution: ImportResolution.keepBoth,
          );
        }(),
    ];
  }

  Future<ImportPreviewResult> _runMode1Enrichment({
    required List<ParsedCandidateQuestion> candidates,
    required AppSettings settings,
    bool duplicateInBankOnly = true,
    ImportCancellationToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    final modules = await questionRepo.getModules();
    final existingKps = await questionRepo.getImportedKnowledgePoints();
    final systemPrompt = _buildEnrichSystemPrompt(
      modules: modules,
      existingKnowledgePoints: existingKps,
    );
    final moduleLookup = _ModuleLookup(modules);

    final working = List<ParsedCandidateQuestion>.from(candidates);
    final total = working.length;
    final totalBatches = (total / mode1BatchSize).ceil();
    var cancelled = false;
    String? failureMessage;

    for (var batchIndex = 0; batchIndex < totalBatches; batchIndex++) {
      if (cancelToken?.isCancelled == true) {
        cancelled = true;
        break;
      }

      final start = batchIndex * mode1BatchSize;
      final end = math.min(start + mode1BatchSize, total);
      final batch = working.sublist(start, end);

      onProgress?.call(
        ImportProgress(
          processed: start,
          total: total,
          stage: 'AI 整理第 ${batchIndex + 1}/$totalBatches 批…',
          usedAiDirectMode: false,
        ),
      );

      final userPayload = jsonEncode({
        'questions': [
          for (final item in batch)
            {
              'localId': item.localId,
              'type': item.type.storageValue,
              'stem': item.stem,
              'options': item.options.map((o) => o.toJson()).toList(),
              'correctAnswers': item.correctAnswers,
              'explanation': item.explanation,
            },
        ],
      });

      final List<Map<String, dynamic>> responseItems;
      try {
        responseItems = await _callBatchJsonWithRetry(
          settings: settings,
          systemPrompt: systemPrompt,
          userPrompt: userPayload,
          cancelToken: cancelToken,
        );
      } on AiClientException catch (e) {
        if (cancelToken?.isCancelled == true) {
          cancelled = true;
        } else {
          failureMessage = e.message;
        }
        break;
      } catch (e) {
        if (cancelToken?.isCancelled == true) {
          cancelled = true;
        } else {
          failureMessage = e.toString();
        }
        break;
      }

      final byId = _mapEnrichmentItemsById(
        responseItems,
        orderedIds: batch.map((c) => c.localId).toList(),
      );

      for (var i = start; i < end; i++) {
        final original = working[i];
        final patch = byId[original.localId];
        if (patch == null) continue;
        working[i] = _mergeCandidateEnrichment(
          original: original,
          patch: patch,
          moduleLookup: moduleLookup,
        );
      }

      onProgress?.call(
        ImportProgress(
          processed: end,
          total: total,
          stage: '已完成 $end/$total 题整理',
          usedAiDirectMode: false,
        ),
      );
    }

    final annotated = await annotateDuplicates(
      working,
      inBankOnly: duplicateInBankOnly,
    );
    final enrichedCount = annotated.where((c) => c.aiEnriched).length;
    final unenrichedCount = annotated.length - enrichedCount;

    String? warningMessage;
    if (cancelled) {
      warningMessage =
          '已取消 AI 整理，已保留全部 ${annotated.length} 道题目（其中 $enrichedCount 道已完成整理，$unenrichedCount 道保留本地解析结果）。';
    } else if (failureMessage != null) {
      warningMessage =
          'AI 整理中断（$failureMessage），已保留全部 ${annotated.length} 道题目（其中 $enrichedCount 道已完成整理，$unenrichedCount 道保留本地解析结果）。';
    }

    return ImportPreviewResult(
      candidates: annotated,
      enrichedCount: enrichedCount,
      unenrichedCount: unenrichedCount,
      warningMessage: warningMessage,
    );
  }

  Future<ImportPreviewResult> _runAiDirectChunks({
    required String jobId,
    required String sourceName,
    required String rawText,
    required AppSettings settings,
    required int initialCompletedChunks,
    required List<ParsedCandidateQuestion> initialItems,
    bool duplicateInBankOnly = true,
    ImportCancellationToken? cancelToken,
    void Function(ImportProgress)? onProgress,
  }) async {
    final chunks = splitTextIntoChunks(rawText);
    if (chunks.isEmpty) {
      await sessionRepo.deleteImportJob(jobId);
      return const ImportPreviewResult(
        candidates: [],
        enrichedCount: 0,
        unenrichedCount: 0,
        warningMessage: '文本内容为空，未解析到题目。',
      );
    }

    final items = List<ParsedCandidateQuestion>.from(initialItems);
    final seenHashes = items
        .map((c) => c.contentHash)
        .where((h) => h.isNotEmpty)
        .toSet();
    final safeStart = initialCompletedChunks.clamp(0, chunks.length);

    if (safeStart >= chunks.length) {
      await sessionRepo.deleteImportJob(jobId);
      final annotated = await annotateDuplicates(
        items,
        inBankOnly: duplicateInBankOnly,
      );
      return ImportPreviewResult(
        candidates: annotated,
        enrichedCount: annotated.where((c) => c.aiEnriched).length,
        unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
      );
    }

    final modules = await questionRepo.getModules();
    final existingKps = await questionRepo.getImportedKnowledgePoints();
    final systemPrompt = _buildDirectParseSystemPrompt(
      modules: modules,
      existingKnowledgePoints: existingKps,
    );
    final moduleLookup = _ModuleLookup(modules);

    onProgress?.call(
      ImportProgress(
        processed: safeStart,
        total: chunks.length,
        stage: safeStart == 0
            ? '开始 AI 分段解析（共 ${chunks.length} 段）…'
            : '继续 AI 分段解析（第 ${safeStart + 1}/${chunks.length} 段）…',
        usedAiDirectMode: true,
      ),
    );

    for (var chunkIndex = safeStart; chunkIndex < chunks.length; chunkIndex++) {
      if (cancelToken?.isCancelled == true) {
        await sessionRepo.saveImportJob(
          ImportJob(
            id: jobId,
            sourceName: sourceName,
            rawText: rawText,
            totalChunks: chunks.length,
            completedChunks: chunkIndex,
            parsedItems: items,
            status: ImportJobStatus.paused,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        final annotated = await annotateDuplicates(
          items,
          inBankOnly: duplicateInBankOnly,
        );
        return ImportPreviewResult(
          candidates: annotated,
          enrichedCount: annotated.where((c) => c.aiEnriched).length,
          unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
          warningMessage:
              '已暂停 AI 解析（已完成 $chunkIndex/${chunks.length} 段），可随时继续导入。',
          resumableJobId: jobId,
        );
      }

      final chunkPrompt =
          '请从以下第 ${chunkIndex + 1}/${chunks.length} 段文本中提取全部单选题和多选题（忽略非选择题及不完整残片），并按要求输出 JSON：\n\n${chunks[chunkIndex]}';

      final List<Map<String, dynamic>> rawQuestions;
      try {
        rawQuestions = await _callBatchJsonWithRetry(
          settings: settings,
          systemPrompt: systemPrompt,
          userPrompt: chunkPrompt,
          cancelToken: cancelToken,
        );
      } catch (e) {
        await sessionRepo.saveImportJob(
          ImportJob(
            id: jobId,
            sourceName: sourceName,
            rawText: rawText,
            totalChunks: chunks.length,
            completedChunks: chunkIndex,
            parsedItems: items,
            status: ImportJobStatus.paused,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        final message = e is AiClientException ? e.message : e.toString();
        final annotated = await annotateDuplicates(
          items,
          inBankOnly: duplicateInBankOnly,
        );
        final warning = cancelToken?.isCancelled == true
            ? '已暂停 AI 解析（已完成 $chunkIndex/${chunks.length} 段），可随时继续导入。'
            : 'AI 解析第 ${chunkIndex + 1}/${chunks.length} 段失败（$message），已保存进度，可随时继续导入。';
        return ImportPreviewResult(
          candidates: annotated,
          enrichedCount: annotated.where((c) => c.aiEnriched).length,
          unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
          warningMessage: warning,
          resumableJobId: jobId,
        );
      }

      for (final rawItem in rawQuestions) {
        final candidate = _parseDirectCandidate(rawItem, moduleLookup);
        if (candidate == null) continue;
        if (seenHashes.contains(candidate.contentHash)) continue;
        seenHashes.add(candidate.contentHash);
        items.add(candidate);
      }

      final completed = chunkIndex + 1;
      onProgress?.call(
        ImportProgress(
          processed: completed,
          total: chunks.length,
          stage: '已完成第 $completed/${chunks.length} 段解析',
          usedAiDirectMode: true,
        ),
      );

      if (completed < chunks.length) {
        final shouldPause = cancelToken?.isCancelled == true;
        await sessionRepo.saveImportJob(
          ImportJob(
            id: jobId,
            sourceName: sourceName,
            rawText: rawText,
            totalChunks: chunks.length,
            completedChunks: completed,
            parsedItems: items,
            status: shouldPause
                ? ImportJobStatus.paused
                : ImportJobStatus.inProgress,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        if (shouldPause) {
          final annotated = await annotateDuplicates(
            items,
            inBankOnly: duplicateInBankOnly,
          );
          return ImportPreviewResult(
            candidates: annotated,
            enrichedCount: annotated.where((c) => c.aiEnriched).length,
            unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
            warningMessage:
                '已暂停 AI 解析（已完成 $completed/${chunks.length} 段），可随时继续导入。',
            resumableJobId: jobId,
          );
        }
      }
    }

    await sessionRepo.deleteImportJob(jobId);
    final annotated = await annotateDuplicates(
      items,
      inBankOnly: duplicateInBankOnly,
    );
    return ImportPreviewResult(
      candidates: annotated,
      enrichedCount: annotated.where((c) => c.aiEnriched).length,
      unenrichedCount: annotated.where((c) => !c.aiEnriched).length,
    );
  }

  Future<List<Map<String, dynamic>>> _callBatchJsonWithRetry({
    required AppSettings settings,
    required String systemPrompt,
    required String userPrompt,
    ImportCancellationToken? cancelToken,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final decoded = await aiClient.chatJson(
          settings: settings,
          systemPrompt: systemPrompt,
          userPrompt: userPrompt,
        );
        return _extractItemMaps(decoded);
      } catch (e) {
        lastError = e;
        if (cancelToken?.isCancelled == true ||
            attempt == 1 ||
            !_isRetryableError(e)) {
          rethrow;
        }
      }
    }
    throw lastError!;
  }

  bool _isRetryableError(Object error) {
    if (error is AiClientException) {
      final statusCode = error.statusCode;
      if (statusCode != null) {
        return statusCode == 429 || statusCode >= 500;
      }
      return error.isRetryable;
    }
    return false;
  }

  List<Map<String, dynamic>> _extractItemMaps(dynamic decoded) {
    final List<dynamic> list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map<String, dynamic>) {
      final candidateList = decoded['items'] ?? decoded['questions'];
      if (candidateList is List) {
        list = candidateList;
      } else {
        throw const AiClientException(
          'AI 返回的 JSON 缺少 items/questions 列表',
          isRetryable: true,
        );
      }
    } else {
      throw const AiClientException('AI 返回的 JSON 结构不符合预期', isRetryable: true);
    }

    return [
      for (final entry in list)
        if (entry is Map) Map<String, dynamic>.from(entry),
    ];
  }

  Map<String, Map<String, dynamic>> _mapEnrichmentItemsById(
    List<Map<String, dynamic>> responseItems, {
    required List<String> orderedIds,
  }) {
    final validIds = orderedIds.toSet();
    final mapped = <String, Map<String, dynamic>>{};
    for (final item in responseItems) {
      final rawId = (item['localId'] ?? item['id'] ?? '').toString().trim();
      if (rawId.isNotEmpty && validIds.contains(rawId)) {
        mapped[rawId] = item;
      }
    }
    if (mapped.isEmpty && responseItems.length == orderedIds.length) {
      for (var i = 0; i < orderedIds.length; i++) {
        mapped[orderedIds[i]] = responseItems[i];
      }
    }
    return mapped;
  }

  ParsedCandidateQuestion _mergeCandidateEnrichment({
    required ParsedCandidateQuestion original,
    required Map<String, dynamic> patch,
    required _ModuleLookup moduleLookup,
  }) {
    final rawModule =
        (patch['module'] ??
                patch['moduleName'] ??
                patch['suggestedModuleName'] ??
                '')
            .toString()
            .trim();
    final resolvedModule = moduleLookup.resolve(rawModule);

    final aiKps = _parseKnowledgePoints(patch['knowledgePoints']);
    final mergedKps = aiKps.isNotEmpty ? aiKps : original.knowledgePoints;

    final aiExplanation = (patch['explanation'] ?? '').toString().trim();
    final mergedExplanation = aiExplanation.isNotEmpty
        ? aiExplanation
        : original.explanation;

    final hasProvidedAnswer =
        original.correctAnswers.isNotEmpty &&
        original.answerSource != AnswerSource.missing;
    var finalAnswers = original.correctAnswers;
    var finalAnswerSource = original.answerSource;

    if (!hasProvidedAnswer) {
      final inferred = _extractValidAnswers(
        patch['inferredAnswers'] ?? patch['correctAnswers'] ?? patch['answer'],
        original.options,
      );
      if (inferred.isNotEmpty) {
        finalAnswers = inferred;
        finalAnswerSource = AnswerSource.aiInferred;
      } else {
        finalAnswers = const [];
        finalAnswerSource = AnswerSource.missing;
      }
    }

    var finalType = original.type;
    if (finalAnswers.length > 1) {
      finalType = QuestionType.multiple;
    } else if (!hasProvidedAnswer) {
      final rawType = patch['type']?.toString();
      if (rawType != null && rawType.trim().isNotEmpty) {
        finalType = _parseQuestionType(rawType);
      }
    }

    return original.copyWith(
      type: finalType,
      correctAnswers: finalAnswers,
      answerSource: finalAnswerSource,
      explanation: mergedExplanation,
      moduleId: resolvedModule.id,
      suggestedModuleName: rawModule.isNotEmpty
          ? rawModule
          : resolvedModule.name,
      knowledgePoints: mergedKps,
      aiEnriched: true,
      contentHash: computeContentHash(
        type: finalType,
        stem: original.stem,
        options: original.options,
      ),
    );
  }

  Question _mergeQuestionEnrichment({
    required Question original,
    required Map<String, dynamic> patch,
    required _ModuleLookup moduleLookup,
    required int updatedAt,
  }) {
    final rawModule =
        (patch['module'] ??
                patch['moduleName'] ??
                patch['suggestedModuleName'] ??
                '')
            .toString()
            .trim();
    final resolvedModule = rawModule.isNotEmpty
        ? moduleLookup.resolve(rawModule)
        : (id: original.moduleId, name: '');

    final aiKps = _parseKnowledgePoints(patch['knowledgePoints']);
    final mergedKps = aiKps.isNotEmpty ? aiKps : original.knowledgePoints;

    final aiExplanation = (patch['explanation'] ?? '').toString().trim();
    final mergedExplanation = aiExplanation.isNotEmpty
        ? aiExplanation
        : original.explanation;

    final hasExistingAnswer =
        original.correctAnswers.isNotEmpty &&
        original.answerSource != AnswerSource.missing;
    var finalAnswers = original.correctAnswers;
    var finalAnswerSource = original.answerSource;

    if (!hasExistingAnswer) {
      final inferred = _extractValidAnswers(
        patch['inferredAnswers'] ?? patch['correctAnswers'] ?? patch['answer'],
        original.options,
      );
      if (inferred.isNotEmpty) {
        finalAnswers = inferred;
        finalAnswerSource = AnswerSource.aiInferred;
      } else {
        finalAnswers = const [];
        finalAnswerSource = AnswerSource.missing;
      }
    }

    final finalType = finalAnswers.length > 1
        ? QuestionType.multiple
        : original.type;

    return original.copyWith(
      type: finalType,
      correctAnswers: finalAnswers,
      answerSource: finalAnswerSource,
      explanation: mergedExplanation,
      moduleId: resolvedModule.id.isNotEmpty
          ? resolvedModule.id
          : original.moduleId,
      knowledgePoints: mergedKps,
      aiEnriched: true,
      contentHash: computeContentHash(
        type: finalType,
        stem: original.stem,
        options: original.options,
      ),
      updatedAt: updatedAt,
    );
  }

  ParsedCandidateQuestion? _parseDirectCandidate(
    Map<String, dynamic> raw,
    _ModuleLookup moduleLookup,
  ) {
    final stem = (raw['stem'] ?? '').toString().trim();
    if (stem.isEmpty) return null;

    final options = _parseOptions(raw['options']);
    final validAnswers = _extractValidAnswers(
      raw['correctAnswers'] ?? raw['answer'] ?? raw['inferredAnswers'],
      options,
    );

    final rawType = (raw['type'] ?? '').toString();
    final parsedType = validAnswers.length > 1
        ? QuestionType.multiple
        : _parseQuestionType(rawType);

    final rawAnswerSource = (raw['answerSource'] ?? '').toString().trim();
    final AnswerSource answerSource;
    if (validAnswers.isEmpty) {
      answerSource = AnswerSource.missing;
    } else if (rawAnswerSource.toLowerCase() ==
        AnswerSource.aiInferred.storageValue) {
      answerSource = AnswerSource.aiInferred;
    } else {
      answerSource = AnswerSource.provided;
    }

    final rawModule =
        (raw['module'] ?? raw['moduleName'] ?? raw['suggestedModuleName'] ?? '')
            .toString()
            .trim();
    final resolvedModule = moduleLookup.resolve(rawModule);
    final knowledgePoints = _parseKnowledgePoints(raw['knowledgePoints']);
    final explanation = (raw['explanation'] ?? '').toString().trim();

    return ParsedCandidateQuestion(
      localId: _uuid.v4(),
      type: parsedType,
      stem: stem,
      options: options,
      correctAnswers: validAnswers,
      explanation: explanation,
      moduleId: resolvedModule.id,
      suggestedModuleName: rawModule.isNotEmpty
          ? rawModule
          : resolvedModule.name,
      knowledgePoints: knowledgePoints,
      answerSource: answerSource,
      aiEnriched: true,
      contentHash: computeContentHash(
        type: parsedType,
        stem: stem,
        options: options,
      ),
      normalizedStem: normalizeStemForWarning(stem),
    );
  }

  List<QuestionOption> _parseOptions(dynamic rawOptions) {
    final options = <QuestionOption>[];
    if (rawOptions is List) {
      for (final entry in rawOptions) {
        if (entry is Map) {
          final key = normalizeOptionKey((entry['key'] ?? '').toString());
          final text = (entry['text'] ?? '').toString().trim();
          if (key.isNotEmpty && text.isNotEmpty) {
            options.add(QuestionOption(key: key, text: text));
          }
        }
      }
    } else if (rawOptions is Map) {
      for (final entry in rawOptions.entries) {
        final key = normalizeOptionKey(entry.key.toString());
        final text = entry.value?.toString().trim() ?? '';
        if (key.isNotEmpty && text.isNotEmpty) {
          options.add(QuestionOption(key: key, text: text));
        }
      }
    }
    return options;
  }

  List<String> _extractValidAnswers(
    dynamic rawAnswers,
    List<QuestionOption> options,
  ) {
    final tokens = <String>[];
    if (rawAnswers is List) {
      for (final entry in rawAnswers) {
        tokens.add(entry.toString());
      }
    } else if (rawAnswers is String && rawAnswers.trim().isNotEmpty) {
      tokens.add(rawAnswers);
    }
    final normalized = normalizeAnswers(tokens);
    if (normalized.isEmpty || options.isEmpty) return normalized;
    final optionKeys = options.map((o) => o.key.toUpperCase()).toSet();
    return normalized.where(optionKeys.contains).toList();
  }

  List<String> _parseKnowledgePoints(dynamic raw) {
    final seen = <String>{};
    final result = <String>[];

    void addTag(String rawTag) {
      final tag = rawTag.trim();
      if (tag.isNotEmpty && seen.add(tag)) {
        result.add(tag);
      }
    }

    if (raw is List) {
      for (final entry in raw) {
        addTag(entry.toString());
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      for (final part in raw.split(RegExp(r'[,，;；、/|]+'))) {
        addTag(part);
      }
    }
    return result;
  }

  QuestionType _parseQuestionType(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.contains('multi') ||
        normalized.contains('多') ||
        normalized.contains('不定项')) {
      return QuestionType.multiple;
    }
    return QuestionType.single;
  }

  String _buildEnrichSystemPrompt({
    required List<PoliticsModule> modules,
    required List<String> existingKnowledgePoints,
  }) {
    final moduleNames = modules.map((m) => m.name).join('、');
    final kpSection = existingKnowledgePoints.isEmpty
        ? '（当前用户题库暂无已导入知识点，请仅从本题自身内容提炼简短准确的知识点标签。）'
        : jsonEncode(existingKnowledgePoints);

    return '''
你是一个政治选择题题库整理助手。请对输入的每道选择题（仅限单选题 single 和多选题 multiple）进行分类、知识点提炼、解析补全和缺失答案推断。

要求：
1. 严格只输出合法的 JSON 对象，不要包含 Markdown 代码块或任何额外解释文字。
2. 所属模块（module）必须从以下模块列表中选择：[$moduleNames]。
3. $knowledgePointProvenanceRule
4. 用户已有题库知识点列表：$kpSection
5. 若原题已提供 correctAnswers，请保持原答案不变；若原题 correctAnswers 为空，可在 inferredAnswers 中给出推断答案字母列表（例如 ["A"] 或 ["B", "D"]），不确定时返回 []。
6. 输出格式：
{"items": [{"localId": "原样返回输入localId", "module": "模块名称", "knowledgePoints": ["知识点名称"], "explanation": "简要清晰的解析", "inferredAnswers": []}]}
''';
  }

  String _buildDirectParseSystemPrompt({
    required List<PoliticsModule> modules,
    required List<String> existingKnowledgePoints,
  }) {
    final moduleNames = modules.map((m) => m.name).join('、');
    final kpSection = existingKnowledgePoints.isEmpty
        ? '（当前用户题库暂无已导入知识点，请仅从本题自身内容提炼简短准确的知识点标签。）'
        : jsonEncode(existingKnowledgePoints);

    return '''
你是一个政治选择题提取与整理助手。请从用户提供的非结构化文本片段中提取所有完整的单选题（single）和多选题（multiple），忽略填空题、简答题、论述题以及截断不完整的题目。

要求：
1. 严格只输出合法的 JSON 对象，不要包含 Markdown 代码块或任何额外解释文字。
2. 所属模块（module）必须从以下模块列表中选择：[$moduleNames]。
3. $knowledgePointProvenanceRule
4. 用户已有题库知识点列表：$kpSection
5. 如果原文明确提供了答案，请将 answerSource 设为 "provided"；如果原文缺答案且由你推断，请将 answerSource 设为 "ai_inferred"；若无法确定答案，请返回 correctAnswers: [] 且 answerSource: "missing"。
6. 输出格式：
{"questions": [{"type": "single或multiple", "stem": "完整题干", "options": [{"key": "A", "text": "选项内容"}], "correctAnswers": ["A"], "answerSource": "provided或ai_inferred或missing", "explanation": "解析内容", "module": "模块名称", "knowledgePoints": ["知识点名称"]}]}
''';
  }
}

class _ModuleLookup {
  _ModuleLookup(List<PoliticsModule> modules)
    : _byName = {for (final m in modules) m.name.trim(): m},
      _byId = {for (final m in modules) m.id: m},
      _fallback = _pickFallback(modules);

  final Map<String, PoliticsModule> _byName;
  final Map<String, PoliticsModule> _byId;
  final PoliticsModule? _fallback;

  static PoliticsModule? _pickFallback(List<PoliticsModule> modules) {
    if (modules.isEmpty) return null;
    for (final m in modules) {
      if (m.id == DatabaseHelper.fallbackModuleId ||
          m.name == DatabaseHelper.fallbackModuleName) {
        return m;
      }
    }
    return modules.last;
  }

  ({String id, String name}) resolve(String rawModule) {
    final trimmed = rawModule.trim();
    if (trimmed.isNotEmpty) {
      final byExactName = _byName[trimmed];
      if (byExactName != null) {
        return (id: byExactName.id, name: byExactName.name);
      }
      final byExactId = _byId[trimmed];
      if (byExactId != null) {
        return (id: byExactId.id, name: byExactId.name);
      }
    }
    final fallback = _fallback;
    if (fallback != null) {
      return (id: fallback.id, name: fallback.name);
    }
    return (
      id: DatabaseHelper.fallbackModuleId,
      name: DatabaseHelper.fallbackModuleName,
    );
  }
}
