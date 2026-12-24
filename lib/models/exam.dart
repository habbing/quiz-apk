import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'question.dart';

const Object _examUnset = Object();

enum ExamSelectionStrategy {
  all('all', '全部题目'),
  unseenFirst('unseen_first', '未做优先'),
  unseenOnly('unseen_only', '仅未做题'),
  mistakeFirst('mistake_first', '错题优先'),
  activeMistakesOnly('active_mistakes_only', '仅活跃错题');

  const ExamSelectionStrategy(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ExamSelectionStrategy fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in ExamSelectionStrategy.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return ExamSelectionStrategy.all;
  }
}

enum ExamPaperStatus {
  inProgress('in_progress', '作答中'),
  submitted('submitted', '已交卷');

  const ExamPaperStatus(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ExamPaperStatus fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in ExamPaperStatus.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return ExamPaperStatus.inProgress;
  }
}

@immutable
class ExamConfig {
  const ExamConfig({
    this.packId,
    this.moduleId,
    this.knowledgePoints = const [],
    this.strategy = ExamSelectionStrategy.all,
    this.verifiedOnly = false,
    this.singleCount = 16,
    this.multipleCount = 17,
    this.singleScore = 1.0,
    this.multipleScore = 2.0,
    this.shuffleQuestions = true,
    this.shuffleOptions = false,
  });

  final String? packId;
  final String? moduleId;
  final List<String> knowledgePoints;
  final ExamSelectionStrategy strategy;
  final bool verifiedOnly;
  final int singleCount;
  final int multipleCount;
  final double singleScore;
  final double multipleScore;
  final bool shuffleQuestions;
  final bool shuffleOptions;

  ExamConfig copyWith({
    Object? packId = _examUnset,
    Object? moduleId = _examUnset,
    List<String>? knowledgePoints,
    ExamSelectionStrategy? strategy,
    bool? verifiedOnly,
    int? singleCount,
    int? multipleCount,
    double? singleScore,
    double? multipleScore,
    bool? shuffleQuestions,
    bool? shuffleOptions,
  }) {
    return ExamConfig(
      packId: identical(packId, _examUnset) ? this.packId : packId as String?,
      moduleId:
          identical(moduleId, _examUnset) ? this.moduleId : moduleId as String?,
      knowledgePoints: knowledgePoints ?? this.knowledgePoints,
      strategy: strategy ?? this.strategy,
      verifiedOnly: verifiedOnly ?? this.verifiedOnly,
      singleCount: singleCount ?? this.singleCount,
      multipleCount: multipleCount ?? this.multipleCount,
      singleScore: singleScore ?? this.singleScore,
      multipleScore: multipleScore ?? this.multipleScore,
      shuffleQuestions: shuffleQuestions ?? this.shuffleQuestions,
      shuffleOptions: shuffleOptions ?? this.shuffleOptions,
    );
  }

  Map<String, dynamic> toJson() => {
        'packId': packId,
        'moduleId': moduleId,
        'knowledgePoints': knowledgePoints,
        'strategy': strategy.storageValue,
        'verifiedOnly': verifiedOnly,
        'singleCount': singleCount,
        'multipleCount': multipleCount,
        'singleScore': singleScore,
        'multipleScore': multipleScore,
        'shuffleQuestions': shuffleQuestions,
        'shuffleOptions': shuffleOptions,
      };

