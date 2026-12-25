import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'question.dart';

const Object _similarUnset = Object();

enum SimilarTypePreference {
  matchMistakes('match_mistakes', '自动匹配错题'),
  singleOnly('single_only', '仅单选'),
  multipleOnly('multiple_only', '仅多选'),
  mixed('mixed', '混合');

  const SimilarTypePreference(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static SimilarTypePreference fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in SimilarTypePreference.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return SimilarTypePreference.matchMistakes;
  }
}

enum SimilarDifficulty {
  foundation('foundation', '夯实基础'),
  examLike('exam_like', '贴近真题'),
  tricky('tricky', '易混拔高');

  const SimilarDifficulty(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static SimilarDifficulty fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in SimilarDifficulty.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return SimilarDifficulty.examLike;
  }
}

@immutable
class SimilarQuestionRequest {
  const SimilarQuestionRequest({
    required this.sourceQuestionIds,
    this.targetKnowledgePoints = const [],
    this.count = 5,
    this.typePreference = SimilarTypePreference.matchMistakes,
    this.difficulty = SimilarDifficulty.examLike,
    this.quickTags = const [],
    this.customPrompt = '',
  });

  final List<String> sourceQuestionIds;
  final List<String> targetKnowledgePoints;
  final int count;
  final SimilarTypePreference typePreference;
  final SimilarDifficulty difficulty;
  final List<String> quickTags;
  final String customPrompt;

  SimilarQuestionRequest copyWith({
    List<String>? sourceQuestionIds,
    List<String>? targetKnowledgePoints,
    int? count,
    SimilarTypePreference? typePreference,
    SimilarDifficulty? difficulty,
    List<String>? quickTags,
    String? customPrompt,
  }) {
    return SimilarQuestionRequest(
      sourceQuestionIds: sourceQuestionIds ?? this.sourceQuestionIds,
      targetKnowledgePoints:
          targetKnowledgePoints ?? this.targetKnowledgePoints,
      count: count ?? this.count,
      typePreference: typePreference ?? this.typePreference,
      difficulty: difficulty ?? this.difficulty,
      quickTags: quickTags ?? this.quickTags,
      customPrompt: customPrompt ?? this.customPrompt,
    );
  }

  Map<String, dynamic> toJson() => {
        'sourceQuestionIds': sourceQuestionIds,
        'targetKnowledgePoints': targetKnowledgePoints,
        'count': count,
        'typePreference': typePreference.storageValue,
        'difficulty': difficulty.storageValue,
        'quickTags': quickTags,
        'customPrompt': customPrompt,
      };

