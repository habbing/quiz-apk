import 'package:uuid/uuid.dart';

import '../data/database_helper.dart';
import '../data/exam_repository.dart';
import '../data/mistake_repository.dart';
import '../data/question_repository.dart';
import '../data/session_repository.dart';
import '../models/ai_similar.dart';
import '../models/app_settings.dart';
import '../models/exam.dart';
import '../models/mistake.dart';
import '../models/module.dart';
import '../models/question.dart';
import 'exam_engine.dart';
import 'openai_compat_client.dart';

/// Coordinates AI similar-question generation anchored strictly to the user's
/// own mistake questions & knowledge points, zero-API local same-topic
/// matching, practice-paper creation, and cached AI deep analysis.
class AiSimilarService {
  AiSimilarService({
    required this.aiClient,
    required this.questionRepo,
    required this.examRepo,
    required this.mistakeRepo,
    required this.sessionRepo,
    required this.examEngine,
    Uuid? uuid,
    int Function()? nowMillis,
  })  : _uuid = uuid ?? const Uuid(),
        _nowMillis = nowMillis ?? _defaultNowMillis;

  static const String ephemeralPackId = 'pack_ai_ephemeral';

  static const int _exactKnowledgePointWeight = 10;
  static const int _fuzzyKnowledgePointWeight = 4;
  static const int _sameModuleWeight = 2;

  static const String _similarQuestionsSystemPrompt = '''
你是一名专业的考研政治与公共政治选择题命题助手，专注于基于用户错题进行同类强化训练。

【核心规则（必须严格遵守）】
1. 只能命制选择题：单选（"single"）或多选（"multiple"）。严禁生成填空题、简答题、论述题或判断题。
2. 严禁联网与外部考纲注入：你必须严格锚定用户提供的源错题、错选干扰项及其已有知识点进行命题，禁止进行外部联网搜索，禁止引入未在源错题或目标知识点中出现的外部考纲知识点。
3. 干扰项设计：结合用户上次的错选选项剖析常见易混点，设计具有区分度、表述严谨的中文选项，避免与源错题完全雷同。
4. 严格输出 JSON：只输出合法 JSON 对象 {"items": [...]}（不要包含 Markdown 代码块、解释文字或尾随逗号）。

每个题目对象必须包含以下字段：
- "type": "single" 或 "multiple"
- "stem": 题干（字符串，不要带题号前缀）
- "options": 选项数组，至少 2 项（建议 4 项），每项格式为 {"key": "A", "text": "选项内容"}
- "correctAnswers": 正确答案字母数组，如 ["A"] 或 ["A", "B"]（大写字母，升序）
- "explanation": 简洁准确的中文解析，说明正确理由及易混干扰项
- "moduleName": 从用户提供的可用模块列表中选择最匹配的模块名称
- "targetKnowledgePoint": 本题针对的核心知识点（必须严格来自源错题或目标知识点）
- "similarityReason": 说明本题与源错题及用户错选原因的关联（1 句简洁中文）
- "knowledgePoints": 可选，关联知识点字符串数组（同样必须严格锚定源错题与目标知识点）
''';

  static const String _deepAnalysisSystemPrompt = '''
你是一名专业的政治选择题错题辅导老师。

【严格规则】
1. 严禁联网搜索或引入外部考纲知识点，必须严格依据用户提供的题干、选项、正确答案、现有解析、知识点与错选记录进行分析。
2. 语言简洁清晰、结构化输出（纯文本中文，可使用【】分节标题），适合手机端阅读。
3. 建议按以下结构剖析：
   - 【错因剖析】结合用户上次错选，直击思维误区或易混概念
   - 【逐项辨析】简明说明各选项为何正确或为何是干扰项
   - 【记忆锚点】提供一句话辨析要点（严格围绕本题知识点）
''';

  final OpenAiCompatClient aiClient;
  final QuestionRepository questionRepo;
  final ExamRepository examRepo;
  final MistakeRepository mistakeRepo;
  final SessionRepository sessionRepo;
  final ExamEngine examEngine;
  final Uuid _uuid;
  final int Function() _nowMillis;

  static int _defaultNowMillis() => DateTime.now().millisecondsSinceEpoch;

