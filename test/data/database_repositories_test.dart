import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:politics_quiz_app/data/backup_service.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/data/exam_repository.dart';
import 'package:politics_quiz_app/data/mistake_repository.dart';
import 'package:politics_quiz_app/data/question_repository.dart';
import 'package:politics_quiz_app/data/sample_pack.dart';
import 'package:politics_quiz_app/data/session_repository.dart';
import 'package:politics_quiz_app/data/settings_repository.dart';
import 'package:politics_quiz_app/models/ai_similar.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/import_job.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Question _makeQuestion({
  required String id,
  String packId = 'pack_1',
  QuestionType type = QuestionType.single,
  String stem = '马克思主义哲学的直接理论来源是？',
  List<QuestionOption>? options,
  List<String> correctAnswers = const ['A'],
  String explanation = '基础解析',
  required String moduleId,
  List<String> knowledgePoints = const ['马克思主义哲学'],
  QuestionSource source = QuestionSource.imported,
  AnswerSource answerSource = AnswerSource.provided,
  bool aiEnriched = false,
  bool inBank = true,
  String? contentHash,
  int createdAt = 1000,
  int updatedAt = 1000,
}) {
  final opts = options ??
      const [
        QuestionOption(key: 'A', text: '德国古典哲学'),
        QuestionOption(key: 'B', text: '英国古典政治经济学'),
        QuestionOption(key: 'C', text: '英法空想社会主义'),
        QuestionOption(key: 'D', text: '古代朴素唯物主义'),
      ];
  return Question(
    id: id,
    packId: packId,
    type: type,
    stem: stem,
    options: opts,
    correctAnswers: correctAnswers,
    explanation: explanation,
    moduleId: moduleId,
    knowledgePoints: knowledgePoints,
    source: source,
    answerSource: answerSource,
    aiEnriched: aiEnriched,
    inBank: inBank,
    contentHash: contentHash ??
        computeContentHash(type: type, stem: stem, options: opts),
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

ExamItemSnapshot _snapshotFrom(Question q, String moduleName, {double score = 1.0}) {
  return ExamItemSnapshot(
    questionId: q.id,
    type: q.type,
    stem: q.stem,
    options: q.options,
    optionOrder: q.options.map((o) => o.key).toList(),
    correctAnswers: q.correctAnswers,
    explanation: q.explanation,
    moduleId: q.moduleId,
    moduleName: moduleName,
    knowledgePoints: q.knowledgePoints,
    score: score,
    source: q.source,
    answerSource: q.answerSource,
    inBankAtCreation: q.inBank,
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Database db;
  late QuestionRepository questionRepo;
  late ExamRepository examRepo;
  late MistakeRepository mistakeRepo;
  late SessionRepository sessionRepo;
  late SettingsRepository settingsRepo;
  late BackupService backupService;
  late Map<String, String> moduleIds;

  setUp(() async {
    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    questionRepo = QuestionRepository(db);
    examRepo = ExamRepository(db);
    mistakeRepo = MistakeRepository(db);
    sessionRepo = SessionRepository(db);
    settingsRepo = SettingsRepository(db);
    backupService = BackupService(db);

    final modules = await questionRepo.getModules();
    moduleIds = {for (final m in modules) m.name: m.id};
  });

  tearDown(() async {
    await db.close();
  });

  test('seeds 6 default politics modules plus fallback and manages custom modules', () async {
    final modules = await questionRepo.getModules();
    expect(
      modules.map((m) => m.name).toList(),
      ['马原', '毛中特', '习思想', '史纲', '思修', '时政', '其他/未分类'],
    );
    expect(modules.every((m) => m.isBuiltin), isTrue);

    final custom = await questionRepo.addModule('  当代世界经济  ');
    expect(custom.name, '当代世界经济');
    expect(custom.isBuiltin, isFalse);

    await expectLater(
      questionRepo.addModule('当代世界经济'),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      questionRepo.addModule('   '),
      throwsA(isA<ArgumentError>()),
    );

    final renamed = await questionRepo.renameModule(custom.id, '国际关系');
    expect(renamed.name, '国际关系');

    final q = _makeQuestion(
      id: 'q_custom_mod',
      moduleId: custom.id,
      stem: '和平与发展是当今时代的主题',
    );
    await questionRepo.insertQuestions([q]);

    await expectLater(
      questionRepo.deleteModule(moduleIds['其他/未分类']!),
      throwsA(isA<StateError>()),
    );

    final reassigned = await questionRepo.deleteModule(custom.id);
    expect(reassigned, 1);

    final reloaded = await questionRepo.queryQuestions(inBankOnly: true);
    expect(reloaded.single.moduleId, moduleIds['其他/未分类']);
    final afterNames = (await questionRepo.getModules()).map((m) => m.name).toList();
    expect(afterNames, isNot(contains('国际关系')));
  });

  test('SamplePackData provides 12 accurate builtin MCQs (6 single + 6 multiple)', () async {
    final built = SamplePackData.buildPackAndQuestions(moduleIds);
    expect(built.questions.length, 12);
    expect(
      built.questions.where((q) => q.type == QuestionType.single).length,
      6,
    );
    expect(
      built.questions.where((q) => q.type == QuestionType.multiple).length,
      6,
    );
    expect(
      built.questions.every((q) => q.source == QuestionSource.builtin),
      isTrue,
    );
    expect(built.questions.every((q) => q.inBank && q.isPlayable), isTrue);
    expect(
      built.questions.map((q) => q.contentHash).toSet().length,
      12,
    );

    final coveredModules = built.questions.map((q) => q.moduleId).toSet();
    for (final name in ['马原', '毛中特', '习思想', '史纲', '思修', '时政']) {
      expect(coveredModules, contains(moduleIds[name]));
    }

    await questionRepo.createPack(built.pack);
    await questionRepo.insertQuestions(built.questions);
    expect(await questionRepo.countFormalBankQuestions(), 12);
  });

  test('ephemeral AI question stays out of formal bank until promoted in-place preserving mistakes', () async {
    final bankQ = _makeQuestion(
      id: 'q_bank',
      moduleId: moduleIds['马原']!,
      stem: '正式题库题目',
    );
    final ephemeralQ = _makeQuestion(
      id: 'q_ai_temp',
      packId: 'pack_ai_ephemeral',
      moduleId: moduleIds['马原']!,
      stem: 'AI 生成临时练习题',
      source: QuestionSource.aiGenerated,
      inBank: false,
      knowledgePoints: const ['矛盾普遍性'],
    );
    await questionRepo.insertQuestions([bankQ, ephemeralQ]);

    expect(await questionRepo.countFormalBankQuestions(), 1);
    final bankOnly = await questionRepo.queryQuestions(inBankOnly: true);
    expect(bankOnly.map((q) => q.id).toList(), ['q_bank']);

    final allQuestions = await questionRepo.queryQuestions(inBankOnly: false);
    expect(allQuestions.map((q) => q.id).toSet(), {'q_bank', 'q_ai_temp'});

    await mistakeRepo.upsertRecord(
      const MistakeRecord(
        questionId: 'q_ai_temp',
        wrongCount: 2,
        correctStreak: 1,
        lastWrongChoices: ['B'],
        status: MistakeStatus.active,
        note: '注意题干限定词',
        aiDeepAnalysis: '易错点拆解缓存',
        firstWrongAt: 100,
        lastWrongAt: 200,
      ),
    );

    final mistakes = await mistakeRepo.queryMistakes(const MistakeFilter());
    expect(mistakes.map((m) => m.questionId).toList(), ['q_ai_temp']);

    await questionRepo.promoteToBank('q_ai_temp', packId: 'pack_saved_ai');
    expect(await questionRepo.countFormalBankQuestions(), 2);

    final promoted = (await questionRepo.queryQuestions(inBankOnly: true))
        .firstWhere((q) => q.id == 'q_ai_temp');
    expect(promoted.inBank, isTrue);
    expect(promoted.packId, 'pack_saved_ai');

    final preservedMistake = await mistakeRepo.getByQuestionId('q_ai_temp');
    expect(preservedMistake, isNotNull);
    expect(preservedMistake!.wrongCount, 2);
    expect(preservedMistake.correctStreak, 1);
    expect(preservedMistake.note, '注意题干限定词');
    expect(preservedMistake.aiDeepAnalysis, '易错点拆解缓存');
  });

  test('getImportedKnowledgePoints returns ONLY tags from imported in_bank=1 questions by frequency', () async {
    final sample = SamplePackData.buildPackAndQuestions(moduleIds);
    await questionRepo.createPack(sample.pack);
    await questionRepo.insertQuestions(sample.questions);

    await questionRepo.insertQuestions([
      _makeQuestion(
        id: 'imp_1',
        moduleId: moduleIds['马原']!,
        stem: '导入题1',
        source: QuestionSource.imported,
        inBank: true,
        knowledgePoints: const ['导入高频考点', '矛盾分析法'],
      ),
      _makeQuestion(
        id: 'imp_2',
        moduleId: moduleIds['马原']!,
        stem: '导入题2',
        source: QuestionSource.imported,
        inBank: true,
        knowledgePoints: const ['导入高频考点', '唯物辩证法'],
      ),
      _makeQuestion(
        id: 'imp_3',
        moduleId: moduleIds['史纲']!,
        stem: '导入题3',
        source: QuestionSource.imported,
        inBank: true,
        knowledgePoints: const ['导入高频考点', '导入史纲考点'],
      ),
      _makeQuestion(
        id: 'imp_temp',
        moduleId: moduleIds['马原']!,
        stem: '未入库导入题',
        source: QuestionSource.imported,
        inBank: false,
        knowledgePoints: const ['不应出现的临时标签'],
      ),
      _makeQuestion(
        id: 'ai_1',
        moduleId: moduleIds['马原']!,
        stem: 'AI题',
        source: QuestionSource.aiGenerated,
        inBank: true,
        knowledgePoints: const ['AI自定义标签'],
      ),
    ]);

    final allTags = await questionRepo.getImportedKnowledgePoints();
    expect(allTags.first, '导入高频考点');
    expect(allTags, containsAll(['矛盾分析法', '唯物辩证法', '导入史纲考点']));
    expect(allTags, isNot(contains('不应出现的临时标签')));
    expect(allTags, isNot(contains('AI自定义标签')));
    for (final q in sample.questions) {
      for (final kp in q.knowledgePoints) {
        expect(allTags, isNot(contains(kp)));
      }
    }

    final mayuanTags = await questionRepo.getImportedKnowledgePoints(
      moduleId: moduleIds['马原'],
      limit: 2,
    );
    expect(mayuanTags.length, 2);
    expect(mayuanTags.first, '导入高频考点');
    expect(mayuanTags, isNot(contains('导入史纲考点')));
  });

  test('upsertByContentHash updates existing question without wiping mistake_records', () async {
    final original = _makeQuestion(
      id: 'q_orig',
      moduleId: moduleIds['马原']!,
      stem: '下列说法正确的是（）',
      explanation: '旧解析',
      knowledgePoints: const ['旧标签'],
      createdAt: 100,
      updatedAt: 100,
    );
    await questionRepo.insertQuestions([original]);
    await mistakeRepo.upsertRecord(
      const MistakeRecord(
        questionId: 'q_orig',
        wrongCount: 3,
        correctStreak: 0,
        lastWrongChoices: ['C'],
        status: MistakeStatus.active,
        note: '保留我的笔记',
        aiDeepAnalysis: '保留分析',
        firstWrongAt: 10,
        lastWrongAt: 30,
      ),
    );

    final incoming = original.copyWith(
      id: 'q_new_id_should_be_ignored',
      stem: '下列说法正确的是(  )',
      explanation: '新补充的详细解析',
      knowledgePoints: const ['新标签A', '新标签B'],
      aiEnriched: true,
      createdAt: 999,
      updatedAt: 500,
    );
    final saved = await questionRepo.upsertByContentHash(incoming);
    expect(saved.id, 'q_orig');
    expect(saved.createdAt, 100);
    expect(saved.explanation, '新补充的详细解析');
    expect(saved.knowledgePoints, ['新标签A', '新标签B']);
    expect(saved.aiEnriched, isTrue);

    expect(await questionRepo.countFormalBankQuestions(), 1);
    final mistake = await mistakeRepo.getByQuestionId('q_orig');
    expect(mistake, isNotNull);
    expect(mistake!.wrongCount, 3);
    expect(mistake.note, '保留我的笔记');
    expect(mistake.aiDeepAnalysis, '保留分析');

    final brandNew = _makeQuestion(
      id: 'q_brand_new',
      moduleId: moduleIds['史纲']!,
      stem: '全新的一道题',
    );
    final inserted = await questionRepo.upsertByContentHash(brandNew);
    expect(inserted.id, 'q_brand_new');
    expect(await questionRepo.countFormalBankQuestions(), 2);
  });

  test('deleting question or pack cleans linked mistake_records while preserving exam_papers', () async {
    await questionRepo.createPack(
      const QuestionPack(
        id: 'pack_a',
        name: '批次A',
        sourceType: 'import',
        createdAt: 1,
      ),
    );
    await questionRepo.createPack(
      const QuestionPack(
        id: 'pack_b',
        name: '批次B',
        sourceType: 'import',
        createdAt: 2,
      ),
    );
    final q1 = _makeQuestion(
      id: 'q1',
      packId: 'pack_a',
      moduleId: moduleIds['马原']!,
      stem: '题目一',
    );
    final q2 = _makeQuestion(
      id: 'q2',
      packId: 'pack_b',
      moduleId: moduleIds['史纲']!,
      stem: '题目二',
    );
    final q3 = _makeQuestion(
      id: 'q3',
      packId: 'pack_b',
      moduleId: moduleIds['思修']!,
      stem: '题目三',
    );
    await questionRepo.insertQuestions([q1, q2, q3]);

    for (final q in [q1, q2, q3]) {
      await mistakeRepo.upsertRecord(
        MistakeRecord(
          questionId: q.id,
          wrongCount: 1,
          correctStreak: 0,
          lastWrongChoices: const ['D'],
          status: MistakeStatus.active,
          note: 'note_${q.id}',
          aiDeepAnalysis: '',
          firstWrongAt: 1,
          lastWrongAt: 1,
        ),
      );
    }

    final paper = ExamPaper(
      id: 'paper_1',
      title: '历史仿真卷',
      config: const ExamConfig(),
      items: [
        _snapshotFrom(q1, '马原'),
        _snapshotFrom(q2, '史纲'),
        _snapshotFrom(q3, '思修'),
      ],
      answers: const {
        'q1': ['A'],
        'q2': ['D'],
        'q3': ['D'],
      },
      flaggedIds: const ['q2'],
      status: ExamPaperStatus.submitted,
      totalScore: 1.0,
      maxScore: 3.0,
      elapsedSeconds: 120,
      createdAt: 10,
      submittedAt: 130,
    );
    await examRepo.savePaper(paper);

    expect(await questionRepo.countLinkedMistakesForQuestion('q1'), 1);
    expect(await questionRepo.countLinkedMistakesForPack('pack_b'), 2);

    expect(await questionRepo.deleteQuestion('q1'), 1);
    expect(await questionRepo.countLinkedMistakesForQuestion('q1'), 0);
    expect(await mistakeRepo.getByQuestionId('q1'), isNull);

    expect(await questionRepo.deletePack('pack_b'), 2);
    expect(await questionRepo.countLinkedMistakesForPack('pack_b'), 0);
    expect(await questionRepo.countFormalBankQuestions(), 0);
    expect((await questionRepo.getPacks()).map((p) => p.id).toList(), ['pack_a']);

    final intactPaper = await examRepo.getPaperById('paper_1');
    expect(intactPaper, equals(paper));
  });

  test('queryQuestions filters, hash/stem lookup, and verifyInferredAnswer', () async {
    final qMissing = _makeQuestion(
      id: 'qm',
      moduleId: moduleIds['马原']!,
      stem: '下列说法正确的是（）',
      correctAnswers: const [],
      answerSource: AnswerSource.missing,
      aiEnriched: false,
      knowledgePoints: const ['物质观'],
    );
    final qInferred = _makeQuestion(
      id: 'qi',
      moduleId: moduleIds['习思想']!,
      type: QuestionType.multiple,
      stem: '以下关于新时代的说法正确的有',
      correctAnswers: const ['A', 'B'],
      answerSource: AnswerSource.aiInferred,
      aiEnriched: true,
      knowledgePoints: const ['新时代'],
    );
    final qTemp = _makeQuestion(
      id: 'qt',
      moduleId: moduleIds['马原']!,
      stem: '临时题',
      inBank: false,
      source: QuestionSource.aiGenerated,
    );
    await questionRepo.insertQuestions([qMissing, qInferred, qTemp]);

    expect(
      (await questionRepo.queryQuestions(statusFilter: 'missing'))
          .map((q) => q.id)
          .toList(),
      ['qm'],
    );
    expect(
      (await questionRepo.queryQuestions(statusFilter: 'ai_inferred'))
          .map((q) => q.id)
          .toList(),
      ['qi'],
    );
    expect(
      (await questionRepo.queryQuestions(statusFilter: 'un_enriched'))
          .map((q) => q.id)
          .toList(),
      ['qm'],
    );
    expect(
      (await questionRepo.queryQuestions(knowledgePoint: '新时代'))
          .map((q) => q.id)
          .toList(),
      ['qi'],
    );
    expect(
      (await questionRepo.queryQuestions(searchQuery: '德国古典'))
          .map((q) => q.id)
          .toList(),
      ['qi', 'qm'],
    );

    await questionRepo.verifyInferredAnswer('qi');
    expect(await questionRepo.queryQuestions(statusFilter: 'ai_inferred'), isEmpty);
    expect(
      (await questionRepo.queryQuestions(statusFilter: 'verified'))
          .map((q) => q.id)
          .toList(),
      ['qi'],
    );

    final byHash = await questionRepo.findByContentHashes([qMissing.contentHash, qTemp.contentHash]);
    expect(byHash.keys.toList(), [qMissing.contentHash]);

    final byStem = await questionRepo.findByNormalizedStems(['下列说法正确的是( )', '临时题']);
    expect(byStem.keys.toList(), [normalizeStemForWarning('下列说法正确的是（）')]);
  });

  test('ExamRepository.getPracticedQuestionIds returns submitted question IDs only', () async {
    final q1 = _makeQuestion(id: 'q_sub_1', moduleId: moduleIds['马原']!, stem: '已交卷题1');
    final q2 = _makeQuestion(id: 'q_sub_2', moduleId: moduleIds['史纲']!, stem: '已交卷题2');
    final q3 = _makeQuestion(id: 'q_prog', moduleId: moduleIds['思修']!, stem: '未交卷题');

    final submitted = ExamPaper(
      id: 'p_sub',
      title: '已完成试卷',
      config: const ExamConfig(),
      items: [_snapshotFrom(q1, '马原'), _snapshotFrom(q2, '史纲')],
      answers: const {'q_sub_1': ['A']},
      flaggedIds: const [],
      status: ExamPaperStatus.submitted,
      totalScore: 1,
      maxScore: 2,
      elapsedSeconds: 60,
      createdAt: 100,
      submittedAt: 160,
    );
    final inProgress = ExamPaper(
      id: 'p_prog',
      title: '进行中试卷',
      config: const ExamConfig(),
      items: [_snapshotFrom(q3, '思修')],
      answers: const {'q_prog': ['B']},
      flaggedIds: const [],
      status: ExamPaperStatus.inProgress,
      totalScore: 0,
      maxScore: 1,
      elapsedSeconds: 10,
      createdAt: 200,
    );

    await examRepo.savePaper(submitted);
    await examRepo.savePaper(inProgress);

    final practiced = await examRepo.getPracticedQuestionIds();
    expect(practiced, {'q_sub_1', 'q_sub_2'});
    expect((await examRepo.getInProgressPaper())?.id, 'p_prog');
    expect((await examRepo.getSubmittedPapers()).map((p) => p.id).toList(), ['p_sub']);

    await examRepo.deletePaper('p_prog');
    expect(await examRepo.getInProgressPaper(), isNull);
  });

  test('MistakeRepository queries, ranks weak KPs, updates notes/analysis/status', () async {
    final q1 = _makeQuestion(
      id: 'mq1',
      moduleId: moduleIds['马原']!,
      stem: '错题一',
      knowledgePoints: const ['矛盾论', '辩证法'],
    );
    final q2 = _makeQuestion(
      id: 'mq2',
      moduleId: moduleIds['马原']!,
      stem: '错题二',
      knowledgePoints: const ['矛盾论', '认识论'],
    );
    final q3 = _makeQuestion(
      id: 'mq3',
      moduleId: moduleIds['史纲']!,
      stem: '错题三',
      knowledgePoints: const ['长征精神', '已掌握标签'],
    );
    final q4 = _makeQuestion(
      id: 'mq4',
      moduleId: moduleIds['思修']!,
      stem: '错题四',
      knowledgePoints: const ['道德修养'],
    );
    await questionRepo.insertQuestions([q1, q2, q3, q4]);

    await mistakeRepo.upsertRecord(const MistakeRecord(
      questionId: 'mq1', wrongCount: 3, correctStreak: 0, lastWrongChoices: ['B'],
      status: MistakeStatus.active, note: '易混', aiDeepAnalysis: '', firstWrongAt: 1, lastWrongAt: 100,
    ));
    await mistakeRepo.upsertRecord(const MistakeRecord(
      questionId: 'mq2', wrongCount: 2, correctStreak: 0, lastWrongChoices: ['C'],
      status: MistakeStatus.active, note: '', aiDeepAnalysis: '', firstWrongAt: 1, lastWrongAt: 300,
    ));
    await mistakeRepo.upsertRecord(const MistakeRecord(
      questionId: 'mq3', wrongCount: 5, correctStreak: 2, lastWrongChoices: ['D'],
      status: MistakeStatus.mastered, note: '', aiDeepAnalysis: '', firstWrongAt: 1, lastWrongAt: 200,
    ));
    await mistakeRepo.upsertRecord(const MistakeRecord(
      questionId: 'mq4', wrongCount: 1, correctStreak: 0, lastWrongChoices: ['D'],
      status: MistakeStatus.active, note: '', aiDeepAnalysis: '', firstWrongAt: 1, lastWrongAt: 400,
    ));

    expect(await mistakeRepo.countActiveAndMastered(), (active: 3, mastered: 1));

    final byWrong = await mistakeRepo.queryMistakes(
      const MistakeFilter(status: MistakeStatus.active, sortBy: MistakeSortOrder.wrongCountDesc),
    );
    expect(byWrong.map((m) => m.questionId).toList(), ['mq1', 'mq2', 'mq4']);

    final byNote = await mistakeRepo.queryMistakes(const MistakeFilter(searchQuery: '易混'));
    expect(byNote.map((m) => m.questionId).toList(), ['mq1']);

    final weakKps = await mistakeRepo.getTopWeakKnowledgePoints(limit: 3);
    expect(weakKps.first, (name: '矛盾论', count: 5));
    expect(weakKps[1], (name: '辩证法', count: 3));
    expect(weakKps[2], (name: '认识论', count: 2));

    await mistakeRepo.updateNote('mq2', '补充笔记');
    await mistakeRepo.cacheAiAnalysis('mq2', 'AI拆解结果');
    await mistakeRepo.setStatus('mq2', MistakeStatus.mastered);

    final updated = await mistakeRepo.getByQuestionId('mq2');
    expect(updated!.note, '补充笔记');
    expect(updated.aiDeepAnalysis, 'AI拆解结果');
    expect(updated.status, MistakeStatus.mastered);
    expect(await mistakeRepo.countActiveAndMastered(), (active: 2, mastered: 2));
  });

  test('SessionRepository and SettingsRepository persist without platform channels', () async {
    expect(await settingsRepo.load(), AppSettings.defaults());

    final customSettings = AppSettings.defaults().copyWith(
      providerPreset: AiProviderPreset.qwen,
      baseUrl: AiProviderPreset.qwen.defaultBaseUrl,
      apiKey: 'sk-test-123',
      model: 'qwen-max',
      timeoutSeconds: 90,
      defaultSingleScore: 1.5,
      defaultMultiScore: 3.0,
      autoNextOnSingle: true,
      defaultShuffleOptions: true,
      autoMasterThreshold: 3,
    );
    await settingsRepo.save(customSettings);
    expect(await settingsRepo.load(), customSettings);

    final s1 = const AiSimilarSession(
      id: 'sim_1',
      sourceQuestionIds: ['q1'],
      userPrompt: '专攻易混概念',
      candidates: [],
      createdAt: 100,
    );
    final s2 = const AiSimilarSession(
      id: 'sim_2',
      sourceQuestionIds: ['q2'],
      userPrompt: '换角度考查',
      candidates: [],
      createdAt: 200,
    );
    await sessionRepo.saveSimilarSession(s1);
    await sessionRepo.saveSimilarSession(s2);
    expect(await sessionRepo.getLatestSimilarSession(), s2);
    expect((await sessionRepo.getSimilarSessions()).map((s) => s.id).toList(), ['sim_2', 'sim_1']);

    final doneJob = const ImportJob(
      id: 'job_done',
      sourceName: 'done.txt',
      rawText: 'abc',
      totalChunks: 2,
      completedChunks: 2,
      parsedItems: [],
      status: ImportJobStatus.completed,
      updatedAt: 500,
    );
    final pausedJob = const ImportJob(
      id: 'job_paused',
      sourceName: 'paused.txt',
      rawText: 'def',
      totalChunks: 4,
      completedChunks: 1,
      parsedItems: [],
      status: ImportJobStatus.paused,
      updatedAt: 300,
    );
    await sessionRepo.saveImportJob(doneJob);
    await sessionRepo.saveImportJob(pausedJob);
    expect(await sessionRepo.getActiveImportJob(), pausedJob);

    await sessionRepo.deleteImportJob('job_paused');
    expect(await sessionRepo.getActiveImportJob(), isNull);
  });

  test('BackupService exports and restores all tables identically on overwrite and merges safely', () async {
    final customMod = await questionRepo.addModule('地方政治');
    final pack = const QuestionPack(
      id: 'pack_backup',
      name: '备份测试包',
      sourceType: 'import',
      createdAt: 1000,
    );
    await questionRepo.createPack(pack);

    final q = _makeQuestion(
      id: 'q_bkp',
      packId: pack.id,
      moduleId: customMod.id,
      stem: '备份恢复题目',
      knowledgePoints: const ['备份考点'],
    );
    await questionRepo.insertQuestions([q]);

    final mistake = const MistakeRecord(
      questionId: 'q_bkp',
      wrongCount: 2,
      correctStreak: 1,
      lastWrongChoices: ['B'],
      status: MistakeStatus.active,
      note: '备份笔记',
      aiDeepAnalysis: '备份解析',
      firstWrongAt: 111,
      lastWrongAt: 222,
    );
    await mistakeRepo.upsertRecord(mistake);

    final exam = ExamPaper(
      id: 'exam_bkp',
      title: '备份试卷',
      config: const ExamConfig(singleCount: 1, multipleCount: 0),
      items: [_snapshotFrom(q, '地方政治')],
      answers: const {'q_bkp': ['B']},
      flaggedIds: const ['q_bkp'],
      status: ExamPaperStatus.submitted,
      totalScore: 0.0,
      maxScore: 1.0,
      elapsedSeconds: 45,
      createdAt: 300,
      submittedAt: 345,
    );
    await examRepo.savePaper(exam);

    final sim = const AiSimilarSession(
      id: 'sim_bkp',
      sourceQuestionIds: ['q_bkp'],
      userPrompt: '强化多选',
      candidates: [],
      createdAt: 400,
    );
    await sessionRepo.saveSimilarSession(sim);

    final job = const ImportJob(
      id: 'job_bkp',
      sourceName: 'big.txt',
      rawText: '原文内容',
      totalChunks: 3,
      completedChunks: 1,
      parsedItems: [],
      status: ImportJobStatus.paused,
      updatedAt: 500,
    );
    await sessionRepo.saveImportJob(job);

    final settings = AppSettings.defaults().copyWith(
      providerPreset: AiProviderPreset.kimi,
      baseUrl: AiProviderPreset.kimi.defaultBaseUrl,
      apiKey: 'sk-backup',
      model: AiProviderPreset.kimi.defaultModel,
      autoMasterThreshold: 1,
    );
    await settingsRepo.save(settings);

    final jsonStr = await backupService.exportAllToJson();
    final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;
    expect(decoded.containsKey('modules'), isTrue);
    expect(decoded.containsKey('questions'), isTrue);
    expect(decoded.containsKey('settings'), isTrue);

    // Clear all tables to simulate a fresh / wiped DB.
    await db.transaction((txn) async {
      for (final table in [
        'mistake_records',
        'exam_papers',
        'ai_similar_sessions',
        'import_jobs',
        'questions',
        'question_packs',
        'modules',
        'app_settings',
      ]) {
        await txn.delete(table);
      }
    });
    expect(await questionRepo.countFormalBankQuestions(), 0);

    final restored = await backupService.restoreFromJson(jsonStr, overwrite: true);
    expect(restored, (questions: 1, mistakes: 1, exams: 1));
    expect((await questionRepo.getModules()).any((m) => m.name == '地方政治'), isTrue);
    expect(await questionRepo.getPacks(), [pack]);
    expect(await questionRepo.queryQuestions(inBankOnly: false), [q]);
    expect(await mistakeRepo.getByQuestionId('q_bkp'), mistake);
    expect(await examRepo.getPaperById('exam_bkp'), exam);
    expect(await sessionRepo.getLatestSimilarSession(), sim);
    expect(await sessionRepo.getActiveImportJob(), job);
    expect(await settingsRepo.load(), settings);

    // Merge restore preserves existing records and settings while adding missing ones.
    await questionRepo.insertQuestions([
      _makeQuestion(
        id: 'q_local_only',
        packId: pack.id,
        moduleId: customMod.id,
        stem: '本地独有题',
      ),
    ]);
    await settingsRepo.save(settings.copyWith(model: 'local-override-model'));
    final merged = await backupService.restoreFromJson(jsonStr, overwrite: false);
    expect(merged, (questions: 0, mistakes: 0, exams: 0));
    expect(await questionRepo.countFormalBankQuestions(), 2);
    expect((await settingsRepo.load()).model, 'local-override-model');
    expect(await mistakeRepo.getByQuestionId('q_bkp'), mistake);

    // Invalid JSON throws FormatException without touching existing data.
    await expectLater(
      backupService.restoreFromJson('{not valid json', overwrite: true),
      throwsA(isA<FormatException>()),
    );
    expect(await questionRepo.countFormalBankQuestions(), 2);
  });

  test(
      'BackupService merge restore remaps same-name modules, counts new inserts, and skips orphaned mistakes',
      () async {
    final localMod = await questionRepo.addModule('地方政治');
    const localPack = QuestionPack(
      id: 'pack_local',
      name: '本地包',
      sourceType: 'import',
      createdAt: 100,
    );
    await questionRepo.createPack(localPack);

    final qExisting = _makeQuestion(
      id: 'q_existing',
      packId: localPack.id,
      moduleId: localMod.id,
      stem: '本地已有题',
      createdAt: 100,
      updatedAt: 100,
    );
    await questionRepo.insertQuestions([qExisting]);

    const mExisting = MistakeRecord(
      questionId: 'q_existing',
      wrongCount: 1,
      correctStreak: 0,
      lastWrongChoices: ['B'],
      status: MistakeStatus.active,
      note: '本地笔记',
      aiDeepAnalysis: '',
      firstWrongAt: 100,
      lastWrongAt: 100,
    );
    await mistakeRepo.upsertRecord(mExisting);

    final eExisting = ExamPaper(
      id: 'exam_existing',
      title: '本地已有试卷',
      config: const ExamConfig(singleCount: 1, multipleCount: 0),
      items: [_snapshotFrom(qExisting, '地方政治')],
      answers: const {'q_existing': ['B']},
      flaggedIds: const [],
      status: ExamPaperStatus.submitted,
      totalScore: 0.0,
      maxScore: 1.0,
      elapsedSeconds: 30,
      createdAt: 100,
      submittedAt: 130,
    );
    await examRepo.savePaper(eExisting);

    // Backup contains:
    // - a custom module with the same name ('地方政治') but a different id
    // - a genuinely new custom module ('新增模块')
    // - new questions placed before a conflicting question id to verify
    //   ConflictAlgorithm.ignore returns 0 (not the prior rowid) on conflict
    // - a new exam plus a conflicting exam id
    // - a new valid mistake, a conflicting mistake, and an orphaned mistake
    final backupSameNameMod = const PoliticsModule(
      id: 'mod_backup_same_name',
      name: '地方政治',
      sortOrder: 10,
      isBuiltin: false,
    );
    final backupNewMod = const PoliticsModule(
      id: 'mod_backup_new',
      name: '新增模块',
      sortOrder: 11,
      isBuiltin: false,
    );
    const backupNewPack = QuestionPack(
      id: 'pack_new',
      name: '备份新包',
      sourceType: 'import',
      createdAt: 200,
    );
    final qNewSameName = _makeQuestion(
      id: 'q_new_same_name',
      packId: backupNewPack.id,
      moduleId: backupSameNameMod.id,
      stem: '同名模块新题',
      createdAt: 200,
      updatedAt: 200,
    );
    final qNewFreshMod = _makeQuestion(
      id: 'q_new_fresh',
      packId: backupNewPack.id,
      moduleId: backupNewMod.id,
      stem: '新模块新题',
      createdAt: 210,
      updatedAt: 210,
    );
    final qExistingConflict = _makeQuestion(
      id: 'q_existing',
      packId: localPack.id,
      moduleId: backupSameNameMod.id,
      stem: '备份冲突题干不应覆盖',
      createdAt: 220,
      updatedAt: 220,
    );
    final eNew = ExamPaper(
      id: 'exam_new',
      title: '备份新试卷',
      config: const ExamConfig(singleCount: 1, multipleCount: 0),
      items: [_snapshotFrom(qNewSameName, '地方政治')],
      answers: const {'q_new_same_name': ['A']},
      flaggedIds: const [],
      status: ExamPaperStatus.submitted,
      totalScore: 1.0,
      maxScore: 1.0,
      elapsedSeconds: 20,
      createdAt: 230,
      submittedAt: 250,
    );
    final eExistingConflict = ExamPaper(
      id: 'exam_existing',
      title: '备份冲突试卷不应覆盖',
      config: const ExamConfig(singleCount: 1, multipleCount: 0),
      items: [_snapshotFrom(qExisting, '地方政治')],
      answers: const {'q_existing': ['A']},
      flaggedIds: const [],
      status: ExamPaperStatus.submitted,
      totalScore: 1.0,
      maxScore: 1.0,
      elapsedSeconds: 10,
      createdAt: 240,
      submittedAt: 250,
    );
    const mNew = MistakeRecord(
      questionId: 'q_new_same_name',
      wrongCount: 2,
      correctStreak: 0,
      lastWrongChoices: ['C'],
      status: MistakeStatus.active,
      note: '合并新错题笔记',
      aiDeepAnalysis: '',
      firstWrongAt: 260,
      lastWrongAt: 270,
    );
    const mExistingConflict = MistakeRecord(
      questionId: 'q_existing',
      wrongCount: 99,
      correctStreak: 5,
      lastWrongChoices: ['D'],
      status: MistakeStatus.mastered,
      note: '不应覆盖本地错题',
      aiDeepAnalysis: '',
      firstWrongAt: 280,
      lastWrongAt: 290,
    );
    const mOrphan = MistakeRecord(
      questionId: 'q_missing_orphan',
      wrongCount: 3,
      correctStreak: 0,
      lastWrongChoices: ['B'],
      status: MistakeStatus.active,
      note: '孤立错题',
      aiDeepAnalysis: '',
      firstWrongAt: 300,
      lastWrongAt: 310,
    );

    final backupJson = jsonEncode({
      'schemaVersion': BackupService.backupSchemaVersion,
      'exportedAt': 999,
      'modules': [backupSameNameMod.toJson(), backupNewMod.toJson()],
      'questionPacks': [localPack.toJson(), backupNewPack.toJson()],
      'questions': [
        qNewSameName.toJson(),
        qNewFreshMod.toJson(),
        qExistingConflict.toJson(),
      ],
      'examPapers': [eNew.toJson(), eExistingConflict.toJson()],
      'mistakeRecords': [
        mNew.toJson(),
        mExistingConflict.toJson(),
        mOrphan.toJson(),
      ],
    });

    final merged =
        await backupService.restoreFromJson(backupJson, overwrite: false);
    expect(merged, (questions: 2, mistakes: 1, exams: 1));

    final modules = await questionRepo.getModules();
    final sameNameModules =
        modules.where((m) => m.name == '地方政治').toList();
    expect(sameNameModules.length, 1);
    expect(sameNameModules.single.id, localMod.id);
    expect(modules.any((m) => m.id == backupNewMod.id && m.name == '新增模块'),
        isTrue);

    final remapped = await questionRepo.getQuestionById('q_new_same_name');
    expect(remapped, isNotNull);
    expect(remapped!.moduleId, localMod.id);
    expect(
      (await questionRepo.queryQuestions(moduleId: localMod.id))
          .map((q) => q.id)
          .toSet(),
      {'q_existing', 'q_new_same_name'},
    );
    expect(
      (await questionRepo.queryQuestions(moduleId: backupNewMod.id))
          .map((q) => q.id)
          .toList(),
      ['q_new_fresh'],
    );
    expect(
      await questionRepo.queryQuestions(moduleId: backupSameNameMod.id),
      isEmpty,
    );
    expect((await questionRepo.getQuestionById('q_existing'))!.stem, '本地已有题');

    expect(await mistakeRepo.getByQuestionId('q_new_same_name'), mNew);
    expect(await mistakeRepo.getByQuestionId('q_existing'), mExisting);
    expect(await mistakeRepo.getByQuestionId('q_missing_orphan'), isNull);
    final rawMistakes = await db.query(DatabaseHelper.tableMistakeRecords);
    expect(rawMistakes.length, 2);

    expect(await examRepo.getPaperById('exam_new'), eNew);
    expect(await examRepo.getPaperById('exam_existing'), eExisting);
  });

  test(
      'upsertByContentHash preserves inBank=true and original packId when overwritten by mistake-only question',
      () async {
    final formalQ = _makeQuestion(
      id: 'q_formal',
      packId: 'pack_formal',
      moduleId: moduleIds['马原']!,
      stem: '正式题库被覆盖保护题',
      explanation: '旧解析',
      inBank: true,
    );
    await questionRepo.insertQuestions([formalQ]);

    final mistakeOverwrite = formalQ.copyWith(
      id: 'q_new_id',
      packId: DatabaseHelper.mistakeImportPackId,
      inBank: false,
      explanation: '更新后的错题解析',
    );
    final savedFormal = await questionRepo.upsertByContentHash(mistakeOverwrite);
    expect(savedFormal.id, 'q_formal');
    expect(savedFormal.inBank, isTrue);
    expect(savedFormal.packId, 'pack_formal');
    expect(savedFormal.explanation, '更新后的错题解析');
    expect(await questionRepo.countFormalBankQuestions(), 1);

    final persistedFormal = await questionRepo.getQuestionById('q_formal');
    expect(persistedFormal, isNotNull);
    expect(persistedFormal!.inBank, isTrue);
    expect(persistedFormal.packId, 'pack_formal');
    expect(persistedFormal.explanation, '更新后的错题解析');

    final tempQ = _makeQuestion(
      id: 'q_temp',
      packId: DatabaseHelper.mistakeImportPackId,
      moduleId: moduleIds['马原']!,
      stem: '仅错题本升级正式题',
      inBank: false,
    );
    await questionRepo.insertQuestions([tempQ]);

    final promotedOverwrite = tempQ.copyWith(
      id: 'q_temp_new',
      packId: 'pack_promoted',
      inBank: true,
    );
    final savedPromoted =
        await questionRepo.upsertByContentHash(promotedOverwrite);
    expect(savedPromoted.id, 'q_temp');
    expect(savedPromoted.inBank, isTrue);
    expect(savedPromoted.packId, 'pack_promoted');
    expect(await questionRepo.countFormalBankQuestions(), 2);

    final persistedPromoted = await questionRepo.getQuestionById('q_temp');
    expect(persistedPromoted!.inBank, isTrue);
    expect(persistedPromoted.packId, 'pack_promoted');
  });

  test(
      'recordImportedMistakes inserts new active record, reactivates mastered preserving history, keeps active wrongCount, deduplicates IDs, and skips missing FK',
      () async {
    await questionRepo.insertQuestions([
      _makeQuestion(
        id: 'q_new',
        moduleId: moduleIds['马原']!,
        stem: '新导入错题',
        inBank: false,
        packId: DatabaseHelper.mistakeImportPackId,
      ),
      _makeQuestion(
        id: 'q_mastered',
        moduleId: moduleIds['马原']!,
        stem: '曾掌握错题',
        inBank: false,
        packId: DatabaseHelper.mistakeImportPackId,
      ),
      _makeQuestion(
        id: 'q_active',
        moduleId: moduleIds['马原']!,
        stem: '当前活跃错题',
        inBank: false,
        packId: DatabaseHelper.mistakeImportPackId,
      ),
    ]);

    await mistakeRepo.upsertRecord(
      const MistakeRecord(
        questionId: 'q_mastered',
        wrongCount: 3,
        correctStreak: 2,
        lastWrongChoices: ['B'],
        status: MistakeStatus.mastered,
        note: '重要笔记',
        aiDeepAnalysis: '拆解缓存',
        firstWrongAt: 100,
        lastWrongAt: 200,
      ),
    );
    await mistakeRepo.upsertRecord(
      const MistakeRecord(
        questionId: 'q_active',
        wrongCount: 4,
        correctStreak: 1,
        lastWrongChoices: ['C'],
        status: MistakeStatus.active,
        note: '活跃笔记',
        aiDeepAnalysis: '活跃拆解',
        firstWrongAt: 150,
        lastWrongAt: 250,
      ),
    );

    final result = await mistakeRepo.recordImportedMistakes(
      const [
        'q_new',
        'q_mastered',
        'q_mastered',
        'q_active',
        '',
        'q_nonexistent',
      ],
      now: 9000,
    );
    expect(result, (added: 1, reactivated: 1, alreadyActive: 1));

    final addedRecord = await mistakeRepo.getByQuestionId('q_new');
    expect(addedRecord, isNotNull);
    expect(addedRecord!.status, MistakeStatus.active);
    expect(addedRecord.wrongCount, 1);
    expect(addedRecord.correctStreak, 0);
    expect(addedRecord.lastWrongChoices, isEmpty);
    expect(addedRecord.firstWrongAt, 9000);
    expect(addedRecord.lastWrongAt, 9000);

    final reactivatedRecord = await mistakeRepo.getByQuestionId('q_mastered');
    expect(reactivatedRecord, isNotNull);
    expect(reactivatedRecord!.status, MistakeStatus.active);
    expect(reactivatedRecord.wrongCount, 4);
    expect(reactivatedRecord.correctStreak, 0);
    expect(reactivatedRecord.lastWrongChoices, const ['B']);
    expect(reactivatedRecord.note, '重要笔记');
    expect(reactivatedRecord.aiDeepAnalysis, '拆解缓存');
    expect(reactivatedRecord.firstWrongAt, 100);
    expect(reactivatedRecord.lastWrongAt, 9000);

    final activeRecord = await mistakeRepo.getByQuestionId('q_active');
    expect(activeRecord, isNotNull);
    expect(activeRecord!.status, MistakeStatus.active);
    expect(activeRecord.wrongCount, 4);
    expect(activeRecord.correctStreak, 1);
    expect(activeRecord.lastWrongChoices, const ['C']);
    expect(activeRecord.note, '活跃笔记');
    expect(activeRecord.aiDeepAnalysis, '活跃拆解');
    expect(activeRecord.firstWrongAt, 150);
    expect(activeRecord.lastWrongAt, 9000);

    expect(await mistakeRepo.getByQuestionId('q_nonexistent'), isNull);
  });

  test(
      'commitImportBatch commits pack, inserts, overwrites, and mistakes atomically and rolls back on failure',
      () async {
    final existingFormal = _makeQuestion(
      id: 'q_batch_formal',
      packId: 'pack_existing',
      moduleId: moduleIds['马原']!,
      stem: '批次原子覆盖题',
      explanation: '旧解析',
      inBank: true,
    );
    await questionRepo.createPack(
      const QuestionPack(
        id: 'pack_existing',
        name: '已有正式包',
        sourceType: 'import',
        createdAt: 100,
      ),
    );
    await questionRepo.insertQuestions([existingFormal]);

    final newQ = _makeQuestion(
      id: 'q_batch_new',
      packId: 'pack_batch_ok',
      moduleId: moduleIds['马原']!,
      stem: '批次新增题',
      inBank: true,
    );
    final overwriteQ = existingFormal.copyWith(
      id: 'q_temp_overwrite_id',
      packId: DatabaseHelper.mistakeImportPackId,
      inBank: false,
      explanation: '新解析',
    );
    final okResult = await questionRepo.commitImportBatch(
      pack: const QuestionPack(
        id: 'pack_batch_ok',
        name: '原子导入包',
        sourceType: 'mistake_paste',
        createdAt: 200,
      ),
      toInsert: [newQ],
      toOverwrite: [overwriteQ],
      recordMistakes: true,
      now: 5000,
    );
    expect(okResult.overwrittenIds, ['q_batch_formal']);
    expect(okResult.mistakeStats, (added: 2, reactivated: 0, alreadyActive: 0));
    expect((await questionRepo.getPacks()).map((p) => p.id).toSet(),
        {'pack_existing', 'pack_batch_ok'});
    final updatedFormal = await questionRepo.getQuestionById('q_batch_formal');
    expect(updatedFormal!.inBank, isTrue);
    expect(updatedFormal.packId, 'pack_existing');
    expect(updatedFormal.explanation, '新解析');
    expect(await mistakeRepo.getByQuestionId('q_batch_new'), isNotNull);
    expect(await mistakeRepo.getByQuestionId('q_batch_formal'), isNotNull);

    // Trigger rollback via duplicate primary key in toInsert.
    final badPack = const QuestionPack(
      id: 'pack_should_rollback',
      name: '应回滚批次',
      sourceType: 'mistake_paste',
      createdAt: 300,
    );
    await expectLater(
      questionRepo.commitImportBatch(
        pack: badPack,
        toInsert: [newQ],
        recordMistakes: true,
        now: 6000,
      ),
      throwsA(isA<DatabaseException>()),
    );
    expect(
      (await questionRepo.getPacks()).any((p) => p.id == badPack.id),
      isFalse,
    );
  });
}
