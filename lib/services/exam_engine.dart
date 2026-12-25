import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../data/database_helper.dart';
import '../data/exam_repository.dart';
import '../data/mistake_repository.dart';
import '../data/question_repository.dart';
import '../models/app_settings.dart';
import '../models/exam.dart';
import '../models/mistake.dart';
import '../models/question.dart';

/// Result returned when generating a simulation or custom exam paper.
@immutable
class GeneratedExamResult {
  const GeneratedExamResult({
    required this.paper,
    this.notice,
  });

  final ExamPaper paper;

  /// Non-null Chinese message when the paper was scaled down or empty due to
  /// insufficient playable questions matching the filter.
  final String? notice;
}

/// Result returned by [ExamEngine.submitExam] after grading and persisting
/// mistake state transitions.
@immutable
class ExamSubmissionResult {
  const ExamSubmissionResult({
    required this.submittedPaper,
    required this.breakdown,
    required this.wrongQuestionIds,
    required this.newlyMasteredQuestionIds,
  });

  final ExamPaper submittedPaper;
  final ExamScoreBreakdown breakdown;

  /// Question IDs that were answered incorrectly or left unanswered.
  final List<String> wrongQuestionIds;

  /// Active mistake question IDs that reached `autoMasterThreshold` and
  /// transitioned to [MistakeStatus.mastered] during this submission.
  final List<String> newlyMasteredQuestionIds;
}

/// Offline exam generator, strict MCQ grader, and mistake state machine.
///
/// User answers inside [ExamPaper.answers] are keyed by `questionId` using
/// canonical original option keys (e.g. `option.key`), never display slots.
/// Callers persist in-progress papers via [ExamRepository.savePaper] when
/// starting or pausing a session; [submitExam] persists the final submitted
/// paper and updates `mistake_records`.
class ExamEngine {
  ExamEngine({
    required this.questionRepo,
    required this.examRepo,
    required this.mistakeRepo,
    Uuid? uuid,
    int Function()? nowMillis,
  })  : _uuid = uuid ?? const Uuid(),
        _nowMillis = nowMillis ?? _defaultNowMillis;

  static const int simulationSingleCount = 16;
  static const int simulationMultipleCount = 17;

  final QuestionRepository questionRepo;
  final ExamRepository examRepo;
  final MistakeRepository mistakeRepo;
  final Uuid _uuid;
  final int Function() _nowMillis;

  static int _defaultNowMillis() => DateTime.now().millisecondsSinceEpoch;

  /// Generates a standard simulation exam (16 single + 17 multiple) from
  /// playable formal bank questions (`in_bank = 1`, `answerSource != missing`).
  /// Scales gracefully with a Chinese notice if fewer questions are available.
  Future<GeneratedExamResult> generateSimulationExam({
    required AppSettings settings,
    Random? random,
  }) {
    final config = ExamConfig(
      strategy: ExamSelectionStrategy.all,
      verifiedOnly: false,
      singleCount: simulationSingleCount,
      multipleCount: simulationMultipleCount,
      singleScore: settings.defaultSingleScore,
      multipleScore: settings.defaultMultiScore,
      shuffleQuestions: true,
      shuffleOptions: settings.defaultShuffleOptions,
    );
    return generateCustomExam(
      config: config,
      title: '仿真模拟考试',
      random: random,
    );
  }