  /// Generates similar multiple-choice questions anchored strictly to the
  /// selected mistake questions, their last wrong choices, their knowledge
  /// points, and the user's customization prompt. Persists and returns an
  /// [AiSimilarSession].
  Future<AiSimilarSession> generateSimilarQuestions({
    required SimilarQuestionRequest request,
    required AppSettings settings,
  }) async {
    final sourceQuestions =
        await questionRepo.getQuestionsByIds(request.sourceQuestionIds);
    if (sourceQuestions.isEmpty) {
      throw ArgumentError('请至少选择一道有效的源错题');
    }

    final modules = await questionRepo.getModules();
    final moduleById = {for (final m in modules) m.id: m};
    final mistakesByQuestionId = <String, MistakeRecord?>{};
    for (final q in sourceQuestions) {
      mistakesByQuestionId[q.id] = await mistakeRepo.getByQuestionId(q.id);
    }

    final anchorKnowledgePoints = _collectAnchorKnowledgePoints(
      sourceQuestions: sourceQuestions,
      requestedKnowledgePoints: request.targetKnowledgePoints,
    );

    final userPrompt = _buildSimilarQuestionsUserPrompt(
      request: request,
      sourceQuestions: sourceQuestions,
      mistakesByQuestionId: mistakesByQuestionId,
      anchorKnowledgePoints: anchorKnowledgePoints,
      modules: modules,
      moduleById: moduleById,
    );

    final decoded = await aiClient.chatJson(
      settings: settings,
      systemPrompt: _similarQuestionsSystemPrompt,
      userPrompt: userPrompt,
      temperature: 0.4,
    );

    final rawItems = _extractCandidateMaps(decoded);
    final fallbackModule =
        moduleById[sourceQuestions.first.moduleId] ?? _fallbackModule(modules);

    final candidates = <SimilarCandidate>[];
    for (final raw in rawItems) {
      final candidate = _parseAiCandidate(
        raw,
        modules: modules,
        fallbackModule: fallbackModule,
        anchorKnowledgePoints: anchorKnowledgePoints,
      );
      if (candidate != null) {
        candidates.add(candidate);
      }
    }

    if (candidates.isEmpty) {
      throw const AiClientException(
        'AI 返回的同类题格式无效，未能解析出有效选择题',
        isRetryable: false,
      );
    }

    final session = AiSimilarSession(
      id: 'sim_${_uuid.v4()}',
      sourceQuestionIds: _dedupePreserveOrder(
        sourceQuestions.map((q) => q.id),
      ),
      userPrompt: _composeSessionPromptSummary(request),
      candidates: candidates,
      createdAt: _nowMillis(),
    );
    await sessionRepo.saveSimilarSession(session);
    return session;
  }

  /// Zero-API local matcher ranking unpracticed playable formal bank
  /// questions by:
  /// `exact KP overlap * 10 + substring/fuzzy KP overlap * 4 + same module * 2`.
  ///
  /// Excludes [sourceQuestions], already-practiced questions from submitted
  /// exam papers, ephemeral (`in_bank = 0`) questions, and `missing`-answer
  /// questions.
  Future<List<SimilarCandidate>> findLocalUnpracticedSimilar({
    required List<Question> sourceQuestions,
    required List<String> targetKnowledgePoints,
    int limit = 20,
  }) async {
    if (limit <= 0) return const [];

    final sourceIds = {for (final q in sourceQuestions) q.id};
    final sourceModuleIds = {
      for (final q in sourceQuestions)
        if (q.moduleId.trim().isNotEmpty) q.moduleId.trim(),
    };

    final explicitTargetKps = _dedupePreserveOrder(targetKnowledgePoints);
    final effectiveTargetKps = explicitTargetKps.isNotEmpty
        ? explicitTargetKps
        : _dedupePreserveOrder(
            sourceQuestions.expand((q) => q.knowledgePoints),
          );

    final practicedIds = await examRepo.getPracticedQuestionIds();
    final playableBank = await questionRepo.queryQuestions(
      inBankOnly: true,
      statusFilter: 'playable',
    );
    final modules = await questionRepo.getModules();
    final moduleNames = {for (final m in modules) m.id: m.name};

    final scored = <_ScoredLocalMatch>[];
    for (final q in playableBank) {
      if (!q.isPlayable) continue;
      if (sourceIds.contains(q.id)) continue;
      if (practicedIds.contains(q.id)) continue;

      final match = _scoreLocalQuestion(
        question: q,
        targetKnowledgePoints: effectiveTargetKps,
        sourceModuleIds: sourceModuleIds,
        moduleNames: moduleNames,
      );
      if (match != null) {
        scored.add(match);
      }
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byExact = b.exactMatches.length.compareTo(a.exactMatches.length);
      if (byExact != 0) return byExact;
      final byFuzzy = b.fuzzyMatches.length.compareTo(a.fuzzyMatches.length);
      if (byFuzzy != 0) return byFuzzy;
      final byCreated = b.question.createdAt.compareTo(a.question.createdAt);
      if (byCreated != 0) return byCreated;
      return a.question.id.compareTo(b.question.id);
    });

