import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'question.dart';

const Object _mistakeUnset = Object();

enum MistakeStatus {
  active('active', '待攻克'),
  mastered('mastered', '已掌握');

  const MistakeStatus(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static MistakeStatus fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in MistakeStatus.values) {
      if (value.storageValue == normalized || value.name == normalized) {
        return value;
      }
    }
    return MistakeStatus.active;
  }
}

enum MistakeSortOrder {
  lastWrongAtDesc('last_wrong_at_desc', '最近出错'),
  wrongCountDesc('wrong_count_desc', '出错次数');

  const MistakeSortOrder(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static MistakeSortOrder fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in MistakeSortOrder.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return MistakeSortOrder.lastWrongAtDesc;
  }
}

@immutable
class MistakeRecord {
  const MistakeRecord({
    required this.questionId,
    required this.wrongCount,
    required this.correctStreak,
    required this.lastWrongChoices,
    required this.status,
    required this.note,
    required this.aiDeepAnalysis,
    required this.firstWrongAt,
    required this.lastWrongAt,
  });

  final String questionId;
  final int wrongCount;
  final int correctStreak;
  final List<String> lastWrongChoices;
  final MistakeStatus status;
  final String note;
  final String aiDeepAnalysis;
  final int firstWrongAt;
  final int lastWrongAt;

