import 'package:flutter_test/flutter_test.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/ai_similar.dart';
import 'package:politics_quiz_app/models/import_job.dart';
import 'package:politics_quiz_app/models/app_settings.dart';

void main() {
  test('parseAnswerString normalizes full-width, lowercase, duplicates, and order', () {
    expect(parseAnswerString('Ｂ、ａ，A'), ['A', 'B']);
    expect(parseAnswerString(' d b c '), ['B', 'C', 'D']);
    expect(parseAnswerString(''), isEmpty);
    expect(parseAnswerString('1.ＢＡ'), ['A', 'B']);
    expect(parseAnswerString('ｈｇｆｅ'), ['E', 'F', 'G', 'H']);
  });

  test('normalizeAnswers merges, normalizes, deduplicates, and sorts entries', () {
    expect(normalizeAnswers(['ｄ', 'B', 'a', 'ＢＡ', '']), ['A', 'B', 'D']);
  });

  test('computeContentHash differentiates identical generic politics stems with different options', () {
    final h1 = computeContentHash(
      type: QuestionType.single,
      stem: '下列说法正确的是（  ）',
      options: const [
        QuestionOption(key: 'A', text: '实践是认识的来源'),
        QuestionOption(key: 'B', text: '认识先于实践'),
      ],
    );
    final h2 = computeContentHash(
      type: QuestionType.single,
      stem: '下列说法正确的是（）',
      options: const [
        QuestionOption(key: 'A', text: '矛盾具有普遍性'),
        QuestionOption(key: 'B', text: '矛盾只存在于自然界'),
      ],
    );
    final h1Reordered = computeContentHash(
      type: QuestionType.single,
      stem: '下列说法正确的是()',
      options: const [
        QuestionOption(key: 'A', text: '认识先于实践'),
        QuestionOption(key: 'B', text: '实践是认识的来源'),
      ],
    );
    final h1Multiple = computeContentHash(
      type: QuestionType.multiple,
      stem: '下列说法正确的是（）',
      options: const [
        QuestionOption(key: 'A', text: '实践是认识的来源'),
        QuestionOption(key: 'B', text: '认识先于实践'),
      ],
    );
    expect(h1, isNot(equals(h2)));
    expect(h1, equals(h1Reordered));
    expect(h1, isNot(equals(h1Multiple)));
    expect(h1.length, 64);
  });

  test('normalizeStemForWarning collapses bracket spacing and full-width punctuation', () {
    expect(
      normalizeStemForWarning('下列说法正确的是（  ）'),
      equals(normalizeStemForWarning('下列说法正确的是()')),
    );
    expect(
      normalizeStemForWarning('马克思认为：  实践是检验真理的标准。'),
      equals(normalizeStemForWarning('马克思认为:实践是检验真理的标准。')),
    );
  });

  test('Question.isPlayable excludes missing answers or fewer than 2 options', () {
    final missingAns = Question(
      id: 'q1',
      packId: 'p1',
      type: QuestionType.single,
      stem: '题干',
      options: const [
        QuestionOption(key: 'A', text: '一'),
        QuestionOption(key: 'B', text: '二'),
      ],
      correctAnswers: const [],
      explanation: '',
      moduleId: 'm1',
      knowledgePoints: const [],
      source: QuestionSource.imported,
      answerSource: AnswerSource.missing,
      aiEnriched: false,
      inBank: true,
      contentHash: 'h',
      createdAt: 0,
      updatedAt: 0,
    );
    expect(missingAns.isPlayable, isFalse);
    expect(
      missingAns.copyWith(
        correctAnswers: ['A'],
        answerSource: AnswerSource.aiInferred,
      ).isPlayable,
      isTrue,
    );
    expect(
      missingAns.copyWith(
        options: const [QuestionOption(key: 'A', text: '仅一项')],
        correctAnswers: ['A'],
        answerSource: AnswerSource.provided,
      ).isPlayable,
      isFalse,
    );
    expect(
      missingAns.copyWith(
        correctAnswers: ['A'],
        answerSource: AnswerSource.missing,
      ).isPlayable,
      isFalse,
    );
  });

  test('Question toMap/fromMap and toJson/fromJson use spec SQLite column names', () {
    const q = Question(
      id: 'q1',
      packId: 'p1',
      type: QuestionType.multiple,
      stem: '题干',
      options: [
        QuestionOption(key: 'A', text: '选项一'),
        QuestionOption(key: 'B', text: '选项二'),
      ],
      correctAnswers: ['A', 'B'],
      explanation: '解析',
      moduleId: 'm1',
      knowledgePoints: ['认识论'],
      source: QuestionSource.aiGenerated,
      answerSource: AnswerSource.aiInferred,
      aiEnriched: true,
      inBank: false,
      contentHash: 'hash123',
      createdAt: 100,
      updatedAt: 200,
    );

    final map = q.toMap();
    expect(map['pack_id'], 'p1');
    expect(map['source'], 'ai_generated');
    expect(map['answer_source'], 'ai_inferred');
    expect(map['ai_enriched'], 1);
    expect(map['in_bank'], 0);
    expect(map['content_hash'], 'hash123');
    expect(Question.fromMap(map), equals(q));
    expect(Question.fromJson(q.toJson()), equals(q));
  });

  test('Module and QuestionPack serialize cleanly', () {
    const module = PoliticsModule(
      id: 'm1',
      name: '马原',
      sortOrder: 0,
      isBuiltin: true,
    );
    expect(module.toMap()['sort_order'], 0);
    expect(module.toMap()['is_builtin'], 1);
    expect(PoliticsModule.fromMap(module.toMap()), equals(module));
    expect(PoliticsModule.fromJson(module.toJson()), equals(module));

    const pack = QuestionPack(
      id: 'p1',
      name: '2026真题',
      sourceType: 'import',
      createdAt: 12345,
    );
    expect(pack.toMap()['source_type'], 'import');
    expect(QuestionPack.fromMap(pack.toMap()), equals(pack));
    expect(QuestionPack.fromJson(pack.toJson()), equals(pack));
  });

  test('ExamPaper, ExamItemSnapshot, and MistakeRecord round-trip via SQLite maps', () {
    const snapshot = ExamItemSnapshot(
      questionId: 'q1',
      type: QuestionType.multiple,
      stem: '下列说法正确的是（）',
      options: [
        QuestionOption(key: 'A', text: '甲'),
        QuestionOption(key: 'B', text: '乙'),
        QuestionOption(key: 'C', text: '丙'),
      ],
      optionOrder: ['C', 'A', 'B'],
      correctAnswers: ['A', 'B'],
      explanation: '说明',
      moduleId: 'm1',
      moduleName: '马原',
      knowledgePoints: ['辩证法'],
      score: 2.0,
      source: QuestionSource.imported,
      answerSource: AnswerSource.provided,
    );
    expect(snapshot.orderedOptions.map((o) => o.key).toList(), ['C', 'A', 'B']);

    const paper = ExamPaper(
      id: 'e1',
      title: '仿真卷',
      config: ExamConfig(
        strategy: ExamSelectionStrategy.activeMistakesOnly,
        singleCount: 16,
        multipleCount: 17,
        shuffleOptions: true,
      ),
      items: [snapshot],
      answers: {
        'q1': ['A', 'B'],
      },
      flaggedIds: ['q1'],
      status: ExamPaperStatus.submitted,
      totalScore: 2.0,
      maxScore: 2.0,
      elapsedSeconds: 42,
      createdAt: 1000,
      submittedAt: 1042,
    );
    final paperMap = paper.toMap();
    expect(paperMap['status'], 'submitted');
    expect(paperMap['total_score'], 2.0);
    expect(paperMap['max_score'], 2.0);
    expect(paperMap['elapsed_seconds'], 42);
    expect(ExamPaper.fromMap(paperMap), equals(paper));
    expect(ExamPaper.fromJson(paper.toJson()), equals(paper));

    const topic = TopicAccuracy(name: '辩证法', correctCount: 3, totalCount: 4);
    expect(topic.accuracy, 0.75);
    expect(TopicAccuracy.fromJson(topic.toJson()), equals(topic));

    const breakdown = ExamScoreBreakdown(
      totalScore: 2.0,
      maxScore: 2.0,
      totalCount: 1,
      correctCount: 1,
      wrongCount: 0,
      unansweredCount: 0,
      singleCorrect: 0,
      singleTotal: 0,
      singleScore: 0.0,
      singleMaxScore: 0.0,
      multipleCorrect: 1,
      multipleTotal: 1,
      multipleScore: 2.0,
      multipleMaxScore: 2.0,
      moduleAccuracies: [topic],
      knowledgePointAccuracies: [topic],
      itemResults: {'q1': true},
    );
    expect(breakdown.accuracy, 1.0);
    expect(ExamScoreBreakdown.fromJson(breakdown.toJson()), equals(breakdown));

    const mistake = MistakeRecord(
      questionId: 'q1',
      wrongCount: 2,
      correctStreak: 1,
      lastWrongChoices: ['A'],
      status: MistakeStatus.active,
      note: '易混淆',
      aiDeepAnalysis: '拆解说明',
      firstWrongAt: 100,
      lastWrongAt: 200,
    );
    final mistakeMap = mistake.toMap();
    expect(mistakeMap['question_id'], 'q1');
    expect(mistakeMap['wrong_count'], 2);
    expect(mistakeMap['correct_streak'], 1);
    expect(mistakeMap['status'], 'active');
    expect(MistakeRecord.fromMap(mistakeMap), equals(mistake));
    expect(MistakeRecord.fromJson(mistake.toJson()), equals(mistake));
  });

  test('AiSimilarSession and ImportJob round-trip via SQLite maps', () {
    const request = SimilarQuestionRequest(
      sourceQuestionIds: ['q1'],
      targetKnowledgePoints: ['认识论'],
      count: 3,
      typePreference: SimilarTypePreference.multipleOnly,
      difficulty: SimilarDifficulty.tricky,
      quickTags: ['专攻易混概念'],
      customPrompt: '加强干扰项',
    );
    expect(SimilarQuestionRequest.fromJson(request.toJson()), equals(request));

    const candidate = SimilarCandidate(
      id: 'c1',
      source: 'ai_generated',
      type: QuestionType.multiple,
      stem: '类似题干',
      options: [
        QuestionOption(key: 'A', text: '一'),
        QuestionOption(key: 'B', text: '二'),
      ],
      correctAnswers: ['A', 'B'],
      explanation: '解析',
      moduleId: 'm1',
      moduleName: '马原',
      targetKnowledgePoint: '认识论',
      similarityReason: '考查相同易混点',
      knowledgePoints: ['认识论'],
    );
    const session = AiSimilarSession(
      id: 's1',
      sourceQuestionIds: ['q1'],
      userPrompt: '加强干扰项',
      candidates: [candidate],
      createdAt: 500,
    );
    final sessionMap = session.toMap();
    expect(sessionMap['source_question_ids_json'], isA<String>());
    expect(AiSimilarSession.fromMap(sessionMap), equals(session));

    const parsed = ParsedCandidateQuestion(
      localId: 'l1',
      type: QuestionType.single,
      stem: '题干',
      options: [QuestionOption(key: 'A', text: '仅一项')],
      correctAnswers: [],
      explanation: '',
      moduleId: 'm1',
      suggestedModuleName: '马原',
      knowledgePoints: ['辩证法'],
      answerSource: AnswerSource.missing,
      aiEnriched: false,
      contentHash: 'h1',
      normalizedStem: '题干',
      duplicateKind: DuplicateKind.exactContent,
      duplicateQuestionId: 'q_old',
      resolution: ImportResolution.skip,
    );
    expect(parsed.hasOptionError, isTrue);
    expect(parsed.isMissingAnswer, isTrue);
    expect(
      parsed.copyWith(duplicateQuestionId: null).duplicateQuestionId,
      isNull,
    );

    const job = ImportJob(
      id: 'j1',
      sourceName: 'notes.txt',
      rawText: '原文',
      totalChunks: 3,
      completedChunks: 1,
      parsedItems: [parsed],
      status: ImportJobStatus.paused,
      updatedAt: 999,
    );
    final jobMap = job.toMap();
    expect(jobMap['source_name'], 'notes.txt');
    expect(jobMap['total_chunks'], 3);
    expect(jobMap['completed_chunks'], 1);
    expect(ImportJob.fromMap(jobMap), equals(job));
  });

  test('AppSettings defaults match spec values and preset URLs', () {
    final s = AppSettings.defaults();
    expect(s.defaultSingleScore, 1.0);
    expect(s.defaultMultiScore, 2.0);
    expect(s.autoMasterThreshold, 2);
    expect(s.autoNextOnSingle, isFalse);
    expect(s.defaultShuffleOptions, isFalse);
    expect(s.hasApiKey, isFalse);
    expect(AiProviderPreset.deepseek.defaultBaseUrl, 'https://api.deepseek.com/v1');
    expect(AiProviderPreset.qwen.defaultBaseUrl, 'https://dashscope.aliyuncs.com/compatible-mode/v1');
    expect(AiProviderPreset.kimi.defaultBaseUrl, 'https://api.moonshot.cn/v1');
    expect(AiProviderPreset.zhipu.defaultBaseUrl, 'https://open.bigmodel.cn/api/paas/v4');
    expect(AiProviderPreset.openai.defaultBaseUrl, 'https://api.openai.com/v1');
    expect(AiProviderPreset.custom.defaultBaseUrl, '');
    expect(AppSettings.fromJson(s.toJson()), equals(s));
    expect(AppSettings.fromMap(s.toMap()), equals(s));
  });

  test('ExamPaper and ExamScoreBreakdown hashCode is independent of map key insertion order', () {
    const config = ExamConfig(
      strategy: ExamSelectionStrategy.all,
      singleCount: 1,
      multipleCount: 1,
      shuffleOptions: false,
    );
    const snapshot = ExamItemSnapshot(
      questionId: 'q1',
      type: QuestionType.multiple,
      stem: '下列说法正确的是（）',
      options: [
        QuestionOption(key: 'A', text: '甲'),
        QuestionOption(key: 'B', text: '乙'),
      ],
      optionOrder: ['A', 'B'],
      correctAnswers: ['A', 'B'],
      explanation: '说明',
      moduleId: 'm1',
      moduleName: '马原',
      knowledgePoints: ['辩证法'],
      score: 2.0,
      source: QuestionSource.imported,
      answerSource: AnswerSource.provided,
    );

    final answersA = <String, List<String>>{
      'q1': ['A', 'B'],
      'q2': ['C'],
    };
    final answersB = <String, List<String>>{
      'q2': ['C'],
      'q1': ['A', 'B'],
    };
    expect(identical(answersA['q1'], answersB['q1']), isFalse);
    expect(identical(answersA['q2'], answersB['q2']), isFalse);

    final paperA = ExamPaper(
      id: 'e1',
      title: '仿真卷',
      config: config,
      items: const [snapshot],
      answers: answersA,
      flaggedIds: const ['q1'],
      status: ExamPaperStatus.submitted,
      totalScore: 2.0,
      maxScore: 3.0,
      elapsedSeconds: 42,
      createdAt: 1000,
      submittedAt: 1042,
    );
    final paperB = ExamPaper(
      id: 'e1',
      title: '仿真卷',
      config: config,
      items: const [snapshot],
      answers: answersB,
      flaggedIds: const ['q1'],
      status: ExamPaperStatus.submitted,
      totalScore: 2.0,
      maxScore: 3.0,
      elapsedSeconds: 42,
      createdAt: 1000,
      submittedAt: 1042,
    );
    expect(paperA, equals(paperB));
    expect(paperA.hashCode, equals(paperB.hashCode));

    final breakdownA = ExamScoreBreakdown(
      totalScore: 2.0,
      maxScore: 3.0,
      totalCount: 2,
      correctCount: 1,
      wrongCount: 1,
      unansweredCount: 0,
      singleCorrect: 0,
      singleTotal: 1,
      singleScore: 0.0,
      singleMaxScore: 1.0,
      multipleCorrect: 1,
      multipleTotal: 1,
      multipleScore: 2.0,
      multipleMaxScore: 2.0,
      moduleAccuracies: const [],
      knowledgePointAccuracies: const [],
      itemResults: {'q1': true, 'q2': false},
    );
    final breakdownB = ExamScoreBreakdown(
      totalScore: 2.0,
      maxScore: 3.0,
      totalCount: 2,
      correctCount: 1,
      wrongCount: 1,
      unansweredCount: 0,
      singleCorrect: 0,
      singleTotal: 1,
      singleScore: 0.0,
      singleMaxScore: 1.0,
      multipleCorrect: 1,
      multipleTotal: 1,
      multipleScore: 2.0,
      multipleMaxScore: 2.0,
      moduleAccuracies: const [],
      knowledgePointAccuracies: const [],
      itemResults: {'q2': false, 'q1': true},
    );
    expect(breakdownA, equals(breakdownB));
    expect(breakdownA.hashCode, equals(breakdownB.hashCode));
  });
}
