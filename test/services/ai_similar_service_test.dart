import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/data/exam_repository.dart';
import 'package:politics_quiz_app/data/mistake_repository.dart';
import 'package:politics_quiz_app/data/question_repository.dart';
import 'package:politics_quiz_app/data/session_repository.dart';
import 'package:politics_quiz_app/models/ai_similar.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/ai_similar_service.dart';
import 'package:politics_quiz_app/services/exam_engine.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

AppSettings _makeSettings({String apiKey = 'sk-test-key'}) {
  return AppSettings.defaults().copyWith(
    baseUrl: 'https://api.deepseek.com/v1',
    apiKey: apiKey,
    model: 'deepseek-chat',
    defaultSingleScore: 1.0,
    defaultMultiScore: 2.0,
    defaultShuffleOptions: false,
  );
}

http.Response _chatRawResponse(String content, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(
      jsonEncode({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': content,
            },
          },
        ],
      }),
    ),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

http.Response _chatJsonResponse(Object payload, {int statusCode = 200}) {
  return _chatRawResponse(jsonEncode(payload), statusCode: statusCode);
}

Question _makeQuestion({
  required String id,
  String packId = 'pack_1',
  QuestionType type = QuestionType.single,
  String? stem,
  List<QuestionOption>? options,
  List<String>? correctAnswers,
  String explanation = '原解析内容',
  String moduleId = 'mod_mayuan',
  List<String> knowledgePoints = const ['唯物辩证法'],
  QuestionSource source = QuestionSource.imported,
  AnswerSource answerSource = AnswerSource.provided,
  bool aiEnriched = true,
  bool inBank = true,
  int createdAt = 1000,
}) {
  final opts = options ??
      const [
        QuestionOption(key: 'A', text: '选项A'),
        QuestionOption(key: 'B', text: '选项B'),
        QuestionOption(key: 'C', text: '选项C'),
        QuestionOption(key: 'D', text: '选项D'),
      ];
  final answers = correctAnswers ??
      (type == QuestionType.single ? const ['A'] : const ['A', 'B']);
  final resolvedStem = stem ?? '题干 $id';
  return Question(
    id: id,
    packId: packId,
    type: type,
    stem: resolvedStem,
    options: opts,
    correctAnswers: answers,
    explanation: explanation,
    moduleId: moduleId,
    knowledgePoints: knowledgePoints,
    source: source,
    answerSource: answerSource,
    aiEnriched: aiEnriched,
    inBank: inBank,
    contentHash: computeContentHash(
      type: type,
      stem: resolvedStem,
      options: opts,
    ),
    createdAt: createdAt,
    updatedAt: createdAt,
  );
}

MistakeRecord _makeMistake({
  required String questionId,
  List<String> lastWrongChoices = const ['B', 'C'],
  String note = '',
  String aiDeepAnalysis = '',
}) {
  return MistakeRecord(
    questionId: questionId,
    wrongCount: 2,
    correctStreak: 0,
    lastWrongChoices: lastWrongChoices,
    status: MistakeStatus.active,
    note: note,
    aiDeepAnalysis: aiDeepAnalysis,
    firstWrongAt: 1000,
    lastWrongAt: 2000,
  );
}

ExamPaper _makePaper({
  required String id,
  required List<Question> questions,
  required ExamPaperStatus status,
}) {
  return ExamPaper(
    id: id,
    title: '测试试卷 $id',
    config: const ExamConfig(
      strategy: ExamSelectionStrategy.all,
      singleCount: 1,
      multipleCount: 0,
    ),
    items: [
      for (final q in questions)
        ExamItemSnapshot(
          questionId: q.id,
          type: q.type,
          stem: q.stem,
          options: q.options,
          optionOrder: [for (final o in q.options) o.key],
          correctAnswers: q.correctAnswers,
          explanation: q.explanation,
          moduleId: q.moduleId,
          moduleName: '马原',
          knowledgePoints: q.knowledgePoints,
          score: q.type == QuestionType.single ? 1.0 : 2.0,
          source: q.source,
          answerSource: q.answerSource,
          inBankAtCreation: q.inBank,
        ),
    ],
    answers: const {},
    flaggedIds: const [],
    status: status,
    totalScore: 0.0,
    maxScore: 1.0,
    elapsedSeconds: 10,
    createdAt: 1000,
    submittedAt: status == ExamPaperStatus.submitted ? 2000 : null,
  );
}

