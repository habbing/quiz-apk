import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/data/question_repository.dart';
import 'package:politics_quiz_app/data/sample_pack.dart';
import 'package:politics_quiz_app/data/session_repository.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/import_job.dart';
import 'package:politics_quiz_app/models/module.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/ai_import_organizer.dart';
import 'package:politics_quiz_app/services/local_question_parser.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

AppSettings _makeSettings({String apiKey = 'sk-test-key'}) {
  return AppSettings.defaults().copyWith(
    baseUrl: 'https://api.deepseek.com/v1',
    apiKey: apiKey,
    model: 'deepseek-chat',
  );
}

http.Response _chatJsonResponse(Object payload, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(
      jsonEncode({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': jsonEncode(payload),
            },
          },
        ],
      }),
    ),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

Question _makeDbQuestion({
  required String id,
  required String stem,
  required List<QuestionOption> options,
  required QuestionSource source,
  required List<String> knowledgePoints,
  String moduleId = 'mod_mayuan',
  List<String> correctAnswers = const ['A'],
  AnswerSource answerSource = AnswerSource.provided,
  bool inBank = true,
  QuestionType type = QuestionType.single,
}) {
  return Question(
    id: id,
    packId: 'pack_1',
    type: type,
    stem: stem,
    options: options,
    correctAnswers: correctAnswers,
    explanation: '原解析',
    moduleId: moduleId,
    knowledgePoints: knowledgePoints,
    source: source,
    answerSource: answerSource,
    aiEnriched: false,
    inBank: inBank,
    contentHash: computeContentHash(type: type, stem: stem, options: options),
    createdAt: 1000,
    updatedAt: 1000,
  );
}

