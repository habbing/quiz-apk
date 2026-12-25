import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:politics_quiz_app/data/database_helper.dart';
import 'package:politics_quiz_app/data/exam_repository.dart';
import 'package:politics_quiz_app/data/mistake_repository.dart';
import 'package:politics_quiz_app/data/question_repository.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/models/exam.dart';
import 'package:politics_quiz_app/models/mistake.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/exam_engine.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Question _makeQuestion({
  required String id,
  String packId = 'pack_1',
  QuestionType type = QuestionType.single,
  String? stem,
  List<QuestionOption>? options,
  List<String>? correctAnswers,
  String explanation = '解析内容',
  String moduleId = 'mod_mayuan',
  List<String> knowledgePoints = const ['唯物论'],
  QuestionSource source = QuestionSource.imported,
  AnswerSource answerSource = AnswerSource.provided,
  bool aiEnriched = false,
  bool inBank = true,
  int createdAt = 1000,
}) {
  final opts = options ??
      const [
        QuestionOption(key: 'A', text: '选项A内容'),
        QuestionOption(key: 'B', text: '选项B内容'),
        QuestionOption(key: 'C', text: '选项C内容'),
        QuestionOption(key: 'D', text: '选项D内容'),
      ];
  final answers = correctAnswers ??
      (type == QuestionType.single ? const ['A'] : const ['A', 'B']);
  final resolvedStem = stem ?? '题目 $id';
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

void main() {
  sqfliteFfiInit();

  late Database db;
  late QuestionRepository questionRepo;
  late ExamRepository examRepo;
  late MistakeRepository mistakeRepo;
  late int fakeNow;
  late ExamEngine engine;

  setUp(() async {
    db = await DatabaseHelper.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    questionRepo = QuestionRepository(db);
    examRepo = ExamRepository(db);
    mistakeRepo = MistakeRepository(db);
    fakeNow = 1700000000000;
    engine = ExamEngine(
      questionRepo: questionRepo,
      examRepo: examRepo,
      mistakeRepo: mistakeRepo,
      nowMillis: () {
        fakeNow += 1000;
        return fakeNow;
      },
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('generateSimulationExam', () {
    test('selects 16 single and 17 multi from playable formal bank only', () async {
      final questions = <Question>[
        for (var i = 0; i < 20; i++)
          _makeQuestion(
            id: 's_$i',
            type: QuestionType.single,
            createdAt: 1000 + i,
          ),
        for (var i = 0; i < 22; i++)
          _makeQuestion(
            id: 'm_$i',
            type: QuestionType.multiple,
            createdAt: 2000 + i,
          ),
        // Unplayable (missing answer)
        _makeQuestion(
          id: 's_missing',
          type: QuestionType.single,
          correctAnswers: const [],
          answerSource: AnswerSource.missing,
        ),
        // Ephemeral (in_bank = 0)
        _makeQuestion(
          id: 'm_ephemeral',
          type: QuestionType.multiple,
          inBank: false,
        ),
      ];
      await questionRepo.insertQuestions(questions);

      final result = await engine.generateSimulationExam(
        settings: AppSettings.defaults(),
        random: Random(42),
      );

      final singles =
          result.paper.items.where((i) => i.type == QuestionType.single).toList();
      final multiples =
          result.paper.items.where((i) => i.type == QuestionType.multiple).toList();
      final ids = result.paper.items.map((i) => i.questionId).toSet();

      expect(result.notice, isNull);
      expect(singles.length, 16);
      expect(multiples.length, 17);
      expect(result.paper.items.length, 33);
      expect(result.paper.maxScore, 50.0);
      expect(result.paper.status, ExamPaperStatus.inProgress);
      expect(ids.contains('s_missing'), isFalse);
      expect(ids.contains('m_ephemeral'), isFalse);
      // Section order: single choices precede multiple choices
      expect(
        result.paper.items.take(16).every((i) => i.type == QuestionType.single),
        isTrue,
      );
      expect(
        result.paper.items.skip(16).every((i) => i.type == QuestionType.multiple),
        isTrue,
      );
    });

    test('gracefully scales down and emits Chinese notice when bank is small', () async {
      final questions = <Question>[
        for (var i = 0; i < 6; i++)
          _makeQuestion(id: 's_$i', type: QuestionType.single),
        for (var i = 0; i < 6; i++)
          _makeQuestion(id: 'm_$i', type: QuestionType.multiple),
      ];
      await questionRepo.insertQuestions(questions);

      final result = await engine.generateSimulationExam(
        settings: AppSettings.defaults(),
        random: Random(7),
      );

      expect(result.paper.items.length, 12);
      expect(result.paper.maxScore, 18.0);
      expect(result.notice, isNotNull);
      expect(result.notice, contains('6/16'));
      expect(result.notice, contains('6/17'));
    });

    test('applies custom default scores and shuffleOptions from settings', () async {
      await questionRepo.insertQuestions([
        for (var i = 0; i < 16; i++)
          _makeQuestion(id: 's_$i', type: QuestionType.single),
        for (var i = 0; i < 17; i++)
          _makeQuestion(id: 'm_$i', type: QuestionType.multiple),
      ]);

      final settings = AppSettings.defaults().copyWith(
        defaultSingleScore: 1.5,
        defaultMultiScore: 3.0,
        defaultShuffleOptions: true,
      );
      final result = await engine.generateSimulationExam(
        settings: settings,
        random: Random(123),
      );

      expect(result.paper.maxScore, 16 * 1.5 + 17 * 3.0);
      expect(result.paper.config.shuffleOptions, isTrue);
      // At least one question should have a permuted option order across 33 items.
      final anyPermuted = result.paper.items.any(
        (item) => item.optionOrder.join(',') != 'A,B,C,D',
      );
      expect(anyPermuted, isTrue);
    });

    test('returns empty paper with Chinese notice when no playable questions exist', () async {
      await questionRepo.insertQuestions([
        _makeQuestion(
          id: 'missing_1',
          correctAnswers: const [],
          answerSource: AnswerSource.missing,
        ),
      ]);

      final result = await engine.generateSimulationExam(
        settings: AppSettings.defaults(),
      );

      expect(result.paper.items, isEmpty);
      expect(result.paper.maxScore, 0.0);
      expect(result.notice, isNotNull);
      expect(result.notice, contains('暂无可用题目'));
    });
  });

  group('gradeSnapshots & shuffled option grading', () {
    test('grades exact set match under shuffled optionOrder', () {
      const snapshot = ExamItemSnapshot(
        questionId: 'q_multi',
        type: QuestionType.multiple,
        stem: '多选题题干',
        options: [
          QuestionOption(key: 'A', text: '正确项1'),
          QuestionOption(key: 'B', text: '正确项2'),
          QuestionOption(key: 'C', text: '干扰项1'),
          QuestionOption(key: 'D', text: '干扰项2'),
        ],
        optionOrder: ['C', 'A', 'D', 'B'],
        correctAnswers: ['A', 'B'],
        explanation: '解析',
        moduleId: 'mod_mayuan',
        moduleName: '马原',
        knowledgePoints: ['辩证法', '认识论'],
        score: 2.0,
        source: QuestionSource.imported,
        answerSource: AnswerSource.provided,
      );

      ExamPaper buildPaper(Map<String, List<String>> answers) => ExamPaper(
            id: 'paper_1',
            title: '测试卷',
            config: const ExamConfig(),
            items: const [snapshot],
            answers: answers,
            flaggedIds: const [],
            status: ExamPaperStatus.inProgress,
            totalScore: 0.0,
            maxScore: 2.0,
            elapsedSeconds: 10,
            createdAt: 1000,
          );

      // Visual options corresponding to original A and B (positions 1 and 3 in optionOrder)
      final exact = engine.gradeSnapshots(
        buildPaper({'q_multi': ['A', 'B']}),
      );
      expect(exact.totalScore, 2.0);
      expect(exact.correctCount, 1);
      expect(exact.wrongCount, 0);
      expect(exact.unansweredCount, 0);
      expect(exact.multipleCorrect, 1);
      expect(exact.multipleScore, 2.0);
      expect(exact.multipleMaxScore, 2.0);
      expect(exact.itemResults['q_multi'], isTrue);

      // Full-width & unsorted canonical keys still match
      final normalized = engine.gradeSnapshots(
        buildPaper({'q_multi': ['Ｂ', 'Ａ']}),
      );
      expect(normalized.totalScore, 2.0);
      expect(normalized.itemResults['q_multi'], isTrue);

      // Partial selection -> 0 pts
      final partial = engine.gradeSnapshots(
        buildPaper({'q_multi': ['A']}),
      );
      expect(partial.totalScore, 0.0);
      expect(partial.correctCount, 0);
      expect(partial.wrongCount, 1);
      expect(partial.unansweredCount, 0);
      expect(partial.itemResults['q_multi'], isFalse);

      // Extra selection -> 0 pts
      final extra = engine.gradeSnapshots(
        buildPaper({'q_multi': ['A', 'B', 'C']}),
      );
      expect(extra.totalScore, 0.0);
      expect(extra.wrongCount, 1);
      expect(extra.itemResults['q_multi'], isFalse);

      // Unanswered -> 0 pts
      final unanswered = engine.gradeSnapshots(buildPaper(const {}));
      expect(unanswered.totalScore, 0.0);
      expect(unanswered.wrongCount, 0);
      expect(unanswered.unansweredCount, 1);
      expect(unanswered.itemResults['q_multi'], isFalse);
    });

    test('computes module and knowledge point accuracy breakdowns', () {
      const items = [
        ExamItemSnapshot(
          questionId: 'q1',
          type: QuestionType.single,
          stem: '单选1',
          options: [
            QuestionOption(key: 'A', text: '1'),
            QuestionOption(key: 'B', text: '2'),
          ],
          optionOrder: ['A', 'B'],
          correctAnswers: ['A'],
          explanation: '',
          moduleId: 'mod_mayuan',
          moduleName: '马原',
          knowledgePoints: ['唯物论', '唯物论'],
          score: 1.0,
          source: QuestionSource.imported,
          answerSource: AnswerSource.provided,
        ),
        ExamItemSnapshot(
          questionId: 'q2',
          type: QuestionType.multiple,
          stem: '多选1',
          options: [
            QuestionOption(key: 'A', text: '1'),
            QuestionOption(key: 'B', text: '2'),
            QuestionOption(key: 'C', text: '3'),
          ],
          optionOrder: ['C', 'A', 'B'],
          correctAnswers: ['A', 'B'],
          explanation: '',
          moduleId: 'mod_shigang',
          moduleName: '史纲',
          knowledgePoints: ['近代史'],
          score: 2.0,
          source: QuestionSource.imported,
          answerSource: AnswerSource.provided,
        ),
      ];

      final paper = ExamPaper(
        id: 'paper_bd',
        title: '统计卷',
        config: const ExamConfig(),
        items: items,
        answers: const {
          'q1': ['A'],
          'q2': ['A', 'C'],
        },
        flaggedIds: const [],
        status: ExamPaperStatus.inProgress,
        totalScore: 0.0,
        maxScore: 3.0,
        elapsedSeconds: 5,
        createdAt: 1000,
      );

      final bd = engine.gradeSnapshots(paper);
      expect(bd.totalScore, 1.0);
      expect(bd.maxScore, 3.0);
      expect(bd.singleCorrect, 1);
      expect(bd.singleTotal, 1);
      expect(bd.singleScore, 1.0);
      expect(bd.singleMaxScore, 1.0);
      expect(bd.multipleCorrect, 0);
      expect(bd.multipleTotal, 1);
      expect(bd.multipleScore, 0.0);
      expect(bd.multipleMaxScore, 2.0);
      expect(
        bd.moduleAccuracies,
        containsAll([
          const TopicAccuracy(name: '马原', correctCount: 1, totalCount: 1),
          const TopicAccuracy(name: '史纲', correctCount: 0, totalCount: 1),
        ]),
      );
      // Duplicate tag on q1 must not be double counted
      expect(
        bd.knowledgePointAccuracies,
        containsAll([
          const TopicAccuracy(name: '唯物论', correctCount: 1, totalCount: 1),
          const TopicAccuracy(name: '近代史', correctCount: 0, totalCount: 1),
        ]),
      );
    });

    test('generateCustomExam with shuffleOptions preserves canonical options and answers', () async {
      final q = _makeQuestion(
        id: 'q_shuf',
        type: QuestionType.multiple,
        correctAnswers: const ['B', 'D'],
      );
      await questionRepo.insertQuestions([q]);

      final result = await engine.generateCustomExam(
        config: const ExamConfig(
          singleCount: 0,
          multipleCount: 1,
          shuffleOptions: true,
        ),
        title: '乱序选项卷',
        random: Random(9),
      );

      final snap = result.paper.items.single;
      expect(snap.options.map((o) => o.key).toList(), ['A', 'B', 'C', 'D']);
      expect(snap.correctAnswers, ['B', 'D']);
      expect(snap.optionOrder.toSet(), {'A', 'B', 'C', 'D'});
      expect(
        snap.orderedOptions.map((o) => o.key).toList(),
        snap.optionOrder,
      );
    });
  });

  group('submitExam & mistake state machine', () {
    test('tracks wrong -> streak 1 -> auto-master -> reactivate -> preserves note', () async {
      final q = _makeQuestion(
        id: 'q_sm',
        type: QuestionType.multiple,
        correctAnswers: const ['A', 'C'],
      );
      await questionRepo.insertQuestions([q]);

      final settings = AppSettings.defaults().copyWith(autoMasterThreshold: 2);

      // Attempt 1: wrong -> active, wrongCount=1, correctStreak=0
      final p1 = await engine.createPaperFromQuestions(
        title: '第1次',
        questions: [q],
        settings: settings,
      );
      final r1 = await engine.submitExam(
        paper: p1.copyWith(answers: {'q_sm': ['A', 'B']}),
        settings: settings,
      );
      expect(r1.wrongQuestionIds, ['q_sm']);
      expect(r1.newlyMasteredQuestionIds, isEmpty);
      expect(r1.submittedPaper.status, ExamPaperStatus.submitted);

      final m1 = await mistakeRepo.getByQuestionId('q_sm');
      expect(m1, isNotNull);
      expect(m1!.wrongCount, 1);
      expect(m1.correctStreak, 0);
      expect(m1.status, MistakeStatus.active);
      expect(m1.lastWrongChoices, ['A', 'B']);
      final firstWrongAt = m1.firstWrongAt;

      await mistakeRepo.updateNote('q_sm', '注意区分A和C');
      await mistakeRepo.cacheAiAnalysis('q_sm', 'AI深度解析');

      // Attempt 2: right once -> streak=1, still active
      final p2 = await engine.createPaperFromQuestions(
        title: '第2次',
        questions: [q],
        settings: settings,
      );
      final r2 = await engine.submitExam(
        paper: p2.copyWith(answers: {'q_sm': ['C', 'A']}),
        settings: settings,
      );
      expect(r2.wrongQuestionIds, isEmpty);
      expect(r2.newlyMasteredQuestionIds, isEmpty);
      final m2 = await mistakeRepo.getByQuestionId('q_sm');
      expect(m2!.correctStreak, 1);
      expect(m2.status, MistakeStatus.active);
      expect(m2.wrongCount, 1);

      // Attempt 3: right second time -> auto-mastered!
      final p3 = await engine.createPaperFromQuestions(
        title: '第3次',
        questions: [q],
        settings: settings,
      );
      final r3 = await engine.submitExam(
        paper: p3.copyWith(answers: {'q_sm': ['A', 'C']}),
        settings: settings,
      );
      expect(r3.newlyMasteredQuestionIds, ['q_sm']);
      final m3 = await mistakeRepo.getByQuestionId('q_sm');
      expect(m3!.correctStreak, 2);
      expect(m3.status, MistakeStatus.mastered);

      // Attempt 4: right while already mastered -> not reported as newly mastered
      final p4 = await engine.createPaperFromQuestions(
        title: '第4次',
        questions: [q],
        settings: settings,
      );
      final r4 = await engine.submitExam(
        paper: p4.copyWith(answers: {'q_sm': ['A', 'C']}),
        settings: settings,
      );
      expect(r4.newlyMasteredQuestionIds, isEmpty);

      // Attempt 5: unanswered (counts as wrong) -> reactivates to active!
      final p5 = await engine.createPaperFromQuestions(
        title: '第5次',
        questions: [q],
        settings: settings,
      );
      final r5 = await engine.submitExam(
        paper: p5.copyWith(answers: const {}),
        settings: settings,
      );
      expect(r5.wrongQuestionIds, ['q_sm']);
      final m5 = await mistakeRepo.getByQuestionId('q_sm');
      expect(m5!.status, MistakeStatus.active);
      expect(m5.wrongCount, 2);
      expect(m5.correctStreak, 0);
      expect(m5.lastWrongChoices, isEmpty);
      expect(m5.firstWrongAt, firstWrongAt);
      expect(m5.lastWrongAt, greaterThan(firstWrongAt));
      expect(m5.note, '注意区分A和C');
      expect(m5.aiDeepAnalysis, 'AI深度解析');
    });

    test('never auto-masters when autoMasterThreshold is 0', () async {
      final q = _makeQuestion(id: 'q_manual', type: QuestionType.single);
      await questionRepo.insertQuestions([q]);

      final manualSettings = AppSettings.defaults().copyWith(
        autoMasterThreshold: 0,
      );

      final pWrong = await engine.createPaperFromQuestions(
        title: '错题',
        questions: [q],
        settings: manualSettings,
      );
      await engine.submitExam(
        paper: pWrong.copyWith(answers: {'q_manual': ['D']}),
        settings: manualSettings,
      );

      for (var i = 0; i < 4; i++) {
        final pRight = await engine.createPaperFromQuestions(
          title: '复习$i',
          questions: [q],
          settings: manualSettings,
        );
        final res = await engine.submitExam(
          paper: pRight.copyWith(answers: {'q_manual': ['A']}),
          settings: manualSettings,
        );
        expect(res.newlyMasteredQuestionIds, isEmpty);
      }

      final record = await mistakeRepo.getByQuestionId('q_manual');
      expect(record!.status, MistakeStatus.active);
      expect(record.correctStreak, 4);
    });

    test('does not create mistake record when a fresh question is answered correctly', () async {
      final q = _makeQuestion(id: 'q_ok', type: QuestionType.single);
      await questionRepo.insertQuestions([q]);

      final paper = await engine.createPaperFromQuestions(
        title: '全对',
        questions: [q],
        settings: AppSettings.defaults(),
      );
      final res = await engine.submitExam(
        paper: paper.copyWith(answers: {'q_ok': ['A']}),
        settings: AppSettings.defaults(),
      );

      expect(res.wrongQuestionIds, isEmpty);
      expect(res.newlyMasteredQuestionIds, isEmpty);
      expect(await mistakeRepo.getByQuestionId('q_ok'), isNull);
    });

    test('double-submit with original in_progress paper throws StateError and leaves state unchanged', () async {
      final qWrong = _makeQuestion(
        id: 'q_dup_wrong',
        type: QuestionType.single,
        correctAnswers: const ['A'],
      );
      final qStreak = _makeQuestion(
        id: 'q_dup_streak',
        type: QuestionType.single,
        correctAnswers: const ['A'],
      );
      await questionRepo.insertQuestions([qWrong, qStreak]);

      final settings = AppSettings.defaults().copyWith(autoMasterThreshold: 2);

      // Seed q_dup_streak as an active mistake (wrongCount=1, correctStreak=0).
      final seedPaper = await engine.createPaperFromQuestions(
        title: '前置错题',
        questions: [qStreak],
        settings: settings,
      );
      await engine.submitExam(
        paper: seedPaper.copyWith(answers: {'q_dup_streak': ['B']}),
        settings: settings,
      );

      final inProgressPaper = (await engine.createPaperFromQuestions(
        title: '防重复提交卷',
        questions: [qWrong, qStreak],
        settings: settings,
      ))
          .copyWith(
        answers: {
          'q_dup_wrong': ['B'],
          'q_dup_streak': ['A'],
        },
      );
      expect(inProgressPaper.status, ExamPaperStatus.inProgress);

      final firstResult = await engine.submitExam(
        paper: inProgressPaper,
        settings: settings,
      );
      final firstSubmittedAt = firstResult.submittedPaper.submittedAt;

      await expectLater(
        () => engine.submitExam(
          paper: inProgressPaper,
          settings: settings,
        ),
        throwsStateError,
      );

      final persistedPaper = await examRepo.getPaperById(inProgressPaper.id);
      expect(persistedPaper?.submittedAt, firstSubmittedAt);

      final wrongRecord = await mistakeRepo.getByQuestionId('q_dup_wrong');
      expect(wrongRecord?.wrongCount, 1);
      expect(wrongRecord?.correctStreak, 0);
      expect(wrongRecord?.status, MistakeStatus.active);

      final streakRecord = await mistakeRepo.getByQuestionId('q_dup_streak');
      expect(streakRecord?.wrongCount, 1);
      expect(streakRecord?.correctStreak, 1);
      expect(streakRecord?.status, MistakeStatus.active);
    });

    test('submitExam with an already-submitted ExamPaper instance throws StateError', () async {
      final q = _makeQuestion(id: 'q_already_sub', type: QuestionType.single);
      await questionRepo.insertQuestions([q]);

      final settings = AppSettings.defaults();
      final paper = (await engine.createPaperFromQuestions(
        title: '已交卷实例',
        questions: [q],
        settings: settings,
      ))
          .copyWith(answers: {'q_already_sub': ['B']});

      // Unpersisted paper marked as submitted should still be rejected.
      await expectLater(
        () => engine.submitExam(
          paper: paper.copyWith(status: ExamPaperStatus.submitted),
          settings: settings,
        ),
        throwsStateError,
      );
      expect(await examRepo.getPaperById(paper.id), isNull);
      expect(await mistakeRepo.getByQuestionId('q_already_sub'), isNull);

      // Persisted submittedPaper instance returned from first submit is also rejected.
      final firstResult = await engine.submitExam(
        paper: paper,
        settings: settings,
      );
      await expectLater(
        () => engine.submitExam(
          paper: firstResult.submittedPaper,
          settings: settings,
        ),
        throwsStateError,
      );
      expect(
        (await mistakeRepo.getByQuestionId('q_already_sub'))?.wrongCount,
        1,
      );
      expect(
        (await examRepo.getPaperById(paper.id))?.submittedAt,
        firstResult.submittedPaper.submittedAt,
      );
    });
  });

  group('historical immutability', () {
    test('editing or deleting bank question never alters submitted exam snapshot', () async {
      final q = _makeQuestion(
        id: 'q_hist',
        type: QuestionType.single,
        stem: '原始题干',
        options: const [
          QuestionOption(key: 'A', text: '原始A'),
          QuestionOption(key: 'B', text: '原始B'),
        ],
        correctAnswers: const ['A'],
        explanation: '原始解析',
      );
      await questionRepo.insertQuestions([q]);

      final paper = await engine.createPaperFromQuestions(
        title: '历史快照卷',
        questions: [q],
        settings: AppSettings.defaults(),
      );
      final sub = await engine.submitExam(
        paper: paper.copyWith(answers: {'q_hist': ['A']}),
        settings: AppSettings.defaults(),
      );
      expect(sub.submittedPaper.totalScore, 1.0);

      // Mutate bank question
      await questionRepo.updateQuestion(
        q.copyWith(
          stem: '修改后题干',
          options: const [
            QuestionOption(key: 'A', text: '修改后A'),
            QuestionOption(key: 'B', text: '修改后B'),
          ],
          correctAnswers: const ['B'],
          explanation: '修改后解析',
        ),
      );

      final afterEdit = await examRepo.getPaperById(paper.id);
      expect(afterEdit, isNotNull);
      expect(afterEdit!.totalScore, 1.0);
      expect(afterEdit.items.single.stem, '原始题干');
      expect(afterEdit.items.single.correctAnswers, ['A']);
      expect(afterEdit.items.single.explanation, '原始解析');
      expect(afterEdit.items.single.options.first.text, '原始A');
      expect(engine.gradeSnapshots(afterEdit).totalScore, 1.0);

      // Delete bank question
      await questionRepo.deleteQuestion('q_hist');
      final afterDelete = await examRepo.getPaperById(paper.id);
      expect(afterDelete, isNotNull);
      expect(afterDelete!.totalScore, 1.0);
      expect(afterDelete.items.single.stem, '原始题干');
      expect(afterDelete.items.single.correctAnswers, ['A']);
      expect(engine.gradeSnapshots(afterDelete).totalScore, 1.0);
    });

    test('submitting in-progress paper after its question was deleted does not fail FK', () async {
      final q = _makeQuestion(id: 'q_del_mid', type: QuestionType.single);
      await questionRepo.insertQuestions([q]);

      final paper = await engine.createPaperFromQuestions(
        title: '中途删题',
        questions: [q],
        settings: AppSettings.defaults(),
      );
      await questionRepo.deleteQuestion('q_del_mid');

      final res = await engine.submitExam(
        paper: paper.copyWith(answers: {'q_del_mid': ['B']}),
        settings: AppSettings.defaults(),
      );
      expect(res.submittedPaper.status, ExamPaperStatus.submitted);
      expect(res.wrongQuestionIds, ['q_del_mid']);
      expect(await mistakeRepo.getByQuestionId('q_del_mid'), isNull);
    });
  });

  group('ephemeral mistakes & custom exam strategies', () {
    test('ephemeral (in_bank=0) wrong question appears in activeMistakesOnly and mistakeFirst, excluded from general strategies', () async {
      final formalQ = _makeQuestion(id: 'q_formal', type: QuestionType.single);
      final ephQ = _makeQuestion(
        id: 'q_eph',
        type: QuestionType.single,
        source: QuestionSource.aiGenerated,
        inBank: false,
      );
      await questionRepo.insertQuestions([formalQ, ephQ]);

      // Practice ephemeral question and get it wrong
      final aiPaper = await engine.createPaperFromQuestions(
        title: 'AI举一反三练习',
        questions: [ephQ],
        settings: AppSettings.defaults(),
      );
      await engine.submitExam(
        paper: aiPaper.copyWith(answers: {'q_eph': ['D']}),
        settings: AppSettings.defaults(),
      );
      expect(
        (await mistakeRepo.getByQuestionId('q_eph'))?.status,
        MistakeStatus.active,
      );

      // Excluded from all, unseenFirst, unseenOnly
      for (final strategy in const [
        ExamSelectionStrategy.all,
        ExamSelectionStrategy.unseenFirst,
        ExamSelectionStrategy.unseenOnly,
      ]) {
        final general = await engine.generateCustomExam(
          config: ExamConfig(
            strategy: strategy,
            singleCount: 10,
            multipleCount: 0,
            shuffleQuestions: false,
          ),
          title: '常规-$strategy',
        );
        final ids = general.paper.items.map((i) => i.questionId).toList();
        expect(ids, isNot(contains('q_eph')));
      }

      // Included in activeMistakesOnly
      final mistakeOnly = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.activeMistakesOnly,
          singleCount: 10,
          multipleCount: 0,
        ),
        title: '活跃错题',
      );
      expect(
        mistakeOnly.paper.items.map((i) => i.questionId).toList(),
        ['q_eph'],
      );
      expect(mistakeOnly.paper.items.single.inBankAtCreation, isFalse);

      // Prioritized in mistakeFirst (quota=1 must pick q_eph before q_formal)
      final mistakeFirstOne = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.mistakeFirst,
          singleCount: 1,
          multipleCount: 0,
          shuffleQuestions: true,
        ),
        title: '错题优先-1',
        random: Random(1),
      );
      expect(
        mistakeFirstOne.paper.items.map((i) => i.questionId).toList(),
        ['q_eph'],
      );

      // With quota=2, mistakeFirst includes both q_eph and formalQ
      final mistakeFirstTwo = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.mistakeFirst,
          singleCount: 2,
          multipleCount: 0,
          shuffleQuestions: false,
        ),
        title: '错题优先-2',
      );
      expect(
        mistakeFirstTwo.paper.items.map((i) => i.questionId).toList(),
        ['q_eph', 'q_formal'],
      );

      // Once mastered, ephemeral question is excluded from activeMistakesOnly too
      await mistakeRepo.setStatus('q_eph', MistakeStatus.mastered);
      final afterMastered = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.activeMistakesOnly,
          singleCount: 10,
          multipleCount: 0,
        ),
        title: '已掌握后',
      );
      expect(afterMastered.paper.items, isEmpty);
    });

    test('unseenOnly and unseenFirst reuse ExamRepository.getPracticedQuestionIds', () async {
      final q1 = _makeQuestion(id: 'q1', type: QuestionType.single);
      final q2 = _makeQuestion(id: 'q2', type: QuestionType.single);
      final q3 = _makeQuestion(id: 'q3', type: QuestionType.single);
      await questionRepo.insertQuestions([q1, q2, q3]);

      // Submit paper containing q1
      final p1 = await engine.createPaperFromQuestions(
        title: '已交卷',
        questions: [q1],
        settings: AppSettings.defaults(),
      );
      await engine.submitExam(
        paper: p1.copyWith(answers: {'q1': ['A']}),
        settings: AppSettings.defaults(),
      );

      // Save an unsubmitted in-progress paper containing q2 (must NOT count as practiced)
      final pDraft = await engine.createPaperFromQuestions(
        title: '未交卷',
        questions: [q2],
        settings: AppSettings.defaults(),
      );
      await examRepo.savePaper(pDraft);

      final unseenOnly = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.unseenOnly,
          singleCount: 10,
          multipleCount: 0,
          shuffleQuestions: false,
        ),
        title: '仅未做',
      );
      expect(
        unseenOnly.paper.items.map((i) => i.questionId).toSet(),
        {'q2', 'q3'},
      );

      final unseenFirst = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.unseenFirst,
          singleCount: 2,
          multipleCount: 0,
          shuffleQuestions: true,
        ),
        title: '未做优先-2',
        random: Random(5),
      );
      expect(
        unseenFirst.paper.items.map((i) => i.questionId).toSet(),
        {'q2', 'q3'},
      );

      final unseenFirstAll = await engine.generateCustomExam(
        config: const ExamConfig(
          strategy: ExamSelectionStrategy.unseenFirst,
          singleCount: 3,
          multipleCount: 0,
          shuffleQuestions: false,
        ),
        title: '未做优先-3',
      );
      expect(
        unseenFirstAll.paper.items.map((i) => i.questionId).toSet(),
        {'q1', 'q2', 'q3'},
      );
      expect(unseenFirstAll.paper.items.last.questionId, 'q1');
    });

    test('filters by packId, moduleId, knowledgePoints, and verifiedOnly', () async {
      await questionRepo.insertQuestions([
        _makeQuestion(
          id: 'q_match_provided',
          packId: 'pA',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['实践论'],
          answerSource: AnswerSource.provided,
        ),
        _makeQuestion(
          id: 'q_match_verified',
          packId: 'pA',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['实践论'],
          answerSource: AnswerSource.verified,
        ),
        _makeQuestion(
          id: 'q_inferred',
          packId: 'pA',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['实践论'],
          answerSource: AnswerSource.aiInferred,
        ),
        _makeQuestion(
          id: 'q_other_pack',
          packId: 'pB',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['实践论'],
        ),
        _makeQuestion(
          id: 'q_other_mod',
          packId: 'pA',
          moduleId: 'mod_shigang',
          knowledgePoints: const ['实践论'],
        ),
        _makeQuestion(
          id: 'q_other_kp',
          packId: 'pA',
          moduleId: 'mod_mayuan',
          knowledgePoints: const ['剩余价值'],
        ),
      ]);

      final res = await engine.generateCustomExam(
        config: const ExamConfig(
          packId: 'pA',
          moduleId: 'mod_mayuan',
          knowledgePoints: ['实践论'],
          verifiedOnly: true,
          singleCount: 10,
          multipleCount: 0,
        ),
        title: '组合筛选',
      );

      expect(
        res.paper.items.map((i) => i.questionId).toSet(),
        {'q_match_provided', 'q_match_verified'},
      );
    });

    test('createPaperFromQuestions deduplicates and excludes unplayable questions', () async {
      final q1 = _makeQuestion(id: 'q1', type: QuestionType.single);
      final qBad = _makeQuestion(
        id: 'q_bad',
        type: QuestionType.single,
        correctAnswers: const [],
        answerSource: AnswerSource.missing,
      );
      final q2 = _makeQuestion(
        id: 'q2',
        type: QuestionType.multiple,
        inBank: false,
      );

      final paper = await engine.createPaperFromQuestions(
        title: '精选重做',
        questions: [q1, qBad, q1, q2],
        settings: AppSettings.defaults(),
        shuffleQuestions: false,
        shuffleOptions: true,
        random: Random(1),
      );

      expect(paper.items.map((i) => i.questionId).toList(), ['q1', 'q2']);
      expect(paper.maxScore, 3.0);
    });
  });
}