  factory ExamConfig.fromJson(Map<String, dynamic> json) {
    return ExamConfig(
      packId: json['packId'] as String?,
      moduleId: json['moduleId'] as String?,
      knowledgePoints: (json['knowledgePoints'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      strategy: ExamSelectionStrategy.fromStorage(json['strategy'] as String?),
      verifiedOnly: json['verifiedOnly'] as bool? ?? false,
      singleCount: (json['singleCount'] as num?)?.toInt() ?? 16,
      multipleCount: (json['multipleCount'] as num?)?.toInt() ?? 17,
      singleScore: (json['singleScore'] as num?)?.toDouble() ?? 1.0,
      multipleScore: (json['multipleScore'] as num?)?.toDouble() ?? 2.0,
      shuffleQuestions: json['shuffleQuestions'] as bool? ?? true,
      shuffleOptions: json['shuffleOptions'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExamConfig &&
        other.packId == packId &&
        other.moduleId == moduleId &&
        listEquals(other.knowledgePoints, knowledgePoints) &&
        other.strategy == strategy &&
        other.verifiedOnly == verifiedOnly &&
        other.singleCount == singleCount &&
        other.multipleCount == multipleCount &&
        other.singleScore == singleScore &&
        other.multipleScore == multipleScore &&
        other.shuffleQuestions == shuffleQuestions &&
        other.shuffleOptions == shuffleOptions;
  }

  @override
  int get hashCode => Object.hash(
        packId,
        moduleId,
        Object.hashAll(knowledgePoints),
        strategy,
        verifiedOnly,
        singleCount,
        multipleCount,
        singleScore,
        multipleScore,
        shuffleQuestions,
        shuffleOptions,
      );
}

@immutable
class ExamItemSnapshot {
  const ExamItemSnapshot({
    required this.questionId,
    required this.type,
    required this.stem,
    required this.options,
    required this.optionOrder,
    required this.correctAnswers,
    required this.explanation,
    required this.moduleId,
    required this.moduleName,
    required this.knowledgePoints,
    required this.score,
    required this.source,
    required this.answerSource,
    this.inBankAtCreation = true,
  });

  final String questionId;
  final QuestionType type;
  final String stem;
  final List<QuestionOption> options;
  final List<String> optionOrder;
  final List<String> correctAnswers;
  final String explanation;
  final String moduleId;
  final String moduleName;
  final List<String> knowledgePoints;
  final double score;
  final QuestionSource source;
  final AnswerSource answerSource;
  final bool inBankAtCreation;

  /// Returns options ordered according to [optionOrder], appending any option
  /// whose key was omitted from [optionOrder] to avoid data loss.
  List<QuestionOption> get orderedOptions {
    if (optionOrder.isEmpty) return options;
    final byKey = <String, QuestionOption>{
      for (final opt in options) opt.key: opt,
    };
    final result = <QuestionOption>[];
    final seen = <String>{};
    for (final key in optionOrder) {
      final option = byKey[key];
      if (option != null && seen.add(key)) {
        result.add(option);
      }
    }
    for (final opt in options) {
      if (seen.add(opt.key)) {
        result.add(opt);
      }
    }
    return result;
  }

  ExamItemSnapshot copyWith({
    String? questionId,
    QuestionType? type,
    String? stem,
    List<QuestionOption>? options,
    List<String>? optionOrder,
    List<String>? correctAnswers,
    String? explanation,
    String? moduleId,
    String? moduleName,
    List<String>? knowledgePoints,
    double? score,
    QuestionSource? source,
    AnswerSource? answerSource,
    bool? inBankAtCreation,
  }) {
    return ExamItemSnapshot(
      questionId: questionId ?? this.questionId,
      type: type ?? this.type,
      stem: stem ?? this.stem,
      options: options ?? this.options,
      optionOrder: optionOrder ?? this.optionOrder,
      correctAnswers: correctAnswers ?? this.correctAnswers,
      explanation: explanation ?? this.explanation,
      moduleId: moduleId ?? this.moduleId,
      moduleName: moduleName ?? this.moduleName,
      knowledgePoints: knowledgePoints ?? this.knowledgePoints,
      score: score ?? this.score,
      source: source ?? this.source,
      answerSource: answerSource ?? this.answerSource,
      inBankAtCreation: inBankAtCreation ?? this.inBankAtCreation,
    );
  }

  Map<String, dynamic> toJson() => {
        'questionId': questionId,
        'type': type.storageValue,
        'stem': stem,
        'options': options.map((o) => o.toJson()).toList(),
        'optionOrder': optionOrder,
        'correctAnswers': correctAnswers,
        'explanation': explanation,
        'moduleId': moduleId,
        'moduleName': moduleName,
        'knowledgePoints': knowledgePoints,
        'score': score,
        'source': source.storageValue,
        'answerSource': answerSource.storageValue,
        'inBankAtCreation': inBankAtCreation,
      };

  factory ExamItemSnapshot.fromJson(Map<String, dynamic> json) {
    final options = (json['options'] as List<dynamic>? ?? const [])
        .map((e) => QuestionOption.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final rawOrder = (json['optionOrder'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    return ExamItemSnapshot(
      questionId: json['questionId'] as String? ?? '',
      type: QuestionType.fromStorage(json['type'] as String?),
      stem: json['stem'] as String? ?? '',
      options: options,
      optionOrder:
          rawOrder.isEmpty ? options.map((o) => o.key).toList() : rawOrder,
      correctAnswers: normalizeAnswers(
        (json['correctAnswers'] as List<dynamic>? ?? const [])
            .map((e) => e.toString()),
      ),
      explanation: json['explanation'] as String? ?? '',
      moduleId: json['moduleId'] as String? ?? '',
      moduleName: json['moduleName'] as String? ?? '',
      knowledgePoints: (json['knowledgePoints'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      score: (json['score'] as num?)?.toDouble() ?? 1.0,
      source: QuestionSource.fromStorage(json['source'] as String?),
      answerSource: AnswerSource.fromStorage(json['answerSource'] as String?),
      inBankAtCreation: json['inBankAtCreation'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExamItemSnapshot &&
        other.questionId == questionId &&
        other.type == type &&
        other.stem == stem &&
        listEquals(other.options, options) &&
        listEquals(other.optionOrder, optionOrder) &&
        listEquals(other.correctAnswers, correctAnswers) &&
        other.explanation == explanation &&
        other.moduleId == moduleId &&
        other.moduleName == moduleName &&
        listEquals(other.knowledgePoints, knowledgePoints) &&
        other.score == score &&
        other.source == source &&
        other.answerSource == answerSource &&
        other.inBankAtCreation == inBankAtCreation;
  }

  @override
  int get hashCode => Object.hash(
        questionId,
        type,
        stem,
        Object.hashAll(options),
        Object.hashAll(optionOrder),
        Object.hashAll(correctAnswers),
        explanation,
        moduleId,
        moduleName,
        Object.hashAll(knowledgePoints),
        score,
        source,
        answerSource,
        inBankAtCreation,
      );
}

@immutable
class ExamPaper {
  const ExamPaper({
    required this.id,
    required this.title,
    required this.config,
    required this.items,
    required this.answers,
    required this.flaggedIds,
    required this.status,
    required this.totalScore,
    required this.maxScore,
    required this.elapsedSeconds,
    required this.createdAt,
    this.submittedAt,
  });

  final String id;
  final String title;
  final ExamConfig config;
  final List<ExamItemSnapshot> items;
  final Map<String, List<String>> answers;
  final List<String> flaggedIds;
  final ExamPaperStatus status;
  final double totalScore;
  final double maxScore;
  final int elapsedSeconds;
  final int createdAt;
  final int? submittedAt;

  ExamPaper copyWith({
    String? id,
    String? title,
    ExamConfig? config,
    List<ExamItemSnapshot>? items,
    Map<String, List<String>>? answers,
    List<String>? flaggedIds,
    ExamPaperStatus? status,
    double? totalScore,
    double? maxScore,
    int? elapsedSeconds,
    int? createdAt,
    Object? submittedAt = _examUnset,
  }) {
    return ExamPaper(
      id: id ?? this.id,
      title: title ?? this.title,
      config: config ?? this.config,
      items: items ?? this.items,
      answers: answers ?? this.answers,
      flaggedIds: flaggedIds ?? this.flaggedIds,
      status: status ?? this.status,
      totalScore: totalScore ?? this.totalScore,
      maxScore: maxScore ?? this.maxScore,
      elapsedSeconds: elapsedSeconds ?? this.elapsedSeconds,
      createdAt: createdAt ?? this.createdAt,
      submittedAt: identical(submittedAt, _examUnset)
          ? this.submittedAt
          : submittedAt as int?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'config': config.toJson(),
        'items': items.map((i) => i.toJson()).toList(),
        'answers': answers,
        'flaggedIds': flaggedIds,
        'status': status.storageValue,
        'totalScore': totalScore,
        'maxScore': maxScore,
        'elapsedSeconds': elapsedSeconds,
        'createdAt': createdAt,
        'submittedAt': submittedAt,
      };

  factory ExamPaper.fromJson(Map<String, dynamic> json) {
    final rawAnswers = Map<String, dynamic>.from(
      (json['answers'] as Map?) ?? const {},
    );
    return ExamPaper(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      config: ExamConfig.fromJson(
        Map<String, dynamic>.from((json['config'] as Map?) ?? const {}),
      ),
      items: (json['items'] as List<dynamic>? ?? const [])
          .map((e) => ExamItemSnapshot.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      answers: {
        for (final entry in rawAnswers.entries)
          entry.key: normalizeAnswers(
            (entry.value as List<dynamic>? ?? const []).map((e) => e.toString()),
          ),
      },
      flaggedIds: (json['flaggedIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      status: ExamPaperStatus.fromStorage(json['status'] as String?),
      totalScore: (json['totalScore'] as num?)?.toDouble() ?? 0.0,
      maxScore: (json['maxScore'] as num?)?.toDouble() ?? 0.0,
      elapsedSeconds: (json['elapsedSeconds'] as num?)?.toInt() ?? 0,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      submittedAt: (json['submittedAt'] as num?)?.toInt(),
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        'config_json': jsonEncode(config.toJson()),
        'exam_items_json': jsonEncode(items.map((i) => i.toJson()).toList()),
        'answers_json': jsonEncode(answers),
        'flagged_ids_json': jsonEncode(flaggedIds),
        'status': status.storageValue,
        'total_score': totalScore,
        'max_score': maxScore,
        'elapsed_seconds': elapsedSeconds,
        'created_at': createdAt,
        'submitted_at': submittedAt,
      };

  factory ExamPaper.fromMap(Map<String, Object?> map) {
    final configMap = Map<String, dynamic>.from(
      jsonDecode((map['config_json'] as String?) ?? '{}') as Map,
    );
    final rawItems =
        jsonDecode((map['exam_items_json'] as String?) ?? '[]') as List<dynamic>;
    final rawAnswers = Map<String, dynamic>.from(
      jsonDecode((map['answers_json'] as String?) ?? '{}') as Map,
    );
    final rawFlagged =
        jsonDecode((map['flagged_ids_json'] as String?) ?? '[]') as List<dynamic>;
    return ExamPaper(
      id: map['id'] as String? ?? '',
      title: map['title'] as String? ?? '',
      config: ExamConfig.fromJson(configMap),
      items: rawItems
          .map((e) => ExamItemSnapshot.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      answers: {
        for (final entry in rawAnswers.entries)
          entry.key: normalizeAnswers(
            (entry.value as List<dynamic>? ?? const []).map((e) => e.toString()),
          ),
      },
      flaggedIds: rawFlagged.map((e) => e.toString()).toList(),
      status: ExamPaperStatus.fromStorage(map['status'] as String?),
      totalScore: (map['total_score'] as num?)?.toDouble() ?? 0.0,
      maxScore: (map['max_score'] as num?)?.toDouble() ?? 0.0,
      elapsedSeconds: (map['elapsed_seconds'] as num?)?.toInt() ?? 0,
      createdAt: (map['created_at'] as num?)?.toInt() ?? 0,
      submittedAt: (map['submitted_at'] as num?)?.toInt(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExamPaper &&
        other.id == id &&
        other.title == title &&
        other.config == config &&
        listEquals(other.items, items) &&
        _answersEqual(other.answers, answers) &&
        listEquals(other.flaggedIds, flaggedIds) &&
        other.status == status &&
        other.totalScore == totalScore &&
        other.maxScore == maxScore &&
        other.elapsedSeconds == elapsedSeconds &&
        other.createdAt == createdAt &&
        other.submittedAt == submittedAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        title,
        config,
        Object.hashAll(items),
        Object.hashAllUnordered(
          answers.entries.map((e) => Object.hash(e.key, Object.hashAll(e.value))),
        ),
        Object.hashAll(flaggedIds),
        status,
        totalScore,
        maxScore,
        elapsedSeconds,
        createdAt,
        submittedAt,
      );
}

bool _answersEqual(
  Map<String, List<String>> a,
  Map<String, List<String>> b,
) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || !listEquals(entry.value, b[entry.key])) {
      return false;
    }
  }
  return true;
}

@immutable
class TopicAccuracy {
  const TopicAccuracy({
    required this.name,
    required this.correctCount,
    required this.totalCount,
  });

  final String name;
  final int correctCount;
  final int totalCount;

  double get accuracy => totalCount == 0 ? 0.0 : correctCount / totalCount;

  TopicAccuracy copyWith({
    String? name,
    int? correctCount,
    int? totalCount,
  }) {
    return TopicAccuracy(
      name: name ?? this.name,
      correctCount: correctCount ?? this.correctCount,
      totalCount: totalCount ?? this.totalCount,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'correctCount': correctCount,
        'totalCount': totalCount,
      };

  factory TopicAccuracy.fromJson(Map<String, dynamic> json) {
    return TopicAccuracy(
      name: json['name'] as String? ?? '',
      correctCount: (json['correctCount'] as num?)?.toInt() ?? 0,
      totalCount: (json['totalCount'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TopicAccuracy &&
        other.name == name &&
        other.correctCount == correctCount &&
        other.totalCount == totalCount;
  }

  @override
  int get hashCode => Object.hash(name, correctCount, totalCount);
}

@immutable
class ExamScoreBreakdown {
  const ExamScoreBreakdown({
    required this.totalScore,
    required this.maxScore,
    required this.totalCount,
    required this.correctCount,
    required this.wrongCount,
    required this.unansweredCount,
    required this.singleCorrect,
    required this.singleTotal,
    required this.singleScore,
    required this.singleMaxScore,
    required this.multipleCorrect,
    required this.multipleTotal,
    required this.multipleScore,
    required this.multipleMaxScore,
    required this.moduleAccuracies,
    required this.knowledgePointAccuracies,
    required this.itemResults,
  });

  final double totalScore;
  final double maxScore;
  final int totalCount;
  final int correctCount;
  final int wrongCount;
  final int unansweredCount;
  final int singleCorrect;
  final int singleTotal;
  final double singleScore;
  final double singleMaxScore;
  final int multipleCorrect;
  final int multipleTotal;
  final double multipleScore;
  final double multipleMaxScore;
  final List<TopicAccuracy> moduleAccuracies;
  final List<TopicAccuracy> knowledgePointAccuracies;
  final Map<String, bool> itemResults;

  double get accuracy => totalCount == 0 ? 0.0 : correctCount / totalCount;

  ExamScoreBreakdown copyWith({
    double? totalScore,
    double? maxScore,
    int? totalCount,
    int? correctCount,
    int? wrongCount,
    int? unansweredCount,
    int? singleCorrect,
    int? singleTotal,
    double? singleScore,
    double? singleMaxScore,
    int? multipleCorrect,
    int? multipleTotal,
    double? multipleScore,
    double? multipleMaxScore,
    List<TopicAccuracy>? moduleAccuracies,
    List<TopicAccuracy>? knowledgePointAccuracies,
    Map<String, bool>? itemResults,
  }) {
    return ExamScoreBreakdown(
      totalScore: totalScore ?? this.totalScore,
      maxScore: maxScore ?? this.maxScore,
      totalCount: totalCount ?? this.totalCount,
      correctCount: correctCount ?? this.correctCount,
      wrongCount: wrongCount ?? this.wrongCount,
      unansweredCount: unansweredCount ?? this.unansweredCount,
      singleCorrect: singleCorrect ?? this.singleCorrect,
      singleTotal: singleTotal ?? this.singleTotal,
      singleScore: singleScore ?? this.singleScore,
      singleMaxScore: singleMaxScore ?? this.singleMaxScore,
      multipleCorrect: multipleCorrect ?? this.multipleCorrect,
      multipleTotal: multipleTotal ?? this.multipleTotal,
      multipleScore: multipleScore ?? this.multipleScore,
      multipleMaxScore: multipleMaxScore ?? this.multipleMaxScore,
      moduleAccuracies: moduleAccuracies ?? this.moduleAccuracies,
      knowledgePointAccuracies:
          knowledgePointAccuracies ?? this.knowledgePointAccuracies,
      itemResults: itemResults ?? this.itemResults,
    );
  }

  Map<String, dynamic> toJson() => {
        'totalScore': totalScore,
        'maxScore': maxScore,
        'totalCount': totalCount,
        'correctCount': correctCount,
        'wrongCount': wrongCount,
        'unansweredCount': unansweredCount,
        'singleCorrect': singleCorrect,
        'singleTotal': singleTotal,
        'singleScore': singleScore,
        'singleMaxScore': singleMaxScore,
        'multipleCorrect': multipleCorrect,
        'multipleTotal': multipleTotal,
        'multipleScore': multipleScore,
        'multipleMaxScore': multipleMaxScore,
        'moduleAccuracies': moduleAccuracies.map((m) => m.toJson()).toList(),
        'knowledgePointAccuracies':
            knowledgePointAccuracies.map((k) => k.toJson()).toList(),
        'itemResults': itemResults,
      };

  factory ExamScoreBreakdown.fromJson(Map<String, dynamic> json) {
    final rawItemResults = Map<String, dynamic>.from(
      (json['itemResults'] as Map?) ?? const {},
    );
    return ExamScoreBreakdown(
      totalScore: (json['totalScore'] as num?)?.toDouble() ?? 0.0,
      maxScore: (json['maxScore'] as num?)?.toDouble() ?? 0.0,
      totalCount: (json['totalCount'] as num?)?.toInt() ?? 0,
      correctCount: (json['correctCount'] as num?)?.toInt() ?? 0,
      wrongCount: (json['wrongCount'] as num?)?.toInt() ?? 0,
      unansweredCount: (json['unansweredCount'] as num?)?.toInt() ?? 0,
      singleCorrect: (json['singleCorrect'] as num?)?.toInt() ?? 0,
      singleTotal: (json['singleTotal'] as num?)?.toInt() ?? 0,
      singleScore: (json['singleScore'] as num?)?.toDouble() ?? 0.0,
      singleMaxScore: (json['singleMaxScore'] as num?)?.toDouble() ?? 0.0,
      multipleCorrect: (json['multipleCorrect'] as num?)?.toInt() ?? 0,
      multipleTotal: (json['multipleTotal'] as num?)?.toInt() ?? 0,
      multipleScore: (json['multipleScore'] as num?)?.toDouble() ?? 0.0,
      multipleMaxScore: (json['multipleMaxScore'] as num?)?.toDouble() ?? 0.0,
      moduleAccuracies: (json['moduleAccuracies'] as List<dynamic>? ?? const [])
          .map((e) => TopicAccuracy.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      knowledgePointAccuracies:
          (json['knowledgePointAccuracies'] as List<dynamic>? ?? const [])
              .map(
                (e) =>
                    TopicAccuracy.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList(),
      itemResults: {
        for (final entry in rawItemResults.entries)
          entry.key: entry.value as bool? ?? false,
      },
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExamScoreBreakdown &&
        other.totalScore == totalScore &&
        other.maxScore == maxScore &&
        other.totalCount == totalCount &&
        other.correctCount == correctCount &&
        other.wrongCount == wrongCount &&
        other.unansweredCount == unansweredCount &&
        other.singleCorrect == singleCorrect &&
        other.singleTotal == singleTotal &&
        other.singleScore == singleScore &&
        other.singleMaxScore == singleMaxScore &&
        other.multipleCorrect == multipleCorrect &&
        other.multipleTotal == multipleTotal &&
        other.multipleScore == multipleScore &&
        other.multipleMaxScore == multipleMaxScore &&
        listEquals(other.moduleAccuracies, moduleAccuracies) &&
        listEquals(other.knowledgePointAccuracies, knowledgePointAccuracies) &&
        mapEquals(other.itemResults, itemResults);
  }

  @override
  int get hashCode => Object.hash(
        totalScore,
        maxScore,
        totalCount,
        correctCount,
        wrongCount,
        unansweredCount,
        singleCorrect,
        singleTotal,
        singleScore,
        singleMaxScore,
        multipleCorrect,
        multipleTotal,
        multipleScore,
        multipleMaxScore,
        Object.hashAll(moduleAccuracies),
        Object.hashAll(knowledgePointAccuracies),
        Object.hashAllUnordered(
          itemResults.entries.map((e) => Object.hash(e.key, e.value)),
        ),
      );
}