  MistakeRecord copyWith({
    String? questionId,
    int? wrongCount,
    int? correctStreak,
    List<String>? lastWrongChoices,
    MistakeStatus? status,
    String? note,
    String? aiDeepAnalysis,
    int? firstWrongAt,
    int? lastWrongAt,
  }) {
    return MistakeRecord(
      questionId: questionId ?? this.questionId,
      wrongCount: wrongCount ?? this.wrongCount,
      correctStreak: correctStreak ?? this.correctStreak,
      lastWrongChoices: lastWrongChoices ?? this.lastWrongChoices,
      status: status ?? this.status,
      note: note ?? this.note,
      aiDeepAnalysis: aiDeepAnalysis ?? this.aiDeepAnalysis,
      firstWrongAt: firstWrongAt ?? this.firstWrongAt,
      lastWrongAt: lastWrongAt ?? this.lastWrongAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'questionId': questionId,
        'wrongCount': wrongCount,
        'correctStreak': correctStreak,
        'lastWrongChoices': lastWrongChoices,
        'status': status.storageValue,
        'note': note,
        'aiDeepAnalysis': aiDeepAnalysis,
        'firstWrongAt': firstWrongAt,
        'lastWrongAt': lastWrongAt,
      };

  factory MistakeRecord.fromJson(Map<String, dynamic> json) {
    return MistakeRecord(
      questionId: json['questionId'] as String? ?? '',
      wrongCount: (json['wrongCount'] as num?)?.toInt() ?? 0,
      correctStreak: (json['correctStreak'] as num?)?.toInt() ?? 0,
      lastWrongChoices: normalizeAnswers(
        (json['lastWrongChoices'] as List<dynamic>? ?? const [])
            .map((e) => e.toString()),
      ),
      status: MistakeStatus.fromStorage(json['status'] as String?),
      note: json['note'] as String? ?? '',
      aiDeepAnalysis: json['aiDeepAnalysis'] as String? ?? '',
      firstWrongAt: (json['firstWrongAt'] as num?)?.toInt() ?? 0,
      lastWrongAt: (json['lastWrongAt'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toMap() => {
        'question_id': questionId,
        'wrong_count': wrongCount,
        'correct_streak': correctStreak,
        'last_wrong_choices_json': jsonEncode(lastWrongChoices),
        'status': status.storageValue,
        'note': note,
        'ai_deep_analysis': aiDeepAnalysis,
        'first_wrong_at': firstWrongAt,
        'last_wrong_at': lastWrongAt,
      };

  factory MistakeRecord.fromMap(Map<String, Object?> map) {
    final rawChoices =
        jsonDecode((map['last_wrong_choices_json'] as String?) ?? '[]')
            as List<dynamic>;
    return MistakeRecord(
      questionId: map['question_id'] as String? ?? '',
      wrongCount: (map['wrong_count'] as num?)?.toInt() ?? 0,
      correctStreak: (map['correct_streak'] as num?)?.toInt() ?? 0,
      lastWrongChoices: normalizeAnswers(rawChoices.map((e) => e.toString())),
      status: MistakeStatus.fromStorage(map['status'] as String?),
      note: (map['note'] as String?) ?? '',
      aiDeepAnalysis: (map['ai_deep_analysis'] as String?) ?? '',
      firstWrongAt: (map['first_wrong_at'] as num?)?.toInt() ?? 0,
      lastWrongAt: (map['last_wrong_at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MistakeRecord &&
        other.questionId == questionId &&
        other.wrongCount == wrongCount &&
        other.correctStreak == correctStreak &&
        listEquals(other.lastWrongChoices, lastWrongChoices) &&
        other.status == status &&
        other.note == note &&
        other.aiDeepAnalysis == aiDeepAnalysis &&
        other.firstWrongAt == firstWrongAt &&
        other.lastWrongAt == lastWrongAt;
  }

  @override
  int get hashCode => Object.hash(
        questionId,
        wrongCount,
        correctStreak,
        Object.hashAll(lastWrongChoices),
        status,
        note,
        aiDeepAnalysis,
        firstWrongAt,
        lastWrongAt,
      );
}

@immutable
class MistakeFilter {
  const MistakeFilter({
    this.status,
    this.moduleId,
    this.knowledgePoint,
    this.searchQuery,
    this.sortBy = MistakeSortOrder.lastWrongAtDesc,
  });

  final MistakeStatus? status;
  final String? moduleId;
  final String? knowledgePoint;
  final String? searchQuery;
  final MistakeSortOrder sortBy;

  MistakeFilter copyWith({
    Object? status = _mistakeUnset,
    Object? moduleId = _mistakeUnset,
    Object? knowledgePoint = _mistakeUnset,
    Object? searchQuery = _mistakeUnset,
    MistakeSortOrder? sortBy,
  }) {
    return MistakeFilter(
      status: identical(status, _mistakeUnset)
          ? this.status
          : status as MistakeStatus?,
      moduleId: identical(moduleId, _mistakeUnset)
          ? this.moduleId
          : moduleId as String?,
      knowledgePoint: identical(knowledgePoint, _mistakeUnset)
          ? this.knowledgePoint
          : knowledgePoint as String?,
      searchQuery: identical(searchQuery, _mistakeUnset)
          ? this.searchQuery
          : searchQuery as String?,
      sortBy: sortBy ?? this.sortBy,
    );
  }

  Map<String, dynamic> toJson() => {
        'status': status?.storageValue,
        'moduleId': moduleId,
        'knowledgePoint': knowledgePoint,
        'searchQuery': searchQuery,
        'sortBy': sortBy.storageValue,
      };

  factory MistakeFilter.fromJson(Map<String, dynamic> json) {
    final statusRaw = json['status'] as String?;
    return MistakeFilter(
      status: statusRaw == null ? null : MistakeStatus.fromStorage(statusRaw),
      moduleId: json['moduleId'] as String?,
      knowledgePoint: json['knowledgePoint'] as String?,
      searchQuery: json['searchQuery'] as String?,
      sortBy: MistakeSortOrder.fromStorage(json['sortBy'] as String?),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MistakeFilter &&
        other.status == status &&
        other.moduleId == moduleId &&
        other.knowledgePoint == knowledgePoint &&
        other.searchQuery == searchQuery &&
        other.sortBy == sortBy;
  }

  @override
  int get hashCode =>
      Object.hash(status, moduleId, knowledgePoint, searchQuery, sortBy);
}