  /// Generates a custom exam paper according to [config], embedding immutable
  /// [ExamItemSnapshot] entries so subsequent edits or deletions never alter
  /// historical exams.
  ///
  /// General strategies (`all`, `unseenFirst`, `unseenOnly`) query the formal
  /// bank only (`in_bank = 1`). Mistake-targeted strategies
  /// (`activeMistakesOnly`, `mistakeFirst`) also include ephemeral
  /// (`in_bank = 0`) questions that have an active mistake record.
  ///
  /// When [ExamConfig.verifiedOnly] is true, unreviewed AI-inferred questions
  /// ([AnswerSource.aiInferred]) are excluded while [AnswerSource.provided] and
  /// [AnswerSource.verified] remain eligible.
  Future<GeneratedExamResult> generateCustomExam({
    required ExamConfig config,
    required String title,
    Random? random,
  }) async {
    final rng = random ?? Random();
    final targetSingle = max(0, config.singleCount);
    final targetMulti = max(0, config.multipleCount);
    final normalizedKps = config.knowledgePoints
        .map((kp) => kp.trim())
        .where((kp) => kp.isNotEmpty)
        .toSet();

    final pools = await _loadCandidatePools(config, normalizedKps);

    final selectedSingles = _pickByType(
      primary: pools.primary,
      fallback: pools.fallback,
      type: QuestionType.single,
      target: targetSingle,
      shuffle: config.shuffleQuestions,
      rng: rng,
    );
    final selectedMultiples = _pickByType(
      primary: pools.primary,
      fallback: pools.fallback,
      type: QuestionType.multiple,
      target: targetMulti,
      shuffle: config.shuffleQuestions,
      rng: rng,
    );

    final moduleNames = await _loadModuleNames();
    final selectedQuestions = <Question>[
      ...selectedSingles,
      ...selectedMultiples,
    ];
    final items = [
      for (final q in selectedQuestions)
        _buildSnapshot(
          q,
          moduleNames: moduleNames,
          score: q.type == QuestionType.single
              ? config.singleScore
              : config.multipleScore,
          shuffleOptions: config.shuffleOptions,
          rng: rng,
        ),
    ];

    final maxScore = items.fold<double>(0.0, (sum, item) => sum + item.score);
    final paper = ExamPaper(
      id: 'exam_${_uuid.v4()}',
      title: title,
      config: config,
      items: items,
      answers: const {},
      flaggedIds: const [],
      status: ExamPaperStatus.inProgress,
      totalScore: 0.0,
      maxScore: maxScore,
      elapsedSeconds: 0,
      createdAt: _nowMillis(),
    );

    final notice = _buildScalingNotice(
      actualSingle: selectedSingles.length,
      targetSingle: targetSingle,
      actualMulti: selectedMultiples.length,
      targetMulti: targetMulti,
      totalSelected: items.length,
    );

    return GeneratedExamResult(paper: paper, notice: notice);
  }

  /// Creates an exam paper directly from caller-selected [questions] (such as
  /// selected mistakes or selected AI similar candidates, including
  /// `in_bank = 0` ephemeral questions). Duplicates and unplayable questions
  /// are omitted.
  Future<ExamPaper> createPaperFromQuestions({
    required String title,
    required List<Question> questions,
    required AppSettings settings,
    bool shuffleQuestions = false,
    bool shuffleOptions = false,
    Random? random,
  }) async {
    final rng = random ?? Random();
    final seenIds = <String>{};
    final eligible = <Question>[];
    for (final q in questions) {
      if (q.isPlayable && seenIds.add(q.id)) {
        eligible.add(q);
      }
    }
    if (shuffleQuestions) {
      eligible.shuffle(rng);
    }

    final moduleNames = await _loadModuleNames();
    final items = [
      for (final q in eligible)
        _buildSnapshot(
          q,
          moduleNames: moduleNames,
          score: q.type == QuestionType.single
              ? settings.defaultSingleScore
              : settings.defaultMultiScore,
          shuffleOptions: shuffleOptions,
          rng: rng,
        ),
    ];

    final singleCount =
        items.where((i) => i.type == QuestionType.single).length;
    final multipleCount =
        items.where((i) => i.type == QuestionType.multiple).length;
    final maxScore = items.fold<double>(0.0, (sum, item) => sum + item.score);

    final config = ExamConfig(
      strategy: ExamSelectionStrategy.all,
      singleCount: singleCount,
      multipleCount: multipleCount,
      singleScore: settings.defaultSingleScore,
      multipleScore: settings.defaultMultiScore,
      shuffleQuestions: shuffleQuestions,
      shuffleOptions: shuffleOptions,
    );

    return ExamPaper(
      id: 'exam_${_uuid.v4()}',
      title: title,
      config: config,
      items: items,
      answers: const {},
      flaggedIds: const [],
      status: ExamPaperStatus.inProgress,
      totalScore: 0.0,
      maxScore: maxScore,
      elapsedSeconds: 0,
      createdAt: _nowMillis(),
    );
  }