String _buildStructuredText(int count, {bool includeAnswers = true}) {
  final buffer = StringBuffer();
  for (var i = 1; i <= count; i++) {
    buffer.writeln('$i. 第$i题测试题干内容是什么？');
    buffer.writeln('A. 第$i题选项甲');
    buffer.writeln('B. 第$i题选项乙');
    buffer.writeln('C. 第$i题选项丙');
    buffer.writeln('D. 第$i题选项丁');
    if (includeAnswers) {
      buffer.writeln('答案：A');
    }
    buffer.writeln();
  }
  return buffer.toString();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Database db;
  late QuestionRepository questionRepo;
  late SessionRepository sessionRepo;

  setUp(() async {
    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    questionRepo = QuestionRepository(db);
    sessionRepo = SessionRepository(db);
    await questionRepo.createPack(
      const QuestionPack(
        id: 'pack_1',
        name: '测试题包',
        sourceType: 'import',
        createdAt: 1000,
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('AiImportOrganizer', () {
    test('Mode 1 prompt includes ONLY imported knowledge points and forbids external syllabus',
        () async {
      final modules = await questionRepo.getModules();
      final sample = SamplePackData.buildPackAndQuestions({
        for (final m in modules) m.name: m.id,
      });
      await questionRepo.createPack(sample.pack);
      await questionRepo.insertQuestions(sample.questions);
      await questionRepo.insertQuestions([
        _makeDbQuestion(
          id: 'imp_1',
          stem: '用户自建导入题干',
          options: const [
            QuestionOption(key: 'A', text: '甲'),
            QuestionOption(key: 'B', text: '乙'),
          ],
          source: QuestionSource.imported,
          knowledgePoints: const ['用户专属标签Alpha', '用户专属标签Beta'],
        ),
        _makeDbQuestion(
          id: 'ai_1',
          stem: 'AI生成临时题',
          options: const [
            QuestionOption(key: 'A', text: '丙'),
            QuestionOption(key: 'B', text: '丁'),
          ],
          source: QuestionSource.aiGenerated,
          knowledgePoints: const ['禁止泄露的AI标签'],
        ),
      ]);

      final sampleQuestions = await questionRepo.queryQuestions(
        source: QuestionSource.builtin,
      );
      final sampleOnlyTags = sampleQuestions
          .expand((q) => q.knowledgePoints)
          .toSet()
          .difference({'用户专属标签Alpha', '用户专属标签Beta'});
      expect(sampleOnlyTags, isNotEmpty);

      Map<String, dynamic>? capturedRequest;
      final mockClient = MockClient((request) async {
        capturedRequest = jsonDecode(request.body) as Map<String, dynamic>;
        final userContent = ((capturedRequest!['messages'] as List<dynamic>)[1]
            as Map<String, dynamic>)['content'] as String;
        final userJson = jsonDecode(userContent) as Map<String, dynamic>;
        final items = userJson['questions'] as List<dynamic>;
        return _chatJsonResponse({
          'items': [
            for (final item in items)
              {
                'localId': (item as Map<String, dynamic>)['localId'],
                'module': '马原',
                'knowledgePoints': ['用户专属标签Alpha'],
                'explanation': 'AI补充解析',
                'inferredAnswers': ['B'],
              },
          ],
        });
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final result = await organizer.organizeText(
        sourceName: 'test.txt',
        rawText: _buildStructuredText(2),
        settings: _makeSettings(),
      );

      expect(result.enrichedCount, 2);
      expect(capturedRequest, isNotNull);

      final messages = capturedRequest!['messages'] as List<dynamic>;
      final systemPrompt =
          (messages[0] as Map<String, dynamic>)['content'] as String;
      final userPrompt =
          (messages[1] as Map<String, dynamic>)['content'] as String;
      final combinedPrompt = '$systemPrompt\n$userPrompt';

      expect(combinedPrompt, contains('用户专属标签Alpha'));
      expect(combinedPrompt, contains('用户专属标签Beta'));
      expect(combinedPrompt, isNot(contains('禁止泄露的AI标签')));
      for (final builtinTag in sampleOnlyTags) {
        expect(combinedPrompt, isNot(contains(builtinTag)));
      }
      expect(
        systemPrompt,
        contains(
          '知识点(knowledgePoints)必须严格只从题目自身内容提炼，并优先复用下方列出的用户已有题库知识点名称；严禁引入外部考纲或搜索补充未在题库中出现的知识点。',
        ),
      );
    });

    test('Mode 1 preserves all 25 questions when batch 2 fails after retry',
        () async {
      var batchCall = 0;
      final mockClient = MockClient((request) async {
        batchCall++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final userContent = ((body['messages'] as List<dynamic>)[1]
            as Map<String, dynamic>)['content'] as String;
        final userJson = jsonDecode(userContent) as Map<String, dynamic>;
        final items = userJson['questions'] as List<dynamic>;

        if (batchCall == 1) {
          expect(items, hasLength(12));
          return _chatJsonResponse({
            'items': [
              for (final item in items)
                {
                  'localId': (item as Map<String, dynamic>)['localId'],
                  'module': '马原',
                  'knowledgePoints': ['测试考点'],
                  'explanation': '已整理',
                },
            ],
          });
        }

        // Batch 2 fails initially and on its single retry.
        return http.Response('Server Error', 500);
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final result = await organizer.organizeText(
        sourceName: '25q.txt',
        rawText: _buildStructuredText(25),
        settings: _makeSettings(),
      );

      // 1 call for batch 1 + 2 calls (initial + 1 retry) for batch 2.
      expect(batchCall, 3);
      expect(result.candidates, hasLength(25));
      expect(result.enrichedCount, 12);
      expect(result.unenrichedCount, 13);
      expect(result.warningMessage, isNotNull);
      expect(
        result.candidates.take(12).every((c) => c.aiEnriched),
        isTrue,
      );
      expect(
        result.candidates.skip(12).every((c) => !c.aiEnriched),
        isTrue,
      );
    });

    test('Mode 1 retries transient 500 once and finishes all batches', () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        if (callCount == 1) {
          return http.Response('Temporary Error', 500);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final userContent = ((body['messages'] as List<dynamic>)[1]
            as Map<String, dynamic>)['content'] as String;
        final items =
            (jsonDecode(userContent) as Map<String, dynamic>)['questions']
                as List<dynamic>;
        return _chatJsonResponse({
          'items': [
            for (final item in items)
              {
                'localId': (item as Map<String, dynamic>)['localId'],
                'module': '马原',
                'knowledgePoints': ['重试成功标签'],
                'explanation': '重试后解析',
              },
          ],
        });
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final result = await organizer.organizeText(
        sourceName: 'retry.txt',
        rawText: _buildStructuredText(2),
        settings: _makeSettings(),
      );

      expect(callCount, 2);
      expect(result.enrichedCount, 2);
      expect(result.unenrichedCount, 0);
      expect(result.warningMessage, isNull);
    });

    test('Mode 1 tags missing AI-inferred answers as aiInferred and keeps provided answers',
        () async {
      const rawText = '''
1. 第一题已有答案？
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁
答案：A

2. 第二题缺失答案？
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁
''';

      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final userContent = ((body['messages'] as List<dynamic>)[1]
            as Map<String, dynamic>)['content'] as String;
        final items =
            (jsonDecode(userContent) as Map<String, dynamic>)['questions']
                as List<dynamic>;
        return _chatJsonResponse({
          'items': [
            {
              'localId': (items[0] as Map<String, dynamic>)['localId'],
              'module': '史纲',
              'knowledgePoints': ['标签一'],
              'explanation': '第1题解析',
              'inferredAnswers': ['C'],
            },
            {
              'localId': (items[1] as Map<String, dynamic>)['localId'],
              'module': '毛中特',
              'knowledgePoints': ['标签二'],
              'explanation': '第2题解析',
              'inferredAnswers': ['ｄ', 'ｂ'],
            },
          ],
        });
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final result = await organizer.organizeText(
        sourceName: 'answers.txt',
        rawText: rawText,
        settings: _makeSettings(),
      );

      expect(result.candidates, hasLength(2));
      expect(result.candidates[0].correctAnswers, ['A']);
      expect(result.candidates[0].answerSource, AnswerSource.provided);
      expect(result.candidates[1].correctAnswers, ['B', 'D']);
      expect(result.candidates[1].answerSource, AnswerSource.aiInferred);
      expect(result.candidates[1].type, QuestionType.multiple);
    });

    test('gracefully runs local-only parse without HTTP when apiKey empty or useAi false',
        () async {
      var httpCalls = 0;
      final mockClient = MockClient((request) async {
        httpCalls++;
        return _chatJsonResponse({});
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final noKeyResult = await organizer.organizeText(
        sourceName: 'local.txt',
        rawText: _buildStructuredText(2),
        settings: _makeSettings(apiKey: '   '),
      );
      expect(httpCalls, 0);
      expect(noKeyResult.candidates, hasLength(2));
      expect(noKeyResult.enrichedCount, 0);
      expect(noKeyResult.unenrichedCount, 2);

      final disabledAiResult = await organizer.organizeText(
        sourceName: 'local2.txt',
        rawText: _buildStructuredText(2),
        settings: _makeSettings(),
        useAi: false,
      );
      expect(httpCalls, 0);
      expect(disabledAiResult.candidates, hasLength(2));
      expect(disabledAiResult.enrichedCount, 0);
      expect(disabledAiResult.unenrichedCount, 2);
    });

    test('Mode 2 splits 5000-char text, pauses after chunk 1, resumes, deduplicates overlap, and deletes job',
        () async {
      final buffer = StringBuffer();
      var idx = 0;
      while (buffer.length < 5000) {
        buffer.writeln('这是第${idx.toString().padLeft(3, '0')}段非结构化政治学习笔记文本内容，用于测试分块解析与重叠去重逻辑。');
        idx++;
      }
      final fullText = buffer.toString();
      expect(fullText.length, greaterThanOrEqualTo(5000));

      final overlapQuestion = {
        'type': 'single',
        'stem': '重叠边界重复题目是什么？',
        'options': [
          {'key': 'A', 'text': '重叠甲'},
          {'key': 'B', 'text': '重叠乙'},
        ],
        'correctAnswers': ['A'],
        'answerSource': 'provided',
        'explanation': '重叠解析',
        'module': '马原',
        'knowledgePoints': ['分块知识点'],
      };

      var chunkCalls = 0;
      final chunkLengths = <int>[];
      final mockClient = MockClient((request) async {
        chunkCalls++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final userContent = ((body['messages'] as List<dynamic>)[1]
            as Map<String, dynamic>)['content'] as String;
        chunkLengths.add(userContent.length);

        if (chunkCalls == 1) {
          return _chatJsonResponse({
            'questions': [
              {
                'type': 'single',
                'stem': '第一段提取的题目？',
                'options': [
                  {'key': 'A', 'text': '一甲'},
                  {'key': 'B', 'text': '一乙'},
                ],
                'correctAnswers': ['A'],
                'answerSource': 'provided',
                'explanation': '解析一',
                'module': '马原',
                'knowledgePoints': ['分块知识点'],
              },
              overlapQuestion,
            ],
          });
        }
        if (chunkCalls == 2) {
          return _chatJsonResponse({
            'questions': [
              overlapQuestion,
              {
                'type': 'single',
                'stem': '第二段提取的题目？',
                'options': [
                  {'key': 'A', 'text': '二甲'},
                  {'key': 'B', 'text': '二乙'},
                ],
                'correctAnswers': ['B'],
                'answerSource': 'ai_inferred',
                'explanation': '解析二',
                'module': '史纲',
                'knowledgePoints': ['分块知识点'],
              },
            ],
          });
        }
        return _chatJsonResponse({
          'questions': [
            {
              'type': 'single',
              'stem': '第三段提取的题目？',
              'options': [
                {'key': 'A', 'text': '三甲'},
                {'key': 'B', 'text': '三乙'},
              ],
              'correctAnswers': ['A'],
              'answerSource': 'provided',
              'explanation': '解析三',
              'module': '思修',
              'knowledgePoints': ['分块知识点'],
            },
          ],
        });
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final cancelToken = ImportCancellationToken();
      final pausedResult = await organizer.organizeText(
        sourceName: 'long_notes.txt',
        rawText: fullText,
        settings: _makeSettings(),
        forceAiDirect: true,
        cancelToken: cancelToken,
        onProgress: (progress) {
          if (progress.usedAiDirectMode && progress.processed == 1) {
            cancelToken.cancel();
          }
        },
      );

      expect(chunkCalls, 1);
      expect(pausedResult.resumableJobId, isNotNull);
      expect(pausedResult.candidates, hasLength(2));

      final savedJob = await sessionRepo.getActiveImportJob();
      expect(savedJob, isNotNull);
      expect(savedJob!.id, pausedResult.resumableJobId);
      expect(savedJob.completedChunks, 1);
      expect(savedJob.totalChunks, 3);
      expect(savedJob.status, ImportJobStatus.paused);

      final resumedResult = await organizer.resumeImportJob(
        job: savedJob,
        settings: _makeSettings(),
      );

      expect(chunkCalls, 3);
      expect(chunkLengths, hasLength(3));
      expect(resumedResult.resumableJobId, isNull);
      expect(resumedResult.warningMessage, isNull);
      // 1st + overlap (deduplicated once) + 2nd + 3rd = 4 unique questions.
      expect(resumedResult.candidates, hasLength(4));
      final stems = resumedResult.candidates.map((c) => c.stem).toList();
      expect(
        stems,
        [
          '第一段提取的题目？',
          '重叠边界重复题目是什么？',
          '第二段提取的题目？',
          '第三段提取的题目？',
        ],
      );
      expect(resumedResult.candidates[2].answerSource, AnswerSource.aiInferred);

      final activeAfterComplete = await sessionRepo.getActiveImportJob();
      expect(activeAfterComplete, isNull);
    });

    test('annotateDuplicates marks exactContent as skip and stemOnly as keepBoth',
        () async {
      final exactOpts = const [
        QuestionOption(key: 'A', text: '甲选项'),
        QuestionOption(key: 'B', text: '乙选项'),
      ];
      final diffOpts = const [
        QuestionOption(key: 'A', text: '完全不同的选项一'),
        QuestionOption(key: 'B', text: '完全不同的选项二'),
      ];

      await questionRepo.insertQuestions([
        _makeDbQuestion(
          id: 'existing_exact',
          stem: '完全相同的题干？',
          options: exactOpts,
          source: QuestionSource.imported,
          knowledgePoints: const ['标签'],
        ),
        _makeDbQuestion(
          id: 'existing_stem',
          stem: '仅题干相同的题目？',
          options: exactOpts,
          source: QuestionSource.imported,
          knowledgePoints: const ['标签'],
        ),
      ]);

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final candidates = [
        buildCandidateQuestion(
          localId: 'c_exact',
          stem: '完全相同的题干？',
          options: exactOpts,
          answers: const ['A'],
        ),
        buildCandidateQuestion(
          localId: 'c_stem',
          stem: '仅题干相同的题目？',
          options: diffOpts,
          answers: const ['B'],
        ),
        buildCandidateQuestion(
          localId: 'c_unique',
          stem: '全新不重复的题目？',
          options: diffOpts,
          answers: const ['A'],
        ),
      ];

      final annotated = await organizer.annotateDuplicates(candidates);

      expect(annotated[0].duplicateKind, DuplicateKind.exactContent);
      expect(annotated[0].duplicateQuestionId, 'existing_exact');
      expect(annotated[0].resolution, ImportResolution.skip);

      expect(annotated[1].duplicateKind, DuplicateKind.stemOnly);
      expect(annotated[1].duplicateQuestionId, 'existing_stem');
      expect(annotated[1].resolution, ImportResolution.keepBoth);

      expect(annotated[2].duplicateKind, DuplicateKind.none);
      expect(annotated[2].duplicateQuestionId, isNull);
      expect(annotated[2].resolution, ImportResolution.keepBoth);
    });

    test('enrichExistingQuestions updates DB records and preserves provided answers',
        () async {
      final q = _makeDbQuestion(
        id: 'q_existing',
        stem: '待补全的题目',
        options: const [
          QuestionOption(key: 'A', text: '选项A'),
          QuestionOption(key: 'B', text: '选项B'),
        ],
        source: QuestionSource.imported,
        knowledgePoints: const [],
        correctAnswers: const [],
        answerSource: AnswerSource.missing,
        moduleId: 'mod_other',
      );
      await questionRepo.insertQuestions([q]);

      final mockClient = MockClient((request) async {
        return _chatJsonResponse({
          'items': [
            {
              'localId': 'q_existing',
              'module': '史纲',
              'knowledgePoints': ['补全标签'],
              'explanation': '补全后的解析',
              'inferredAnswers': ['B'],
            },
          ],
        });
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final stats = await organizer.enrichExistingQuestions(
        questions: [q],
        settings: _makeSettings(),
      );

      expect(stats.enriched, 1);
      expect(stats.failed, 0);

      final updated = await questionRepo.getQuestionById('q_existing');
      expect(updated, isNotNull);
      expect(updated!.moduleId, 'mod_shigang');
      expect(updated.knowledgePoints, ['补全标签']);
      expect(updated.explanation, '补全后的解析');
      expect(updated.correctAnswers, ['B']);
      expect(updated.answerSource, AnswerSource.aiInferred);
      expect(updated.aiEnriched, isTrue);
    });

    test('Mode 1 mid-run cancel preserves all 25 questions with unenriched tail',
        () async {
      var batchCall = 0;
      final cancelToken = ImportCancellationToken();
      final mockClient = MockClient((request) async {
        batchCall++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final userContent = ((body['messages'] as List<dynamic>)[1]
            as Map<String, dynamic>)['content'] as String;
        final items =
            (jsonDecode(userContent) as Map<String, dynamic>)['questions']
                as List<dynamic>;
        return _chatJsonResponse({
          'items': [
            for (final item in items)
              {
                'localId': (item as Map<String, dynamic>)['localId'],
                'module': '马原',
                'knowledgePoints': ['取消测试标签'],
                'explanation': '已完成整理',
              },
          ],
        });
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final result = await organizer.organizeText(
        sourceName: 'cancel_mode1.txt',
        rawText: _buildStructuredText(25),
        settings: _makeSettings(),
        cancelToken: cancelToken,
        onProgress: (progress) {
          if (!progress.usedAiDirectMode && progress.processed == 12) {
            cancelToken.cancel();
          }
        },
      );

      expect(batchCall, 1);
      expect(result.candidates, hasLength(25));
      expect(result.enrichedCount, 12);
      expect(result.unenrichedCount, 13);
      expect(result.warningMessage, contains('已取消'));
      expect(result.candidates.take(12).every((c) => c.aiEnriched), isTrue);
      expect(result.candidates.skip(12).every((c) => !c.aiEnriched), isTrue);
    });

    test('Mode 2 prompt enforces strict user-bank-only knowledge points and newline chunk overlap',
        () async {
      final modules = await questionRepo.getModules();
      final sample = SamplePackData.buildPackAndQuestions({
        for (final m in modules) m.name: m.id,
      });
      await questionRepo.createPack(sample.pack);
      await questionRepo.insertQuestions(sample.questions);
      await questionRepo.insertQuestions([
        _makeDbQuestion(
          id: 'imp_kp',
          stem: '用户已导入题干',
          options: const [
            QuestionOption(key: 'A', text: '甲'),
            QuestionOption(key: 'B', text: '乙'),
          ],
          source: QuestionSource.imported,
          knowledgePoints: const ['用户独有标签Omega'],
        ),
      ]);

      final sampleOnlyTags = sample.questions
          .expand((q) => q.knowledgePoints)
          .toSet()
          .difference({'用户独有标签Omega'});

      String? capturedSystemPrompt;
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        capturedSystemPrompt =
            ((body['messages'] as List<dynamic>)[0] as Map<String, dynamic>)['content']
                as String;
        return _chatJsonResponse({'questions': []});
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      await organizer.organizeText(
        sourceName: 'unstructured.txt',
        rawText: '一段没有题号和选项结构的自由文本学习笔记内容。',
        settings: _makeSettings(),
        forceAiDirect: true,
      );

      expect(capturedSystemPrompt, isNotNull);
      expect(capturedSystemPrompt, contains('用户独有标签Omega'));
      expect(
        capturedSystemPrompt,
        contains(AiImportOrganizer.knowledgePointProvenanceRule),
      );
      for (final tag in sampleOnlyTags) {
        expect(capturedSystemPrompt, isNot(contains(tag)));
      }

      // Verify chunking cuts on newline boundaries and overlaps >= 200 chars.
      final buf = StringBuffer();
      var lineNo = 0;
      while (buf.length < 5200) {
        buf.writeln('第${lineNo.toString().padLeft(3, '0')}行政治笔记用于分块边界与重叠检测。');
        lineNo++;
      }
      final full = buf.toString();
      final chunks = AiImportOrganizer.splitTextIntoChunks(full);
      expect(chunks.length, 3);
      expect(chunks[0].length, lessThanOrEqualTo(2400));
      expect(chunks[1].length, lessThanOrEqualTo(2400));
      expect(chunks[0].endsWith('\n'), isTrue);
      expect(chunks[1].endsWith('\n'), isTrue);
      final tailOfFirst = chunks[0].substring(chunks[0].length - 200);
      expect(chunks[1], contains(tailOfFirst));
    });

    test('Mode 1 fails fast in 1 HTTP call on HTTP 401, 403, 400, and 404',
        () async {
      for (final statusCode in [401, 403, 400, 404]) {
        var callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          return http.Response('Client error $statusCode', statusCode);
        });

        final organizer = AiImportOrganizer(
          localParser: const LocalQuestionParser(),
          aiClient: OpenAiCompatClient(httpClient: mockClient),
          questionRepo: questionRepo,
          sessionRepo: sessionRepo,
        );

        final result = await organizer.organizeText(
          sourceName: 'err_$statusCode.txt',
          rawText: _buildStructuredText(2),
          settings: _makeSettings(),
        );

        expect(
          callCount,
          1,
          reason: 'HTTP $statusCode should fail fast without retrying',
        );
        expect(result.candidates, hasLength(2));
        expect(result.enrichedCount, 0);
        expect(result.unenrichedCount, 2);
        expect(result.warningMessage, isNotNull);
      }
    });

    test('enrichExistingQuestions exits after 1 HTTP call on HTTP 401/403',
        () async {
      final questions = [
        for (var i = 1; i <= 13; i++)
          _makeDbQuestion(
            id: 'auth_q_$i',
            stem: '鉴权失败测试题干 $i',
            options: const [
              QuestionOption(key: 'A', text: '甲'),
              QuestionOption(key: 'B', text: '乙'),
            ],
            source: QuestionSource.imported,
            knowledgePoints: const [],
          ),
      ];
      await questionRepo.insertQuestions(questions);

      for (final statusCode in [401, 403]) {
        var callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          return http.Response('Auth error $statusCode', statusCode);
        });

        final organizer = AiImportOrganizer(
          localParser: const LocalQuestionParser(),
          aiClient: OpenAiCompatClient(httpClient: mockClient),
          questionRepo: questionRepo,
          sessionRepo: sessionRepo,
        );

        final stats = await organizer.enrichExistingQuestions(
          questions: questions,
          settings: _makeSettings(),
        );

        expect(
          callCount,
          1,
          reason: 'HTTP $statusCode should not retry before early exit',
        );
        expect(stats.enriched, 0);
        expect(stats.failed, 13);
      }
    });

    test('Mode 1 makes exactly 2 HTTP calls on persistent malformed non-JSON',
        () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'role': 'assistant',
                    'content': '这不是 JSON，只是普通自然语言回复 $callCount',
                  },
                },
              ],
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(httpClient: mockClient),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      final result = await organizer.organizeText(
        sourceName: 'bad_json.txt',
        rawText: _buildStructuredText(2),
        settings: _makeSettings(),
      );

      // Exactly 2 HTTP calls from chatJson()'s single JSON retry, NOT 4.
      expect(callCount, 2);
      expect(result.candidates, hasLength(2));
      expect(result.enrichedCount, 0);
      expect(result.unenrichedCount, 2);
      expect(result.warningMessage, isNotNull);
    });

    test('Mode 1 retries transient HTTP 429 and 500 once and succeeds',
        () async {
      for (final statusCode in [429, 500]) {
        var callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          if (callCount == 1) {
            return http.Response('Transient $statusCode', statusCode);
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final userContent = ((body['messages'] as List<dynamic>)[1]
              as Map<String, dynamic>)['content'] as String;
          final items =
              (jsonDecode(userContent) as Map<String, dynamic>)['questions']
                  as List<dynamic>;
          return _chatJsonResponse({
            'items': [
              for (final item in items)
                {
                  'localId': (item as Map<String, dynamic>)['localId'],
                  'module': '马原',
                  'knowledgePoints': ['重试成功$statusCode'],
                  'explanation': '重试后解析',
                },
            ],
          });
        });

        final organizer = AiImportOrganizer(
          localParser: const LocalQuestionParser(),
          aiClient: OpenAiCompatClient(httpClient: mockClient),
          questionRepo: questionRepo,
          sessionRepo: sessionRepo,
        );

        final result = await organizer.organizeText(
          sourceName: 'transient_$statusCode.txt',
          rawText: _buildStructuredText(2),
          settings: _makeSettings(),
        );

        expect(callCount, 2, reason: 'HTTP $statusCode should retry once');
        expect(result.enrichedCount, 2);
        expect(result.unenrichedCount, 0);
        expect(result.warningMessage, isNull);
      }
    });

    test('Mode 1 retries once on timeout, network error, and schema mismatch',
        () async {
      final scenarios = <({String name, Object Function() failure})>[
        (
          name: 'timeout',
          failure: () => throw TimeoutException('request timed out'),
        ),
        (
          name: 'network',
          failure: () => throw http.ClientException('connection reset'),
        ),
        (
          name: 'schema_mismatch',
          failure: () => _chatJsonResponse({'unexpected': []}),
        ),
      ];

      for (final scenario in scenarios) {
        var callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          if (callCount == 1) {
            final res = scenario.failure();
            return res as http.Response;
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final userContent = ((body['messages'] as List<dynamic>)[1]
              as Map<String, dynamic>)['content'] as String;
          final items =
              (jsonDecode(userContent) as Map<String, dynamic>)['questions']
                  as List<dynamic>;
          return _chatJsonResponse({
            'items': [
              for (final item in items)
                {
                  'localId': (item as Map<String, dynamic>)['localId'],
                  'module': '马原',
                  'knowledgePoints': ['恢复标签'],
                  'explanation': '恢复后解析',
                },
            ],
          });
        });

        final organizer = AiImportOrganizer(
          localParser: const LocalQuestionParser(),
          aiClient: OpenAiCompatClient(httpClient: mockClient),
          questionRepo: questionRepo,
          sessionRepo: sessionRepo,
        );

        final result = await organizer.organizeText(
          sourceName: '${scenario.name}.txt',
          rawText: _buildStructuredText(2),
          settings: _makeSettings(),
        );

        expect(callCount, 2, reason: '${scenario.name} should retry once');
        expect(result.enrichedCount, 2);
        expect(result.unenrichedCount, 0);
        expect(result.warningMessage, isNull);
      }
    });

    test(
        'annotateDuplicates and organizeText honor inBankOnly=false to detect duplicates against mistake-only questions',
        () async {
      const options = [
        QuestionOption(key: 'A', text: '选项甲'),
        QuestionOption(key: 'B', text: '选项乙'),
        QuestionOption(key: 'C', text: '选项丙'),
        QuestionOption(key: 'D', text: '选项丁'),
      ];
      final mistakeOnlyQ = _makeDbQuestion(
        id: 'q_mistake_only',
        stem: '仅错题本重复检测题干是什么？',
        options: options,
        source: QuestionSource.imported,
        knowledgePoints: const ['错题标签'],
        inBank: false,
      ).copyWith(packId: DatabaseHelper.mistakeImportPackId);
      await questionRepo.insertQuestions([mistakeOnlyQ]);

      final organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(
          httpClient: MockClient((_) async => _chatJsonResponse({'items': []})),
        ),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );

      const rawText = '''
1. 仅错题本重复检测题干是什么？
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁
答案：A
''';

      final bankOnlyResult = await organizer.organizeText(
        sourceName: 'mistakes.txt',
        rawText: rawText,
        settings: _makeSettings(apiKey: ''),
        useAi: false,
      );
      expect(bankOnlyResult.candidates, hasLength(1));
      expect(bankOnlyResult.candidates.single.duplicateKind, DuplicateKind.none);

      final allQuestionsResult = await organizer.organizeText(
        sourceName: 'mistakes.txt',
        rawText: rawText,
        settings: _makeSettings(apiKey: ''),
        useAi: false,
        duplicateInBankOnly: false,
      );
      expect(allQuestionsResult.candidates, hasLength(1));
      expect(
        allQuestionsResult.candidates.single.duplicateKind,
        DuplicateKind.exactContent,
      );
      expect(
        allQuestionsResult.candidates.single.duplicateQuestionId,
        'q_mistake_only',
      );
      expect(
        allQuestionsResult.candidates.single.resolution,
        ImportResolution.skip,
      );

      final directAnnotated = await organizer.annotateDuplicates(
        [
          ParsedCandidateQuestion(
            localId: 'cand_1',
            type: QuestionType.single,
            stem: mistakeOnlyQ.stem,
            options: options,
            correctAnswers: const ['A'],
            explanation: '',
            moduleId: 'mod_mayuan',
            suggestedModuleName: '马原',
            knowledgePoints: const [],
            answerSource: AnswerSource.provided,
            aiEnriched: false,
            contentHash: mistakeOnlyQ.contentHash,
            normalizedStem: normalizeStemForWarning(mistakeOnlyQ.stem),
          ),
        ],
        inBankOnly: false,
      );
      expect(directAnnotated.single.duplicateKind, DuplicateKind.exactContent);
      expect(directAnnotated.single.duplicateQuestionId, 'q_mistake_only');
      expect(directAnnotated.single.resolution, ImportResolution.skip);
    });

    test(
        'organizeText Mode 1, Mode 2 (complete and paused/error), and resumeImportJob forward duplicateInBankOnly=false',
        () async {
      const options = [
        QuestionOption(key: 'A', text: '选项甲'),
        QuestionOption(key: 'B', text: '选项乙'),
        QuestionOption(key: 'C', text: '选项丙'),
        QuestionOption(key: 'D', text: '选项丁'),
      ];
      final mistakeOnlyQ = _makeDbQuestion(
        id: 'q_mistake_ai',
        stem: 'AI路径错题查重题干是什么？',
        options: options,
        source: QuestionSource.imported,
        knowledgePoints: const ['错题标签'],
        inBank: false,
      ).copyWith(packId: DatabaseHelper.mistakeImportPackId);
      await questionRepo.insertQuestions([mistakeOnlyQ]);

      const rawText = '''
1. AI路径错题查重题干是什么？
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁
答案：A
''';

      Map<String, dynamic> directQuestionJson() => {
            'type': 'single',
            'stem': mistakeOnlyQ.stem,
            'options': [
              for (final o in options) {'key': o.key, 'text': o.text},
            ],
            'correctAnswers': ['A'],
            'explanation': 'AI解析',
            'module': '马原',
            'knowledgePoints': ['错题标签'],
          };

      // Mode 1 enrichment (useAi: true, duplicateInBankOnly: false).
      final mode1Organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final userContent = ((body['messages'] as List<dynamic>)[1]
                as Map<String, dynamic>)['content'] as String;
            final items =
                (jsonDecode(userContent) as Map<String, dynamic>)['questions']
                    as List<dynamic>;
            return _chatJsonResponse({
              'items': [
                for (final item in items)
                  {
                    'localId': (item as Map<String, dynamic>)['localId'],
                    'module': '马原',
                    'knowledgePoints': ['错题标签'],
                    'explanation': '补全解析',
                  },
              ],
            });
          }),
        ),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );
      final mode1Result = await mode1Organizer.organizeText(
        sourceName: 'm1.txt',
        rawText: rawText,
        settings: _makeSettings(),
        duplicateInBankOnly: false,
      );
      expect(mode1Result.candidates.single.duplicateKind,
          DuplicateKind.exactContent);
      expect(mode1Result.candidates.single.duplicateQuestionId, 'q_mistake_ai');
      expect(mode1Result.candidates.single.resolution, ImportResolution.skip);

      // Mode 2 complete (forceAiDirect: true, duplicateInBankOnly: false).
      final mode2Organizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(
          httpClient: MockClient(
            (_) async => _chatJsonResponse({'questions': [directQuestionJson()]}),
          ),
        ),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );
      final mode2Result = await mode2Organizer.organizeText(
        sourceName: 'm2.txt',
        rawText: rawText,
        settings: _makeSettings(),
        forceAiDirect: true,
        duplicateInBankOnly: false,
      );
      expect(mode2Result.candidates.single.duplicateKind,
          DuplicateKind.exactContent);
      expect(mode2Result.candidates.single.duplicateQuestionId, 'q_mistake_ai');

      // Mode 2 paused/error path with multi-chunk text.
      final longRaw =
          '$rawText\n${List.filled(140, '这是一段用于触发多段解析的占位政治复习材料。').join('\n')}';
      var chunkCalls = 0;
      final pausedOrganizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(
          httpClient: MockClient((_) async {
            chunkCalls++;
            if (chunkCalls == 1) {
              return _chatJsonResponse({'questions': [directQuestionJson()]});
            }
            return http.Response('Unauthorized', 401);
          }),
        ),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );
      final pausedResult = await pausedOrganizer.organizeText(
        sourceName: 'm2_paused.txt',
        rawText: longRaw,
        settings: _makeSettings(),
        forceAiDirect: true,
        duplicateInBankOnly: false,
      );
      expect(pausedResult.resumableJobId, isNotNull);
      expect(pausedResult.candidates.single.duplicateKind,
          DuplicateKind.exactContent);
      expect(
          pausedResult.candidates.single.duplicateQuestionId, 'q_mistake_ai');

      final savedJob = await sessionRepo.getActiveImportJob();
      expect(savedJob, isNotNull);
      expect(savedJob!.id, pausedResult.resumableJobId);

      // resumeImportJob offline fallback (empty API key).
      final offlineResume = await pausedOrganizer.resumeImportJob(
        job: savedJob,
        settings: _makeSettings(apiKey: ''),
        duplicateInBankOnly: false,
      );
      expect(offlineResume.candidates.single.duplicateKind,
          DuplicateKind.exactContent);
      expect(
          offlineResume.candidates.single.duplicateQuestionId, 'q_mistake_ai');

      // resumeImportJob online completion.
      final onlineResumeOrganizer = AiImportOrganizer(
        localParser: const LocalQuestionParser(),
        aiClient: OpenAiCompatClient(
          httpClient: MockClient(
            (_) async => _chatJsonResponse({'questions': [directQuestionJson()]}),
          ),
        ),
        questionRepo: questionRepo,
        sessionRepo: sessionRepo,
      );
      final onlineResume = await onlineResumeOrganizer.resumeImportJob(
        job: savedJob,
        settings: _makeSettings(),
        duplicateInBankOnly: false,
      );
      expect(onlineResume.candidates.single.duplicateKind,
          DuplicateKind.exactContent);
      expect(
          onlineResume.candidates.single.duplicateQuestionId, 'q_mistake_ai');
      expect(onlineResume.resumableJobId, isNull);
    });
  });
}