    return scored.take(limit).map((m) => m.candidate).toList();
  }

  /// Creates and saves an in-progress [ExamPaper] containing ONLY the checked
  /// candidates (`selected == true`). Local bank candidates reuse their
  /// existing [Question] rows; AI candidates are persisted with
  /// [QuestionSource.aiGenerated] and `inBank = saveAiToBank`.
  Future<ExamPaper> startPracticeFromSelectedCandidates({
    required List<SimilarCandidate> selectedCandidates,
    required bool saveAiToBank,
    required AppSettings settings,
  }) async {
    final checked = selectedCandidates.where((c) => c.selected).toList();
    if (checked.isEmpty) {
      throw ArgumentError('请至少勾选一道要练习的题目');
    }

    final modules = await questionRepo.getModules();
    final moduleById = {for (final m in modules) m.id: m};
    final fallbackModule = _fallbackModule(modules);

    final localIds = checked
        .where((c) => !c.isAiGenerated && (c.existingQuestionId ?? '').isNotEmpty)
        .map((c) => c.existingQuestionId!)
        .toList();
    final existingLocalList = await questionRepo.getQuestionsByIds(localIds);
    final existingLocalById = {for (final q in existingLocalList) q.id: q};

    final hasAiCandidates = checked.any((c) => c.isAiGenerated);
    final now = _nowMillis();
    final aiPackId = (hasAiCandidates && saveAiToBank)
        ? 'pack_ai_${_uuid.v4()}'
        : ephemeralPackId;

    final questionsToInsert = <Question>[];
    final orderedQuestions = <Question>[];

    for (final candidate in checked) {
      if (candidate.isAiGenerated) {
        final normalizedAnswers = normalizeAnswers(candidate.correctAnswers);
        final validKeys = {for (final o in candidate.options) o.key};
        final filteredAnswers =
            normalizedAnswers.where(validKeys.contains).toList();
        if (candidate.stem.trim().isEmpty ||
            candidate.options.length < 2 ||
            filteredAnswers.isEmpty) {
          continue;
        }

        final moduleId = _resolveCandidateModuleId(
          moduleId: candidate.moduleId,
          moduleName: candidate.moduleName,
          modules: modules,
          moduleById: moduleById,
          fallbackModule: fallbackModule,
        );
        final knowledgePoints = _mergeKnowledgePoints(
          candidate.knowledgePoints,
          candidate.targetKnowledgePoint,
        );
        final question = Question(
          id: 'q_ai_${_uuid.v4()}',
          packId: aiPackId,
          type: candidate.type,
          stem: candidate.stem.trim(),
          options: List<QuestionOption>.unmodifiable(candidate.options),
          correctAnswers: List<String>.unmodifiable(filteredAnswers),
          explanation: candidate.explanation.trim(),
          moduleId: moduleId,
          knowledgePoints: List<String>.unmodifiable(knowledgePoints),
          source: QuestionSource.aiGenerated,
          answerSource: AnswerSource.aiInferred,
          aiEnriched: true,
          inBank: saveAiToBank,
          contentHash: computeContentHash(
            type: candidate.type,
            stem: candidate.stem.trim(),
            options: candidate.options,
          ),
          createdAt: now,
          updatedAt: now,
        );
        questionsToInsert.add(question);
        orderedQuestions.add(question);
      } else {
        final existingId = candidate.existingQuestionId;
        if (existingId == null || existingId.isEmpty) continue;
        final existing = existingLocalById[existingId];
        if (existing != null && existing.isPlayable) {
          orderedQuestions.add(existing);
        }
      }
    }

    if (orderedQuestions.isEmpty) {
      throw StateError('所选题目均不可用或已被删除，无法创建练习试卷');
    }

    if (questionsToInsert.isNotEmpty) {
      if (saveAiToBank) {
        final dateLabel = _formatDateLabel(now);
        await questionRepo.createPack(
          QuestionPack(
            id: aiPackId,
            name: 'AI 同类题强化（$dateLabel）',
            sourceType: QuestionSource.aiGenerated.storageValue,
            createdAt: now,
          ),
        );
      }
      await questionRepo.insertQuestions(questionsToInsert);
    }

    final paper = await examEngine.createPaperFromQuestions(
      title: '同类题强化训练',
      questions: orderedQuestions,
      settings: settings,
      shuffleQuestions: false,
      shuffleOptions: settings.defaultShuffleOptions,
    );
    await examRepo.savePaper(paper);
    return paper;
  }

  /// Calls AI to dissect the user's misconception and distracting options for
  /// [question], caching the result in `mistake_records.ai_deep_analysis` when
  /// a mistake record exists.
  Future<String> generateAndCacheDeepAnalysis({
    required Question question,
    required MistakeRecord? mistake,
    required AppSettings settings,
  }) async {
    final modules = await questionRepo.getModules();
    final moduleName = modules
        .where((m) => m.id == question.moduleId)
        .map((m) => m.name)
        .firstOrNull ??
        DatabaseHelper.fallbackModuleName;

    final userPrompt = _buildDeepAnalysisUserPrompt(
      question: question,
      mistake: mistake,
      moduleName: moduleName,
    );

    final rawReply = await aiClient.chatCompletion(
      settings: settings,
      systemPrompt: _deepAnalysisSystemPrompt,
      userPrompt: userPrompt,
      temperature: 0.3,
    );

    final analysis = rawReply.trim();
    if (analysis.isEmpty) {
      throw const AiClientException('AI 返回的深度解析为空');
    }

    final targetMistake =
        mistake ?? await mistakeRepo.getByQuestionId(question.id);
    if (targetMistake != null) {
      await mistakeRepo.cacheAiAnalysis(question.id, analysis);
    }

    return analysis;
  }

  // --- Prompt Builders ---

  String _buildSimilarQuestionsUserPrompt({
    required SimilarQuestionRequest request,
    required List<Question> sourceQuestions,
    required Map<String, MistakeRecord?> mistakesByQuestionId,
    required List<String> anchorKnowledgePoints,
    required List<PoliticsModule> modules,
    required Map<String, PoliticsModule> moduleById,
  }) {
    final requestedCount = request.count.clamp(1, 30);
    final buffer = StringBuffer();
    buffer.writeln('请严格基于以下源错题及其知识点，生成 $requestedCount 道同类强化选择题。');
    buffer.writeln();
    buffer.writeln('【出题要求】');
    buffer.writeln('- 题型偏好：${_describeTypePreference(request.typePreference)}');
    buffer.writeln('- 难度要求：${request.difficulty.label}');
    if (request.quickTags.isNotEmpty) {
      final tags = _dedupePreserveOrder(request.quickTags);
      if (tags.isNotEmpty) {
        buffer.writeln('- 快捷偏好标签：${tags.join('、')}');
      }
    }
    if (request.customPrompt.trim().isNotEmpty) {
      buffer.writeln('- 用户自定义要求：${request.customPrompt.trim()}');
    }
    if (anchorKnowledgePoints.isNotEmpty) {
      buffer.writeln('- 锚定目标知识点（仅限围绕以下知识点）：${anchorKnowledgePoints.join('、')}');
    } else {
      buffer.writeln('- 锚定目标知识点：仅限围绕下方源错题本身涉及的考点');
    }
    buffer.writeln(
      '- 可用模块名称：${modules.map((m) => m.name).join('、')}',
    );
    buffer.writeln();
    buffer.writeln('【源错题列表】');

    for (var i = 0; i < sourceQuestions.length; i++) {
      final q = sourceQuestions[i];
      final mistake = mistakesByQuestionId[q.id];
      final moduleName =
          moduleById[q.moduleId]?.name ?? DatabaseHelper.fallbackModuleName;
      final wrongChoicesText = (mistake != null && mistake.lastWrongChoices.isNotEmpty)
          ? mistake.lastWrongChoices.join(', ')
          : '未作答或无记录';
      final kpText = q.knowledgePoints.isNotEmpty
          ? _dedupePreserveOrder(q.knowledgePoints).join('、')
          : '未标注';

      buffer.writeln('--- 源错题 ${i + 1} ---');
      buffer.writeln('题型：${q.type.label}（${q.type.storageValue}）');
      buffer.writeln('模块：$moduleName');
      buffer.writeln('知识点：$kpText');
      buffer.writeln('题干：${q.stem}');
      for (final opt in q.options) {
        buffer.writeln('${opt.key}. ${opt.text}');
      }
      buffer.writeln('正确答案：${q.correctAnswers.join(', ')}');
      buffer.writeln('用户上次错选：$wrongChoicesText');
      if (q.explanation.trim().isNotEmpty) {
        buffer.writeln('原解析：${q.explanation.trim()}');
      }
      if (mistake != null && mistake.note.trim().isNotEmpty) {
        buffer.writeln('用户笔记：${mistake.note.trim()}');
      }
      buffer.writeln();
    }

    buffer.writeln('请严格只返回 JSON 对象 {"items": [...]}，确保所有答案均位于对应选项 key 之中。');
    return buffer.toString();
  }

  String _buildDeepAnalysisUserPrompt({
    required Question question,
    required MistakeRecord? mistake,
    required String moduleName,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('请对以下错题进行深度剖析，严格基于题目本身与已标注知识点，不要联网搜索或引入外部考纲知识点：');
    buffer.writeln();
    buffer.writeln('题型：${question.type.label}');
    buffer.writeln('模块：$moduleName');
    if (question.knowledgePoints.isNotEmpty) {
      buffer.writeln(
        '知识点：${_dedupePreserveOrder(question.knowledgePoints).join('、')}',
      );
    }
    buffer.writeln('题干：${question.stem}');
    for (final opt in question.options) {
      buffer.writeln('${opt.key}. ${opt.text}');
    }
    buffer.writeln('正确答案：${question.correctAnswers.join(', ')}');
    final wrongChoices = mistake?.lastWrongChoices ?? const <String>[];
    buffer.writeln(
      '用户上次错选：${wrongChoices.isEmpty ? '未作答或无记录' : wrongChoices.join(', ')}',
    );
    if (question.explanation.trim().isNotEmpty) {
      buffer.writeln('现有解析：${question.explanation.trim()}');
    }
    if (mistake != null && mistake.note.trim().isNotEmpty) {
      buffer.writeln('用户笔记：${mistake.note.trim()}');
    }
    return buffer.toString();
  }

  String _describeTypePreference(SimilarTypePreference pref) {
    return switch (pref) {
      SimilarTypePreference.matchMistakes => '自动匹配源错题题型比例',
      SimilarTypePreference.singleOnly => '仅生成单选题（single）',
      SimilarTypePreference.multipleOnly => '仅生成多选题（multiple）',
      SimilarTypePreference.mixed => '混合生成单选题（single）与多选题（multiple）',
    };
  }

  String _composeSessionPromptSummary(SimilarQuestionRequest request) {
    final parts = <String>[];
    final tags = _dedupePreserveOrder(request.quickTags);
    if (tags.isNotEmpty) {
      parts.add(tags.join('、'));
    }
    final custom = request.customPrompt.trim();
    if (custom.isNotEmpty) {
      parts.add(custom);
    }
    return parts.join('；');
  }

  // --- AI Response Parsing ---

  List<Map<String, dynamic>> _extractCandidateMaps(dynamic decoded) {
    final List<dynamic> list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map<String, dynamic>) {
      final rawList =
          decoded['items'] ?? decoded['questions'] ?? decoded['candidates'];
      if (rawList is List) {
        list = rawList;
      } else {
        throw const AiClientException(
          'AI 返回的 JSON 缺少 items/questions 列表',
          isRetryable: false,
        );
      }
    } else {
      throw const AiClientException(
        'AI 返回的 JSON 结构不符合预期',
        isRetryable: false,
      );
    }

    return [
      for (final entry in list)
        if (entry is Map) Map<String, dynamic>.from(entry),
    ];
  }

  SimilarCandidate? _parseAiCandidate(
    Map<String, dynamic> raw, {
    required List<PoliticsModule> modules,
    required PoliticsModule fallbackModule,
    required List<String> anchorKnowledgePoints,
  }) {
    final stem = (raw['stem'] ?? '').toString().trim();
    if (stem.isEmpty) return null;

    final options = _parseOptions(raw['options']);
    if (options.length < 2) return null;

    final optionKeys = {for (final o in options) o.key};
    final rawAnswers = raw['correctAnswers'] ?? raw['answers'] ?? raw['answer'];
    final normalizedAnswers = _parseRawAnswers(rawAnswers)
        .where(optionKeys.contains)
        .toList();
    if (normalizedAnswers.isEmpty) return null;

    final rawType = (raw['type'] ?? '').toString().trim().toLowerCase();
    final type = _parseCandidateType(rawType, normalizedAnswers.length);
    if (type == null) return null;

    final explanation = (raw['explanation'] ?? '').toString().trim();
    final rawModuleName = (raw['moduleName'] ?? raw['module'] ?? '').toString().trim();
    final matchedModule = _matchModuleByName(rawModuleName, modules) ?? fallbackModule;

    final rawTargetKp = (raw['targetKnowledgePoint'] ?? '').toString().trim();
    final parsedKps = _parseKnowledgePoints(raw['knowledgePoints']);
    final String targetKp;
    final List<String> knowledgePoints;
    if (anchorKnowledgePoints.isNotEmpty) {
      final canonicalByNorm = <String, String>{};
      for (final anchor in anchorKnowledgePoints) {
        final trimmed = anchor.trim();
        final norm = _normalizeKp(trimmed);
        if (norm.isNotEmpty) {
          canonicalByNorm.putIfAbsent(norm, () => trimmed);
        }
      }
      final anchoredTarget = canonicalByNorm[_normalizeKp(rawTargetKp)];
      final anchoredKps = _dedupePreserveOrder([
        for (final kp in parsedKps) ?canonicalByNorm[_normalizeKp(kp)],
      ]);
      targetKp = anchoredTarget ??
          (anchoredKps.isNotEmpty
              ? anchoredKps.first
              : anchorKnowledgePoints.first);
      knowledgePoints = _mergeKnowledgePoints(anchoredKps, targetKp);
    } else {
      targetKp = rawTargetKp.isNotEmpty
          ? rawTargetKp
          : (parsedKps.isNotEmpty ? parsedKps.first : '');
      knowledgePoints = _mergeKnowledgePoints(parsedKps, targetKp);
    }
    final similarityReason = (raw['similarityReason'] ?? '').toString().trim();

    return SimilarCandidate(
      id: 'cand_${_uuid.v4()}',
      source: QuestionSource.aiGenerated.storageValue,
      existingQuestionId: null,
      type: type,
      stem: stem,
      options: List<QuestionOption>.unmodifiable(options),
      correctAnswers: List<String>.unmodifiable(normalizedAnswers),
      explanation: explanation,
      moduleId: matchedModule.id,
      moduleName: matchedModule.name,
      targetKnowledgePoint: targetKp,
      similarityReason: similarityReason,
      knowledgePoints: List<String>.unmodifiable(knowledgePoints),
      selected: true,
    );
  }

  static const Set<String> _singleTypeAliases = {
    'single',
    'single_choice',
    '单选',
    '单选题',
    '单项选择',
    '单项选择题',
  };

  static const Set<String> _multipleTypeAliases = {
    'multiple',
    'multi',
    'multiple_choice',
    '多选',
    '多选题',
    '多项选择',
    '多项选择题',
  };

  QuestionType? _parseCandidateType(String rawType, int answerCount) {
    if (rawType.isEmpty) {
      return answerCount > 1 ? QuestionType.multiple : QuestionType.single;
    }
    if (_multipleTypeAliases.contains(rawType)) {
      return QuestionType.multiple;
    }
    if (_singleTypeAliases.contains(rawType)) {
      return answerCount > 1 ? QuestionType.multiple : QuestionType.single;
    }
    return null;
  }

  List<QuestionOption> _parseOptions(dynamic rawOptions) {
    if (rawOptions is! List) return const [];
    final options = <QuestionOption>[];
    final seenKeys = <String>{};

    for (var i = 0; i < rawOptions.length; i++) {
      final entry = rawOptions[i];
      String key = '';
      String text = '';

      if (entry is Map) {
        final map = Map<String, dynamic>.from(entry);
        final rawKey = (map['key'] ?? map['label'] ?? '').toString();
        final parsedKeys = parseAnswerString(rawKey);
        key = parsedKeys.isNotEmpty ? parsedKeys.first : '';
        text = (map['text'] ?? map['content'] ?? '').toString().trim();
      } else if (entry is String) {
        final trimmed = entry.trim();
        final match = RegExp(r'^([A-Ha-hＡ-Ｈａ-ｈ])\s*[.、:：\)]\s*(.+)$')
            .firstMatch(trimmed);
        if (match != null) {
          final parsedKeys = parseAnswerString(match.group(1)!);
          key = parsedKeys.isNotEmpty ? parsedKeys.first : '';
          text = match.group(2)!.trim();
        } else {
          text = trimmed;
        }
      }

      if (key.isEmpty && i < 8) {
        key = String.fromCharCode(0x41 + i);
      }
      if (key.isEmpty || text.isEmpty || !seenKeys.add(key)) {
        continue;
      }
      options.add(QuestionOption(key: key, text: text));
    }

    return options;
  }

  List<String> _parseRawAnswers(dynamic raw) {
    if (raw is List) {
      return normalizeAnswers(raw.map((e) => e.toString()));
    }
    if (raw is String) {
      return parseAnswerString(raw);
    }
    return const [];
  }

  List<String> _parseKnowledgePoints(dynamic raw) {
    if (raw is List) {
      return _dedupePreserveOrder(raw.map((e) => e.toString()));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return _dedupePreserveOrder(raw.split(RegExp(r'[,，、;；]')));
    }
    return const [];
  }

  // --- Local Matcher Scoring ---

  _ScoredLocalMatch? _scoreLocalQuestion({
    required Question question,
    required List<String> targetKnowledgePoints,
    required Set<String> sourceModuleIds,
    required Map<String, String> moduleNames,
  }) {
    final candKps = _dedupePreserveOrder(question.knowledgePoints);
    final exactMatches = <String>[];
    final fuzzyMatches = <String>[];

    for (final target in targetKnowledgePoints) {
      final normTarget = _normalizeKp(target);
      if (normTarget.isEmpty) continue;

      String? exactHit;
      String? fuzzyHit;
      for (final cand in candKps) {
        final normCand = _normalizeKp(cand);
        if (normCand.isEmpty) continue;
        if (normCand == normTarget) {
          exactHit = target;
          break;
        }
        if (fuzzyHit == null && _isFuzzyKpMatch(normTarget, normCand)) {
          fuzzyHit = cand;
        }
      }

      if (exactHit != null) {
        exactMatches.add(exactHit);
      } else if (fuzzyHit != null) {
        fuzzyMatches.add(fuzzyHit);
      }
    }

    final sameModule = sourceModuleIds.contains(question.moduleId);
    final score = exactMatches.length * _exactKnowledgePointWeight +
        fuzzyMatches.length * _fuzzyKnowledgePointWeight +
        (sameModule ? _sameModuleWeight : 0);

    if (score <= 0) return null;

    final moduleName =
        moduleNames[question.moduleId] ?? DatabaseHelper.fallbackModuleName;
    final targetKp = exactMatches.isNotEmpty
        ? exactMatches.first
        : (fuzzyMatches.isNotEmpty
            ? fuzzyMatches.first
            : (candKps.isNotEmpty ? candKps.first : ''));

    final uniqueFuzzy = _dedupePreserveOrder(fuzzyMatches);
    final String reason;
    if (exactMatches.isNotEmpty) {
      reason = '同考点：${exactMatches.join('、')}${sameModule ? '（同模块）' : ''}';
    } else if (uniqueFuzzy.isNotEmpty) {
      reason = '相近考点：${uniqueFuzzy.join('、')}${sameModule ? '（同模块）' : ''}';
    } else {
      reason = '同模块：$moduleName';
    }

    final candidate = SimilarCandidate(
      id: 'local_${question.id}',
      source: question.source.storageValue,
      existingQuestionId: question.id,
      type: question.type,
      stem: question.stem,
      options: question.options,
      correctAnswers: normalizeAnswers(question.correctAnswers),
      explanation: question.explanation,
      moduleId: question.moduleId,
      moduleName: moduleName,
      targetKnowledgePoint: targetKp,
      similarityReason: reason,
      knowledgePoints: candKps,
      selected: true,
    );

    return _ScoredLocalMatch(
      question: question,
      candidate: candidate,
      score: score,
      exactMatches: exactMatches,
      fuzzyMatches: uniqueFuzzy,
    );
  }

  bool _isFuzzyKpMatch(String a, String b) {
    if (a.length < 2 || b.length < 2) return false;
    if (a.contains(b) || b.contains(a)) return true;
    if (a.length < 3 || b.length < 3) return false;

    final bigramsA = _charBigrams(a);
    final bigramsB = _charBigrams(b);
    if (bigramsA.isEmpty || bigramsB.isEmpty) return false;

    var intersection = 0;
    for (final bg in bigramsA) {
      if (bigramsB.contains(bg)) {
        intersection++;
      }
    }
    final union = bigramsA.length + bigramsB.length - intersection;
    return union > 0 && (intersection / union) >= 0.5;
  }

  Set<String> _charBigrams(String input) {
    final compact = input.replaceAll(RegExp(r'\s+'), '');
    if (compact.length < 2) return const {};
    final result = <String>{};
    for (var i = 0; i < compact.length - 1; i++) {
      result.add(compact.substring(i, i + 2));
    }
    return result;
  }

  String _normalizeKp(String raw) {
    return raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  // --- Shared Helpers ---

  List<String> _collectAnchorKnowledgePoints({
    required List<Question> sourceQuestions,
    required List<String> requestedKnowledgePoints,
  }) {
    return _dedupePreserveOrder([
      ...requestedKnowledgePoints,
      for (final q in sourceQuestions) ...q.knowledgePoints,
    ]);
  }

  List<String> _mergeKnowledgePoints(
    List<String> existing,
    String targetKp,
  ) {
    return _dedupePreserveOrder([
      if (targetKp.trim().isNotEmpty) targetKp.trim(),
      ...existing,
    ]);
  }

  List<String> _dedupePreserveOrder(Iterable<String> items) {
    final seen = <String>{};
    final result = <String>[];
    for (final item in items) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        result.add(trimmed);
      }
    }
    return result;
  }

  PoliticsModule? _matchModuleByName(
    String rawName,
    List<PoliticsModule> modules,
  ) {
    final needle = rawName.trim().toLowerCase();
    if (needle.isEmpty) return null;
    for (final m in modules) {
      if (m.name.trim().toLowerCase() == needle) return m;
    }
    PoliticsModule? best;
    var bestLen = 0;
    for (final m in modules) {
      final name = m.name.trim().toLowerCase();
      if (name.isEmpty) continue;
      if (needle.contains(name) || name.contains(needle)) {
        if (name.length > bestLen) {
          bestLen = name.length;
          best = m;
        }
      }
    }
    return best;
  }

  PoliticsModule _fallbackModule(List<PoliticsModule> modules) {
    for (final m in modules) {
      if (m.id == DatabaseHelper.fallbackModuleId ||
          m.name == DatabaseHelper.fallbackModuleName) {
        return m;
      }
    }
    return DatabaseHelper.defaultModules.last;
  }

  String _resolveCandidateModuleId({
    required String moduleId,
    required String moduleName,
    required List<PoliticsModule> modules,
    required Map<String, PoliticsModule> moduleById,
    required PoliticsModule fallbackModule,
  }) {
    final trimmedId = moduleId.trim();
    if (trimmedId.isNotEmpty && moduleById.containsKey(trimmedId)) {
      return trimmedId;
    }
    final matched = _matchModuleByName(moduleName, modules);
    return matched?.id ?? fallbackModule.id;
  }

  String _formatDateLabel(int millis) {
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$mm-$dd';
  }
}

class _ScoredLocalMatch {
  const _ScoredLocalMatch({
    required this.question,
    required this.candidate,
    required this.score,
    required this.exactMatches,
    required this.fuzzyMatches,
  });

  final Question question;
  final SimilarCandidate candidate;
  final int score;
  final List<String> exactMatches;
  final List<String> fuzzyMatches;
}