  /// Pure strict grader over embedded [ExamItemSnapshot] records.
  ///
  /// Both expected and user answers are normalized (full-width letters, case,
  /// duplicates, sorting) before exact-set comparison. Partial, extra, wrong,
  /// and unanswered responses all receive 0 points.
  ExamScoreBreakdown gradeSnapshots(ExamPaper paper) {
    var totalScore = 0.0;
    var maxScore = 0.0;
    var correctCount = 0;
    var wrongCount = 0;
    var unansweredCount = 0;

    var singleCorrect = 0;
    var singleTotal = 0;
    var singleScore = 0.0;
    var singleMaxScore = 0.0;

    var multipleCorrect = 0;
    var multipleTotal = 0;
    var multipleScore = 0.0;
    var multipleMaxScore = 0.0;

    final moduleStats = <String, _AccuracyCounter>{};
    final kpStats = <String, _AccuracyCounter>{};
    final itemResults = <String, bool>{};

    for (final item in paper.items) {
      final expected = normalizeAnswers(item.correctAnswers);
      final user = normalizeAnswers(paper.answers[item.questionId] ?? const []);
      final isUnanswered = user.isEmpty;
      final isCorrect =
          !isUnanswered && expected.isNotEmpty && listEquals(user, expected);

      maxScore += item.score;
      itemResults[item.questionId] = isCorrect;

      if (isCorrect) {
        correctCount++;
        totalScore += item.score;
      } else if (isUnanswered) {
        unansweredCount++;
      } else {
        wrongCount++;
      }

      if (item.type == QuestionType.single) {
        singleTotal++;
        singleMaxScore += item.score;
        if (isCorrect) {
          singleCorrect++;
          singleScore += item.score;
        }
      } else {
        multipleTotal++;
        multipleMaxScore += item.score;
        if (isCorrect) {
          multipleCorrect++;
          multipleScore += item.score;
        }
      }

      final modName = item.moduleName.trim().isEmpty
          ? DatabaseHelper.fallbackModuleName
          : item.moduleName.trim();
      moduleStats.putIfAbsent(modName, _AccuracyCounter.new).record(isCorrect);

      final uniqueKps = item.knowledgePoints
          .map((kp) => kp.trim())
          .where((kp) => kp.isNotEmpty)
          .toSet();
      for (final kp in uniqueKps) {
        kpStats.putIfAbsent(kp, _AccuracyCounter.new).record(isCorrect);
      }
    }

    return ExamScoreBreakdown(
      totalScore: totalScore,
      maxScore: maxScore,
      totalCount: paper.items.length,
      correctCount: correctCount,
      wrongCount: wrongCount,
      unansweredCount: unansweredCount,
      singleCorrect: singleCorrect,
      singleTotal: singleTotal,
      singleScore: singleScore,
      singleMaxScore: singleMaxScore,
      multipleCorrect: multipleCorrect,
      multipleTotal: multipleTotal,
      multipleScore: multipleScore,
      multipleMaxScore: multipleMaxScore,
      moduleAccuracies: _sortedAccuracies(moduleStats),
      knowledgePointAccuracies: _sortedAccuracies(kpStats),
      itemResults: itemResults,
    );
  }

  /// Grades [paper], persists it with [ExamPaperStatus.submitted], and
  /// applies mistake-book state transitions:
  /// - Wrong or unanswered -> `wrongCount + 1`, `correctStreak = 0`,
  ///   `status = active` (reactivates previously mastered mistakes).
  /// - Active mistake answered correctly -> `correctStreak + 1`; transitions
  ///   to [MistakeStatus.mastered] when `autoMasterThreshold > 0` and
  ///   `correctStreak >= autoMasterThreshold`.
  ///
  /// Throws [StateError] if [paper] (or its persisted record) is already
  /// submitted.
  Future<ExamSubmissionResult> submitExam({
    required ExamPaper paper,
    required AppSettings settings,
  }) async {
    if (paper.status == ExamPaperStatus.submitted) {
      throw StateError('该试卷已交卷，请勿重复提交');
    }
    final persisted = await examRepo.getPaperById(paper.id);
    if (persisted?.status == ExamPaperStatus.submitted) {
      throw StateError('该试卷已交卷，请勿重复提交');
    }

    final breakdown = gradeSnapshots(paper);
    final normalizedAnswers = <String, List<String>>{};
    for (final entry in paper.answers.entries) {
      final normalized = normalizeAnswers(entry.value);
      if (normalized.isNotEmpty) {
        normalizedAnswers[entry.key] = normalized;
      }
    }

    final now = _nowMillis();
    final submittedPaper = paper.copyWith(
      answers: normalizedAnswers,
      status: ExamPaperStatus.submitted,
      totalScore: breakdown.totalScore,
      maxScore: breakdown.maxScore,
      submittedAt: now,
    );

    await examRepo.savePaper(submittedPaper);

    final existingQuestions = await questionRepo.getQuestionsByIds(
      paper.items.map((i) => i.questionId),
    );
    final existingQuestionIds = {for (final q in existingQuestions) q.id};

    final wrongQuestionIds = <String>[];
    final newlyMasteredQuestionIds = <String>[];
    final processedIds = <String>{};

    for (final item in paper.items) {
      final qId = item.questionId;
      if (!processedIds.add(qId)) continue;

      final isCorrect = breakdown.itemResults[qId] ?? false;
      final userChoices = normalizedAnswers[qId] ?? const <String>[];
      final existing = await mistakeRepo.getByQuestionId(qId);

      if (!isCorrect) {
        wrongQuestionIds.add(qId);
        // Guard against FK violation if a question was deleted mid-exam.
        if (!existingQuestionIds.contains(qId)) continue;

        final updated = existing == null
            ? MistakeRecord(
                questionId: qId,
                wrongCount: 1,
                correctStreak: 0,
                lastWrongChoices: userChoices,
                status: MistakeStatus.active,
                note: '',
                aiDeepAnalysis: '',
                firstWrongAt: now,
                lastWrongAt: now,
              )
            : existing.copyWith(
                wrongCount: existing.wrongCount + 1,
                correctStreak: 0,
                lastWrongChoices: userChoices,
                status: MistakeStatus.active,
                lastWrongAt: now,
              );
        await mistakeRepo.upsertRecord(updated);
      } else if (existing != null && existing.status == MistakeStatus.active) {
        final nextStreak = existing.correctStreak + 1;
        final shouldMaster = settings.autoMasterThreshold > 0 &&
            nextStreak >= settings.autoMasterThreshold;
        final updated = existing.copyWith(
          correctStreak: nextStreak,
          status: shouldMaster ? MistakeStatus.mastered : MistakeStatus.active,
        );
        await mistakeRepo.upsertRecord(updated);
        if (shouldMaster) {
          newlyMasteredQuestionIds.add(qId);
        }
      }
    }

    return ExamSubmissionResult(
      submittedPaper: submittedPaper,
      breakdown: breakdown,
      wrongQuestionIds: wrongQuestionIds,
      newlyMasteredQuestionIds: newlyMasteredQuestionIds,
    );
  }