  factory SimilarQuestionRequest.fromJson(Map<String, dynamic> json) {
    return SimilarQuestionRequest(
      sourceQuestionIds: (json['sourceQuestionIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      targetKnowledgePoints:
          (json['targetKnowledgePoints'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(),
      count: (json['count'] as num?)?.toInt() ?? 5,
      typePreference: SimilarTypePreference.fromStorage(
        json['typePreference'] as String?,
      ),
      difficulty: SimilarDifficulty.fromStorage(json['difficulty'] as String?),
      quickTags: (json['quickTags'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      customPrompt: json['customPrompt'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SimilarQuestionRequest &&
        listEquals(other.sourceQuestionIds, sourceQuestionIds) &&
        listEquals(other.targetKnowledgePoints, targetKnowledgePoints) &&
        other.count == count &&
        other.typePreference == typePreference &&
        other.difficulty == difficulty &&
        listEquals(other.quickTags, quickTags) &&
        other.customPrompt == customPrompt;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(sourceQuestionIds),
        Object.hashAll(targetKnowledgePoints),
        count,
        typePreference,
        difficulty,
        Object.hashAll(quickTags),
        customPrompt,
      );
}

@immutable
class SimilarCandidate {
  const SimilarCandidate({
    required this.id,
    required this.source,
    this.existingQuestionId,
    required this.type,
    required this.stem,
    required this.options,
    required this.correctAnswers,
    required this.explanation,
    required this.moduleId,
    required this.moduleName,
    required this.targetKnowledgePoint,
    required this.similarityReason,
    required this.knowledgePoints,
    this.selected = true,
  });

  final String id;
  final String source;
  final String? existingQuestionId;
  final QuestionType type;
  final String stem;
  final List<QuestionOption> options;
  final List<String> correctAnswers;
  final String explanation;
  final String moduleId;
  final String moduleName;
  final String targetKnowledgePoint;
  final String similarityReason;
  final List<String> knowledgePoints;
  final bool selected;

  bool get isAiGenerated => source == 'ai_generated';

  SimilarCandidate copyWith({
    String? id,
    String? source,
    Object? existingQuestionId = _similarUnset,
    QuestionType? type,
    String? stem,
    List<QuestionOption>? options,
    List<String>? correctAnswers,
    String? explanation,
    String? moduleId,
    String? moduleName,
    String? targetKnowledgePoint,
    String? similarityReason,
    List<String>? knowledgePoints,
    bool? selected,
  }) {
    return SimilarCandidate(
      id: id ?? this.id,
      source: source ?? this.source,
      existingQuestionId: identical(existingQuestionId, _similarUnset)
          ? this.existingQuestionId
          : existingQuestionId as String?,
      type: type ?? this.type,
      stem: stem ?? this.stem,
      options: options ?? this.options,
      correctAnswers: correctAnswers ?? this.correctAnswers,
      explanation: explanation ?? this.explanation,
      moduleId: moduleId ?? this.moduleId,
      moduleName: moduleName ?? this.moduleName,
      targetKnowledgePoint: targetKnowledgePoint ?? this.targetKnowledgePoint,
      similarityReason: similarityReason ?? this.similarityReason,
      knowledgePoints: knowledgePoints ?? this.knowledgePoints,
      selected: selected ?? this.selected,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'source': source,
        'existingQuestionId': existingQuestionId,
        'type': type.storageValue,
        'stem': stem,
        'options': options.map((o) => o.toJson()).toList(),
        'correctAnswers': correctAnswers,
        'explanation': explanation,
        'moduleId': moduleId,
        'moduleName': moduleName,
        'targetKnowledgePoint': targetKnowledgePoint,
        'similarityReason': similarityReason,
        'knowledgePoints': knowledgePoints,
        'selected': selected,
      };

  factory SimilarCandidate.fromJson(Map<String, dynamic> json) {
    return SimilarCandidate(
      id: json['id'] as String? ?? '',
      source: json['source'] as String? ?? 'ai_generated',
      existingQuestionId: json['existingQuestionId'] as String?,
      type: QuestionType.fromStorage(json['type'] as String?),
      stem: json['stem'] as String? ?? '',
      options: (json['options'] as List<dynamic>? ?? const [])
          .map((e) => QuestionOption.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      correctAnswers: normalizeAnswers(
        (json['correctAnswers'] as List<dynamic>? ?? const [])
            .map((e) => e.toString()),
      ),
      explanation: json['explanation'] as String? ?? '',
      moduleId: json['moduleId'] as String? ?? '',
      moduleName: json['moduleName'] as String? ?? '',
      targetKnowledgePoint: json['targetKnowledgePoint'] as String? ?? '',
      similarityReason: json['similarityReason'] as String? ?? '',
      knowledgePoints: (json['knowledgePoints'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      selected: json['selected'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SimilarCandidate &&
        other.id == id &&
        other.source == source &&
        other.existingQuestionId == existingQuestionId &&
        other.type == type &&
        other.stem == stem &&
        listEquals(other.options, options) &&
        listEquals(other.correctAnswers, correctAnswers) &&
        other.explanation == explanation &&
        other.moduleId == moduleId &&
        other.moduleName == moduleName &&
        other.targetKnowledgePoint == targetKnowledgePoint &&
        other.similarityReason == similarityReason &&
        listEquals(other.knowledgePoints, knowledgePoints) &&
        other.selected == selected;
  }

  @override
  int get hashCode => Object.hash(
        id,
        source,
        existingQuestionId,
        type,
        stem,
        Object.hashAll(options),
        Object.hashAll(correctAnswers),
        explanation,
        moduleId,
        moduleName,
        targetKnowledgePoint,
        similarityReason,
        Object.hashAll(knowledgePoints),
        selected,
      );
}

@immutable
class AiSimilarSession {
  const AiSimilarSession({
    required this.id,
    required this.sourceQuestionIds,
    required this.userPrompt,
    required this.candidates,
    required this.createdAt,
  });

  final String id;
  final List<String> sourceQuestionIds;
  final String userPrompt;
  final List<SimilarCandidate> candidates;
  final int createdAt;

  AiSimilarSession copyWith({
    String? id,
    List<String>? sourceQuestionIds,
    String? userPrompt,
    List<SimilarCandidate>? candidates,
    int? createdAt,
  }) {
    return AiSimilarSession(
      id: id ?? this.id,
      sourceQuestionIds: sourceQuestionIds ?? this.sourceQuestionIds,
      userPrompt: userPrompt ?? this.userPrompt,
      candidates: candidates ?? this.candidates,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceQuestionIds': sourceQuestionIds,
        'userPrompt': userPrompt,
        'candidates': candidates.map((c) => c.toJson()).toList(),
        'createdAt': createdAt,
      };

  factory AiSimilarSession.fromJson(Map<String, dynamic> json) {
    return AiSimilarSession(
      id: json['id'] as String? ?? '',
      sourceQuestionIds:
          (json['sourceQuestionIds'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(),
      userPrompt: json['userPrompt'] as String? ?? '',
      candidates: (json['candidates'] as List<dynamic>? ?? const [])
          .map(
            (e) =>
                SimilarCandidate.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'source_question_ids_json': jsonEncode(sourceQuestionIds),
        'user_prompt': userPrompt,
        'candidates_json': jsonEncode(candidates.map((c) => c.toJson()).toList()),
        'created_at': createdAt,
      };

  factory AiSimilarSession.fromMap(Map<String, Object?> map) {
    final sourceIds =
        jsonDecode((map['source_question_ids_json'] as String?) ?? '[]')
            as List<dynamic>;
    final rawCandidates =
        jsonDecode((map['candidates_json'] as String?) ?? '[]') as List<dynamic>;
    return AiSimilarSession(
      id: map['id'] as String? ?? '',
      sourceQuestionIds: sourceIds.map((e) => e.toString()).toList(),
      userPrompt: (map['user_prompt'] as String?) ?? '',
      candidates: rawCandidates
          .map(
            (e) =>
                SimilarCandidate.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      createdAt: (map['created_at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AiSimilarSession &&
        other.id == id &&
        listEquals(other.sourceQuestionIds, sourceQuestionIds) &&
        other.userPrompt == userPrompt &&
        listEquals(other.candidates, candidates) &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        Object.hashAll(sourceQuestionIds),
        userPrompt,
        Object.hashAll(candidates),
        createdAt,
      );
}