void main() {
  sqfliteFfiInit();

  late Database db;
  late QuestionRepository questionRepo;
  late ExamRepository examRepo;
  late MistakeRepository mistakeRepo;
  late SessionRepository sessionRepo;
  late ExamEngine examEngine;
  late int fakeNow;

  AiSimilarService buildService(MockClient mockClient) {
    return AiSimilarService(
      aiClient: OpenAiCompatClient(httpClient: mockClient),
      questionRepo: questionRepo,
      examRepo: examRepo,
      mistakeRepo: mistakeRepo,
      sessionRepo: sessionRepo,
      examEngine: examEngine,
      nowMillis: () {
        fakeNow += 1000;
        return fakeNow;
      },
    );
  }

  setUp(() async {
    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    questionRepo = QuestionRepository(db);
    examRepo = ExamRepository(db);
    mistakeRepo = MistakeRepository(db);
    sessionRepo = SessionRepository(db);
    fakeNow = 1700000000000;
    examEngine = ExamEngine(
      questionRepo: questionRepo,
      examRepo: examRepo,
      mistakeRepo: mistakeRepo,
      nowMillis: () => fakeNow,
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('generateSimilarQuestions', () {
    test(
      'sends mistake context, custom prompt, enforces provenance, parses candidates, and persists session',
      () async {
        final sourceQ = _makeQuestion(
          id: 'src_1',
          type: QuestionType.multiple,
          stem: '关于矛盾的普遍性与特殊性关系，下列说法正确的有',
          options: const [
            QuestionOption(key: 'A', text: '共性寓于个性之中'),
            QuestionOption(key: 'B', text: '个性包含共性'),
            QuestionOption(key: 'C', text: '共性是个性的总和'),
            QuestionOption(key: 'D', text: '二者在一定条件下相互转化'),
          ],
          correctAnswers: const ['A', 'B', 'D'],
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
        );
        await questionRepo.insertQuestions([sourceQ]);
        await mistakeRepo.upsertRecord(
          _makeMistake(
            questionId: 'src_1',
            lastWrongChoices: const ['A', 'C'],
          ),
        );

        Map<String, dynamic>? capturedBody;
        final service = buildService(
          MockClient((request) async {
            capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
            return _chatJsonResponse({
              'items': [
                {
                  'type': 'multiple',
                  'stem': '“白马非马”割裂了事物之间的哪些关系？',
                  'options': [
                    {'key': 'A', 'text': '普遍性与特殊性'},
                    {'key': 'B', 'text': '共性与个性'},
                    {'key': 'C', 'text': '整体与部分'},
                    {'key': 'D', 'text': '量变与质变'},
                  ],
                  'correctAnswers': ['Ｂ', 'Ａ'],
                  'explanation': '“白马非马”割裂了共性与个性、普遍性与特殊性的辩证统一。',
                  'moduleName': '马原',
                  'targetKnowledgePoint': '矛盾的普遍性与特殊性',
                  'similarityReason': '针对你误选“共性是个性的总和”设题，辨析共性与个性的关系',
                },
                {
                  'type': 'single',
                  'stem': '以下关于矛盾共性的表述正确的是',
                  'options': [
                    {'key': 'a', 'text': '共性存在于个性之中'},
                    {'key': 'b', 'text': '共性可以脱离个性独立存在'},
                    {'key': 'c', 'text': '共性就是个性的简单相加'},
                    {'key': 'd', 'text': '共性决定个性的全部内容'},
                  ],
                  'correctAnswers': 'ａ',
                  'explanation': '共性寓于个性之中，并通过个性表现出来。',
                  'moduleName': '未知模块',
                  'targetKnowledgePoint': '矛盾的普遍性与特殊性',
                  'similarityReason': '强化易混概念辨析',
                },
              ],
            });
          }),
        );

        final session = await service.generateSimilarQuestions(
          request: const SimilarQuestionRequest(
            sourceQuestionIds: ['src_1'],
            targetKnowledgePoints: ['矛盾的普遍性与特殊性'],
            count: 2,
            typePreference: SimilarTypePreference.mixed,
            difficulty: SimilarDifficulty.tricky,
            quickTags: ['加大干扰项'],
            customPrompt: '专攻易混概念',
          ),
          settings: _makeSettings(),
        );

        expect(capturedBody, isNotNull);
        final messages = capturedBody!['messages'] as List<dynamic>;
        final systemMsg = (messages[0] as Map)['content'] as String;
        final userMsg = (messages[1] as Map)['content'] as String;

        // Provenance guardrails in system prompt.
        expect(systemMsg, contains('外部'));
        expect(systemMsg, contains('联网'));
        expect(systemMsg, contains('single'));
        expect(systemMsg, contains('multiple'));

        // Source question, wrong choice, target KP, and custom prompt in user prompt.
        expect(userMsg, contains('关于矛盾的普遍性与特殊性关系'));
        expect(userMsg, contains('A'));
        expect(userMsg, contains('C'));
        expect(userMsg, contains('矛盾的普遍性与特殊性'));
        expect(userMsg, contains('专攻易混概念'));
        expect(userMsg, contains('加大干扰项'));

        // Parsed candidates with normalized answers and resolved module.
        expect(session.sourceQuestionIds, ['src_1']);
        expect(session.userPrompt, contains('专攻易混概念'));
        expect(session.candidates, hasLength(2));

        final c1 = session.candidates[0];
        expect(c1.source, 'ai_generated');
        expect(c1.isAiGenerated, isTrue);
        expect(c1.type, QuestionType.multiple);
        expect(c1.correctAnswers, ['A', 'B']);
        expect(c1.moduleId, 'mod_mayuan');
        expect(c1.moduleName, '马原');
        expect(c1.targetKnowledgePoint, '矛盾的普遍性与特殊性');
        expect(c1.similarityReason, contains('共性与个性'));
        expect(c1.knowledgePoints, contains('矛盾的普遍性与特殊性'));

        final c2 = session.candidates[1];
        expect(c2.type, QuestionType.single);
        expect(c2.correctAnswers, ['A']);
        expect(c2.moduleId, 'mod_mayuan'); // Falls back to source question module.
        expect(c2.moduleName, '马原');

        // Persisted to DB.
        final latest = await sessionRepo.getLatestSimilarSession();
        expect(latest, isNotNull);
        expect(latest!.id, session.id);
        expect(latest.candidates, hasLength(2));
        expect(latest.candidates.first.correctAnswers, ['A', 'B']);
      },
    );

    test('accepts bare JSON array and skips malformed candidates', () async {
      final src = _makeQuestion(
        id: 'src_arr',
        knowledgePoints: const ['实践与认识'],
      );
      await questionRepo.insertQuestions([src]);

      final service = buildService(
        MockClient((_) async {
          return _chatJsonResponse([
            {
              'type': 'single',
              'stem': '坏题：只有一个选项',
              'options': [
                {'key': 'A', 'text': '唯一选项'},
              ],
              'correctAnswers': ['A'],
              'explanation': '',
              'moduleName': '马原',
              'targetKnowledgePoint': '实践与认识',
              'similarityReason': 'invalid',
            },
            {
              'type': 'single',
              'stem': '坏题：答案不在选项中',
              'options': [
                {'key': 'A', 'text': '选项A'},
                {'key': 'B', 'text': '选项B'},
              ],
              'correctAnswers': ['D'],
              'explanation': '',
              'moduleName': '马原',
              'targetKnowledgePoint': '实践与认识',
              'similarityReason': 'invalid',
            },
            {
              'type': 'single',
              'stem': '好题：实践是认识的来源',
              'options': [
                {'key': 'A', 'text': '正确表述'},
                {'key': 'B', 'text': '错误表述'},
              ],
              'correctAnswers': ['b'],
              'explanation': '实践决定认识。',
              'moduleName': '马原',
              'targetKnowledgePoint': '实践与认识',
              'similarityReason': '同考点巩固',
            },
          ]);
        }),
      );

      final session = await service.generateSimilarQuestions(
        request: const SimilarQuestionRequest(sourceQuestionIds: ['src_arr']),
        settings: _makeSettings(),
      );

      expect(session.candidates, hasLength(1));
      expect(session.candidates.single.stem, '好题：实践是认识的来源');
      expect(session.candidates.single.correctAnswers, ['B']);
    });

    test('throws AiClientException when AI returns zero valid candidates', () async {
      final src = _makeQuestion(id: 'src_bad');
      await questionRepo.insertQuestions([src]);

      final service = buildService(
        MockClient((_) async => _chatJsonResponse({'items': []})),
      );

      await expectLater(
        () => service.generateSimilarQuestions(
          request: const SimilarQuestionRequest(sourceQuestionIds: ['src_bad']),
          settings: _makeSettings(),
        ),
        throwsA(isA<AiClientException>()),
      );
    });

    test('throws ArgumentError when no source questions exist', () async {
      final service = buildService(
        MockClient((_) async => fail('Should not call AI')),
      );

      await expectLater(
        () => service.generateSimilarQuestions(
          request: const SimilarQuestionRequest(sourceQuestionIds: ['missing']),
          settings: _makeSettings(),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('drops non-MCQ candidates and only returns valid MCQ candidates',
        () async {
      final src = _makeQuestion(
        id: 'src_mcq_only',
        knowledgePoints: const ['矛盾的普遍性与特殊性'],
      );
      await questionRepo.insertQuestions([src]);

      final service = buildService(
        MockClient((_) async {
          return _chatJsonResponse({
            'items': [
              {
                'type': 'true_false',
                'stem': '判断题：矛盾普遍性寓于特殊性之中',
                'options': [
                  {'key': 'A', 'text': '正确'},
                  {'key': 'B', 'text': '错误'},
                ],
                'correctAnswers': ['A'],
                'explanation': '应被过滤',
                'moduleName': '马原',
                'targetKnowledgePoint': '矛盾的普遍性与特殊性',
                'similarityReason': 'non-mcq',
              },
              {
                'type': '填空题',
                'stem': '填空题：事物的根本属性是____',
                'options': [
                  {'key': 'A', 'text': '运动'},
                  {'key': 'B', 'text': '静止'},
                ],
                'correctAnswers': ['A'],
                'explanation': '应被过滤',
                'moduleName': '马原',
                'targetKnowledgePoint': '矛盾的普遍性与特殊性',
                'similarityReason': 'non-mcq',
              },
              {
                'type': '判断题',
                'stem': '带多个答案的判断题也不应被强转为多选',
                'options': [
                  {'key': 'A', 'text': '正确'},
                  {'key': 'B', 'text': '错误'},
                ],
                'correctAnswers': ['A', 'B'],
                'explanation': '应被过滤',
                'moduleName': '马原',
                'targetKnowledgePoint': '矛盾的普遍性与特殊性',
                'similarityReason': 'non-mcq',
              },
              {
                'type': 'single',
                'stem': '合法单选题：矛盾普遍性与特殊性的关系是',
                'options': [
                  {'key': 'A', 'text': '共性寓于个性之中'},
                  {'key': 'B', 'text': '共性脱离个性存在'},
                ],
                'correctAnswers': ['A'],
                'explanation': '合法选择题。',
                'moduleName': '马原',
                'targetKnowledgePoint': '矛盾的普遍性与特殊性',
                'similarityReason': '同考点巩固',
              },
            ],
          });
        }),
      );

      final session = await service.generateSimilarQuestions(
        request:
            const SimilarQuestionRequest(sourceQuestionIds: ['src_mcq_only']),
        settings: _makeSettings(),
      );

      expect(session.candidates, hasLength(1));
      expect(session.candidates.single.type, QuestionType.single);
      expect(
        session.candidates.single.stem,
        '合法单选题：矛盾普遍性与特殊性的关系是',
      );
    });

    test(
      'accepts single_choice/multiple_choice aliases and infers type only when rawType is empty',
      () async {
        final src = _makeQuestion(
          id: 'src_aliases',
          knowledgePoints: const ['认识论'],
        );
        await questionRepo.insertQuestions([src]);

        final service = buildService(
          MockClient((_) async {
            return _chatJsonResponse({
              'items': [
                {
                  'type': 'single_choice',
                  'stem': '别名单选题',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['A'],
                  'moduleName': '马原',
                },
                {
                  'type': 'multiple_choice',
                  'stem': '别名多选题',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['A', 'B'],
                  'moduleName': '马原',
                },
                {
                  'type': '',
                  'stem': '空题型按答案数量推断为多选',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['A', 'B'],
                  'moduleName': '马原',
                },
                {
                  'stem': '缺省题型按答案数量推断为单选',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['B'],
                  'moduleName': '马原',
                },
              ],
            });
          }),
        );

        final session = await service.generateSimilarQuestions(
          request:
              const SimilarQuestionRequest(sourceQuestionIds: ['src_aliases']),
          settings: _makeSettings(),
        );

        expect(
          session.candidates.map((c) => c.type).toList(),
          [
            QuestionType.single,
            QuestionType.multiple,
            QuestionType.multiple,
            QuestionType.single,
          ],
        );
      },
    );

    test(
      'clamps and canonicalizes AI-returned knowledge points to anchorKnowledgePoints',
      () async {
        final src = _makeQuestion(
          id: 'src_kp_anchor',
          knowledgePoints: const ['矛盾的普遍性', 'GDP 核算'],
        );
        await questionRepo.insertQuestions([src]);

        final service = buildService(
          MockClient((_) async {
            return _chatJsonResponse({
              'items': [
                {
                  'type': 'single',
                  'stem': '题目1：全为外部或非精确匹配标签',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['A'],
                  'moduleName': '马原',
                  'targetKnowledgePoint': '外部考纲知识点',
                  'knowledgePoints': ['外部考纲知识点', '矛盾普遍性'],
                  'similarityReason': '测试未锚定回退',
                },
                {
                  'type': 'single',
                  'stem': '题目2：含大小写和多余空格匹配',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['A'],
                  'moduleName': '马原',
                  'targetKnowledgePoint': '外部考纲知识点',
                  'knowledgePoints': ['外部考纲知识点', '  gdp  核算 '],
                  'similarityReason': '测试规范化匹配',
                },
                {
                  'type': 'single',
                  'stem': '题目3：精确匹配与外部标签混合',
                  'options': [
                    {'key': 'A', 'text': '甲'},
                    {'key': 'B', 'text': '乙'},
                  ],
                  'correctAnswers': ['B'],
                  'moduleName': '马原',
                  'targetKnowledgePoint': ' 矛盾的特殊性 ',
                  'knowledgePoints': ['外部考纲知识点', '矛盾的普遍性'],
                  'similarityReason': '测试混合过滤',
                },
              ],
            });
          }),
        );

        final session = await service.generateSimilarQuestions(
          request: const SimilarQuestionRequest(
            sourceQuestionIds: ['src_kp_anchor'],
            targetKnowledgePoints: ['矛盾的普遍性', '矛盾的特殊性', 'GDP 核算'],
          ),
          settings: _makeSettings(),
        );

        const anchors = {'矛盾的普遍性', '矛盾的特殊性', 'GDP 核算'};
        expect(session.candidates, hasLength(3));

        final c1 = session.candidates[0];
        expect(c1.targetKnowledgePoint, '矛盾的普遍性');
        expect(c1.knowledgePoints, ['矛盾的普遍性']);

        final c2 = session.candidates[1];
        expect(c2.targetKnowledgePoint, 'GDP 核算');
        expect(c2.knowledgePoints, ['GDP 核算']);

        final c3 = session.candidates[2];
        expect(c3.targetKnowledgePoint, '矛盾的特殊性');
        expect(c3.knowledgePoints, ['矛盾的特殊性', '矛盾的普遍性']);

        for (final c in session.candidates) {
          expect(anchors, contains(c.targetKnowledgePoint));
          expect(c.knowledgePoints, everyElement(isIn(anchors)));
        }
      },
    );
  });

  group('findLocalUnpracticedSimilar', () {
    test(
      'ranks exact KP above fuzzy KP above same module only and excludes practiced/source/missing/ephemeral',
      () async {
        final source = _makeQuestion(
          id: 'src',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
        );
        final practiced = _makeQuestion(
          id: 'practiced',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
        );
        final inProgressOnly = _makeQuestion(
          id: 'in_progress_only',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
          createdAt: 1001,
        );
        final exactDiffMod = _makeQuestion(
          id: 'exact_diff_mod',
          moduleId: 'mod_xisixiang',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
          source: QuestionSource.builtin,
          createdAt: 1002,
        );
        final fuzzySameMod = _makeQuestion(
          id: 'fuzzy_same_mod',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性'],
          createdAt: 1003,
        );
        final sameModOnly = _makeQuestion(
          id: 'same_mod_only',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['剩余价值理论'],
          createdAt: 1004,
        );
        final missingAns = _makeQuestion(
          id: 'missing_ans',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
          correctAnswers: const [],
          answerSource: AnswerSource.missing,
        );
        final ephemeralAi = _makeQuestion(
          id: 'ephemeral_ai',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['矛盾的普遍性与特殊性'],
          source: QuestionSource.aiGenerated,
          inBank: false,
        );
        final unrelated = _makeQuestion(
          id: 'unrelated',
          moduleId: 'mod_shigang',
          knowledgePoints: const ['戊戌变法'],
        );

        await questionRepo.insertQuestions([
          source,
          practiced,
          inProgressOnly,
          exactDiffMod,
          fuzzySameMod,
          sameModOnly,
          missingAns,
          ephemeralAi,
          unrelated,
        ]);

        // Only submitted papers count as practiced.
        await examRepo.savePaper(
          _makePaper(
            id: 'paper_sub',
            questions: [practiced],
            status: ExamPaperStatus.submitted,
          ),
        );
        await examRepo.savePaper(
          _makePaper(
            id: 'paper_wip',
            questions: [inProgressOnly],
            status: ExamPaperStatus.inProgress,
          ),
        );

        final service = buildService(
          MockClient((_) async => fail('Local matcher must not call AI')),
        );

        final results = await service.findLocalUnpracticedSimilar(
          sourceQuestions: [source],
          targetKnowledgePoints: const ['矛盾的普遍性与特殊性'],
          limit: 10,
        );

        // Expected scores:
        // in_progress_only: exact(10) + same_mod(2) = 12
        // exact_diff_mod:   exact(10) + diff_mod(0) = 10
        // fuzzy_same_mod:   fuzzy(4)  + same_mod(2) = 6
        // same_mod_only:    0         + same_mod(2) = 2
        expect(
          results.map((c) => c.existingQuestionId).toList(),
          [
            'in_progress_only',
            'exact_diff_mod',
            'fuzzy_same_mod',
            'same_mod_only',
          ],
        );

        expect(results[0].source, 'imported');
        expect(results[0].similarityReason, contains('矛盾的普遍性与特殊性'));
        expect(results[1].source, 'builtin');
        expect(results[2].similarityReason, isNotEmpty);
        expect(results[3].similarityReason, contains('马原'));
      },
    );

    test('falls back to source question KPs and respects limit', () async {
      final src = _makeQuestion(
        id: 'src_fb',
        moduleId: 'mod_mayuan',
        knowledgePoints: const ['认识论'],
      );
      final q1 = _makeQuestion(
        id: 'q1',
        moduleId: 'mod_mayuan',
        knowledgePoints: const ['认识论'],
        createdAt: 2000,
      );
      final q2 = _makeQuestion(
        id: 'q2',
        moduleId: 'mod_mayuan',
        knowledgePoints: const ['认识论'],
        createdAt: 1000,
      );
      await questionRepo.insertQuestions([src, q1, q2]);

      final service = buildService(
        MockClient((_) async => fail('Local matcher must not call AI')),
      );

      final limited = await service.findLocalUnpracticedSimilar(
        sourceQuestions: [src],
        targetKnowledgePoints: const [],
        limit: 1,
      );

      expect(limited, hasLength(1));
      expect(limited.single.existingQuestionId, 'q1');
    });
  });

  group('startPracticeFromSelectedCandidates', () {
    test(
      'saveAiToBank false persists only checked AI candidates with inBank=false and preserves bank count',
      () async {
        final formalQ = _makeQuestion(id: 'formal_1', inBank: true);
        await questionRepo.insertQuestions([formalQ]);
        final countBefore = await questionRepo.countFormalBankQuestions();
        expect(countBefore, 1);

        final service = buildService(
          MockClient((_) async => fail('Should not call AI')),
        );

        final checkedAi = const SimilarCandidate(
          id: 'cand_1',
          source: 'ai_generated',
          type: QuestionType.single,
          stem: 'AI同类题1（已勾选）',
          options: [
            QuestionOption(key: 'A', text: '选项A'),
            QuestionOption(key: 'B', text: '选项B'),
          ],
          correctAnswers: ['A'],
          explanation: 'AI解析1',
          moduleId: 'mod_mayuan',
          moduleName: '马原',
          targetKnowledgePoint: '唯物论',
          similarityReason: '同考点',
          knowledgePoints: ['唯物论'],
          selected: true,
        );
        final uncheckedAi = checkedAi.copyWith(
          id: 'cand_2',
          stem: 'AI同类题2（未勾选）',
          selected: false,
        );

        final paper = await service.startPracticeFromSelectedCandidates(
          selectedCandidates: [checkedAi, uncheckedAi],
          saveAiToBank: false,
          settings: _makeSettings(),
        );

        expect(await questionRepo.countFormalBankQuestions(), countBefore);
        expect(paper.items, hasLength(1));
        expect(paper.items.single.stem, 'AI同类题1（已勾选）');
        expect(paper.items.single.inBankAtCreation, isFalse);

        final storedPaper = await examRepo.getPaperById(paper.id);
        expect(storedPaper, isNotNull);
        expect(storedPaper!.status, ExamPaperStatus.inProgress);

        final storedQ =
            await questionRepo.getQuestionById(paper.items.single.questionId);
        expect(storedQ, isNotNull);
        expect(storedQ!.source, QuestionSource.aiGenerated);
        expect(storedQ.inBank, isFalse);

        final allQuestions = await questionRepo.queryQuestions(inBankOnly: false);
        expect(allQuestions, hasLength(2)); // formal_1 + checkedAi only
      },
    );

    test(
      'saveAiToBank true inserts AI candidates under an AI-generated pack with inBank=true and reuses local questions',
      () async {
        final localQ = _makeQuestion(
          id: 'local_1',
          stem: '题库现有原题',
          inBank: true,
          source: QuestionSource.imported,
        );
        await questionRepo.insertQuestions([localQ]);
        final countBefore = await questionRepo.countFormalBankQuestions();

        final service = buildService(
          MockClient((_) async => fail('Should not call AI')),
        );

        final localCand = SimilarCandidate(
          id: 'local_local_1',
          source: 'imported',
          existingQuestionId: 'local_1',
          type: localQ.type,
          stem: localQ.stem,
          options: localQ.options,
          correctAnswers: localQ.correctAnswers,
          explanation: localQ.explanation,
          moduleId: localQ.moduleId,
          moduleName: '马原',
          targetKnowledgePoint: '唯物辩证法',
          similarityReason: '同考点',
          knowledgePoints: localQ.knowledgePoints,
          selected: true,
        );
        const aiCand = SimilarCandidate(
          id: 'cand_ai_saved',
          source: 'ai_generated',
          type: QuestionType.multiple,
          stem: 'AI同类题（入库）',
          options: [
            QuestionOption(key: 'A', text: '甲'),
            QuestionOption(key: 'B', text: '乙'),
            QuestionOption(key: 'C', text: '丙'),
          ],
          correctAnswers: ['B', 'A'],
          explanation: '入库解析',
          moduleId: '',
          moduleName: '习思想',
          targetKnowledgePoint: '新发展理念',
          similarityReason: '易混点强化',
          knowledgePoints: ['新发展理念'],
          selected: true,
        );

        final paper = await service.startPracticeFromSelectedCandidates(
          selectedCandidates: [localCand, aiCand],
          saveAiToBank: true,
          settings: _makeSettings(),
        );

        expect(paper.items, hasLength(2));
        expect(paper.items[0].questionId, 'local_1');
        expect(paper.items[1].stem, 'AI同类题（入库）');
        expect(paper.items[1].correctAnswers, ['A', 'B']);
        expect(paper.items[1].moduleId, 'mod_xisixiang');
        expect(paper.items[1].inBankAtCreation, isTrue);

        expect(await questionRepo.countFormalBankQuestions(), countBefore + 1);

        final packs = await questionRepo.getPacks();
        final aiPacks = packs
            .where((p) => p.sourceType == QuestionSource.aiGenerated.storageValue)
            .toList();
        expect(aiPacks, hasLength(1));

        final savedAiQ =
            await questionRepo.getQuestionById(paper.items[1].questionId);
        expect(savedAiQ, isNotNull);
        expect(savedAiQ!.inBank, isTrue);
        expect(savedAiQ.source, QuestionSource.aiGenerated);
        expect(savedAiQ.packId, aiPacks.single.id);
        expect(savedAiQ.moduleId, 'mod_xisixiang');
      },
    );

    test('throws ArgumentError when no candidates are selected', () async {
      final service = buildService(
        MockClient((_) async => fail('Should not call AI')),
      );

      await expectLater(
        () => service.startPracticeFromSelectedCandidates(
          selectedCandidates: const [
            SimilarCandidate(
              id: 'c_unselected',
              source: 'ai_generated',
              type: QuestionType.single,
              stem: '未勾选题目',
              options: [
                QuestionOption(key: 'A', text: 'A'),
                QuestionOption(key: 'B', text: 'B'),
              ],
              correctAnswers: ['A'],
              explanation: '',
              moduleId: 'mod_mayuan',
              moduleName: '马原',
              targetKnowledgePoint: '',
              similarityReason: '',
              knowledgePoints: [],
              selected: false,
            ),
          ],
          saveAiToBank: false,
          settings: _makeSettings(),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('generateAndCacheDeepAnalysis', () {
    test('calls AI with mistake context and caches analysis in mistake_records',
        () async {
      final q = _makeQuestion(
        id: 'm_q1',
        stem: '商品的二因素是指',
        options: const [
          QuestionOption(key: 'A', text: '使用价值和价值'),
          QuestionOption(key: 'B', text: '具体劳动和抽象劳动'),
          QuestionOption(key: 'C', text: '交换价值和价值'),
          QuestionOption(key: 'D', text: '个别劳动时间和社会必要劳动时间'),
        ],
        correctAnswers: const ['A'],
        knowledgePoints: const ['商品二因素'],
      );
      final mistake = _makeMistake(
        questionId: 'm_q1',
        lastWrongChoices: const ['B'],
        note: '总是和劳动二重性混淆',
      );
      await questionRepo.insertQuestions([q]);
      await mistakeRepo.upsertRecord(mistake);

      Map<String, dynamic>? capturedBody;
      final service = buildService(
        MockClient((request) async {
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return _chatRawResponse('【错因剖析】将商品二因素与劳动二重性混淆。');
        }),
      );

      final analysis = await service.generateAndCacheDeepAnalysis(
        question: q,
        mistake: mistake,
        settings: _makeSettings(),
      );

      expect(analysis, '【错因剖析】将商品二因素与劳动二重性混淆。');

      final messages = capturedBody!['messages'] as List<dynamic>;
      final systemMsg = (messages[0] as Map)['content'] as String;
      final userMsg = (messages[1] as Map)['content'] as String;
      expect(systemMsg, contains('联网'));
      expect(userMsg, contains('商品的二因素是指'));
      expect(userMsg, contains('B'));
      expect(userMsg, contains('总是和劳动二重性混淆'));
      expect(userMsg, contains('商品二因素'));

      final reloaded = await mistakeRepo.getByQuestionId('m_q1');
      expect(reloaded, isNotNull);
      expect(reloaded!.aiDeepAnalysis, '【错因剖析】将商品二因素与劳动二重性混淆。');
    });

    test('returns analysis gracefully when mistake is null and no DB row exists',
        () async {
      final q = _makeQuestion(id: 'm_q_none');
      await questionRepo.insertQuestions([q]);

      final service = buildService(
        MockClient((_) async => _chatRawResponse('【逐项辨析】A 项正确。')),
      );

      final analysis = await service.generateAndCacheDeepAnalysis(
        question: q,
        mistake: null,
        settings: _makeSettings(),
      );

      expect(analysis, '【逐项辨析】A 项正确。');
      expect(await mistakeRepo.getByQuestionId('m_q_none'), isNull);
    });
  });
}