  Future<({List<Question> primary, List<Question> fallback})>
      _loadCandidatePools(
    ExamConfig config,
    Set<String> normalizedKps,
  ) async {
    bool matches(Question q) => _matchesFilters(q, config, normalizedKps);

    switch (config.strategy) {
      case ExamSelectionStrategy.activeMistakesOnly:
        final active = await _loadActiveMistakeQuestions(config, matches);
        return (primary: active, fallback: const <Question>[]);

      case ExamSelectionStrategy.mistakeFirst:
        final active = await _loadActiveMistakeQuestions(config, matches);
        final activeIds = {for (final q in active) q.id};
        final formal = await _loadFormalBankQuestions(config, matches);
        final rest = formal.where((q) => !activeIds.contains(q.id)).toList();
        return (primary: active, fallback: rest);

      case ExamSelectionStrategy.unseenOnly:
        final practicedIds = await examRepo.getPracticedQuestionIds();
        final formal = await _loadFormalBankQuestions(config, matches);
        final unseen =
            formal.where((q) => !practicedIds.contains(q.id)).toList();
        return (primary: unseen, fallback: const <Question>[]);

      case ExamSelectionStrategy.unseenFirst:
        final practicedIds = await examRepo.getPracticedQuestionIds();
        final formal = await _loadFormalBankQuestions(config, matches);
        final unseen = <Question>[];
        final seen = <Question>[];
        for (final q in formal) {
          if (practicedIds.contains(q.id)) {
            seen.add(q);
          } else {
            unseen.add(q);
          }
        }
        return (primary: unseen, fallback: seen);

      case ExamSelectionStrategy.all:
        final formal = await _loadFormalBankQuestions(config, matches);
        return (primary: formal, fallback: const <Question>[]);
    }
  }

  Future<List<Question>> _loadFormalBankQuestions(
    ExamConfig config,
    bool Function(Question) matches,
  ) async {
    final questions = await questionRepo.queryQuestions(
      inBankOnly: true,
      packId: config.packId,
      moduleId: config.moduleId,
      statusFilter: 'playable',
    );
    return questions.where(matches).toList();
  }

  Future<List<Question>> _loadActiveMistakeQuestions(
    ExamConfig config,
    bool Function(Question) matches,
  ) async {
    final records = await mistakeRepo.queryMistakes(
      MistakeFilter(
        status: MistakeStatus.active,
        moduleId: config.moduleId,
      ),
    );
    if (records.isEmpty) return const [];
    final questions = await questionRepo.getQuestionsByIds(
      records.map((r) => r.questionId),
    );
    return questions.where(matches).toList();
  }

  bool _matchesFilters(
    Question q,
    ExamConfig config,
    Set<String> normalizedKps,
  ) {
    if (!q.isPlayable) return false;
    final packId = config.packId;
    if (packId != null && packId.isNotEmpty && q.packId != packId) {
      return false;
    }
    final moduleId = config.moduleId;
    if (moduleId != null && moduleId.isNotEmpty && q.moduleId != moduleId) {
      return false;
    }
    if (config.verifiedOnly &&
        q.answerSource != AnswerSource.provided &&
        q.answerSource != AnswerSource.verified) {
      return false;
    }
    if (normalizedKps.isNotEmpty &&
        !q.knowledgePoints.any((kp) => normalizedKps.contains(kp.trim()))) {
      return false;
    }
    return true;
  }

  List<Question> _pickByType({
    required List<Question> primary,
    required List<Question> fallback,
    required QuestionType type,
    required int target,
    required bool shuffle,
    required Random rng,
  }) {
    if (target <= 0) return const [];

    final primaryOfType = primary.where((q) => q.type == type).toList();
    final fallbackOfType = fallback.where((q) => q.type == type).toList();

    if (shuffle) {
      primaryOfType.shuffle(rng);
      fallbackOfType.shuffle(rng);
    }

    final selected = <Question>[];
    final seenIds = <String>{};

    for (final q in primaryOfType) {
      if (selected.length >= target) break;
      if (seenIds.add(q.id)) {
        selected.add(q);
      }
    }
    for (final q in fallbackOfType) {
      if (selected.length >= target) break;
      if (seenIds.add(q.id)) {
        selected.add(q);
      }
    }
    return selected;
  }

  Future<Map<String, String>> _loadModuleNames() async {
    final modules = await questionRepo.getModules();
    return {for (final m in modules) m.id: m.name};
  }

  ExamItemSnapshot _buildSnapshot(
    Question q, {
    required Map<String, String> moduleNames,
    required double score,
    required bool shuffleOptions,
    required Random rng,
  }) {
    final optionOrder = [for (final opt in q.options) opt.key];
    if (shuffleOptions && optionOrder.length > 1) {
      optionOrder.shuffle(rng);
    }
    return ExamItemSnapshot(
      questionId: q.id,
      type: q.type,
      stem: q.stem,
      options: List<QuestionOption>.unmodifiable(q.options),
      optionOrder: List<String>.unmodifiable(optionOrder),
      correctAnswers:
          List<String>.unmodifiable(normalizeAnswers(q.correctAnswers)),
      explanation: q.explanation,
      moduleId: q.moduleId,
      moduleName: moduleNames[q.moduleId] ?? DatabaseHelper.fallbackModuleName,
      knowledgePoints: List<String>.unmodifiable(q.knowledgePoints),
      score: score,
      source: q.source,
      answerSource: q.answerSource,
      inBankAtCreation: q.inBank,
    );
  }

  String? _buildScalingNotice({
    required int actualSingle,
    required int targetSingle,
    required int actualMulti,
    required int targetMulti,
    required int totalSelected,
  }) {
    if (totalSelected == 0) {
      return '当前筛选条件下暂无可用题目（已自动排除缺答案或选项不足的题目）。';
    }
    final shortParts = <String>[];
    if (actualSingle < targetSingle) {
      shortParts.add('单选题 $actualSingle/$targetSingle');
    }
    if (actualMulti < targetMulti) {
      shortParts.add('多选题 $actualMulti/$targetMulti');
    }
    if (shortParts.isEmpty) return null;
    return '可用题目不足，已自动按现有题量组卷（共 $totalSelected 题）：${shortParts.join('，')}。';
  }

  List<TopicAccuracy> _sortedAccuracies(Map<String, _AccuracyCounter> stats) {
    final list = [
      for (final entry in stats.entries)
        TopicAccuracy(
          name: entry.key,
          correctCount: entry.value.correct,
          totalCount: entry.value.total,
        ),
    ];
    list.sort((a, b) {
      final byAcc = a.accuracy.compareTo(b.accuracy);
      if (byAcc != 0) return byAcc;
      final byTotal = b.totalCount.compareTo(a.totalCount);
      if (byTotal != 0) return byTotal;
      return a.name.compareTo(b.name);
    });
    return list;
  }
}

class _AccuracyCounter {
  int correct = 0;
  int total = 0;

  void record(bool isCorrect) {
    total++;
    if (isCorrect) {
      correct++;
    }
  }
}
