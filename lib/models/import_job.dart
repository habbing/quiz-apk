import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'question.dart';

const Object _importUnset = Object();

enum ImportResolution {
  skip('skip', '跳过重复'),
  overwrite('overwrite', '覆盖更新'),
  keepBoth('keep_both', '仍作为新题导入');

  const ImportResolution(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ImportResolution fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in ImportResolution.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return ImportResolution.skip;
  }
}

enum DuplicateKind {
  none('none', '无重复'),
  exactContent('exact_content', '精确重复'),
  stemOnly('stem_only', '仅题干相似');

  const DuplicateKind(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static DuplicateKind fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in DuplicateKind.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return DuplicateKind.none;
  }
}

enum ImportJobStatus {
  inProgress('in_progress', '进行中'),
  paused('paused', '已暂停'),
  completed('completed', '已完成'),
  failed('failed', '失败');

  const ImportJobStatus(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ImportJobStatus fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in ImportJobStatus.values) {
      if (value.storageValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return ImportJobStatus.inProgress;
  }
}

@immutable
class ParsedCandidateQuestion {
  const ParsedCandidateQuestion({
    required this.localId,
    required this.type,
    required this.stem,
    required this.options,
    required this.correctAnswers,
    required this.explanation,
    required this.moduleId,
    required this.suggestedModuleName,
    required this.knowledgePoints,
    required this.answerSource,
    required this.aiEnriched,
    required this.contentHash,
    required this.normalizedStem,
    this.duplicateKind = DuplicateKind.none,
    this.duplicateQuestionId,
    this.resolution = ImportResolution.keepBoth,
    this.excluded = false,
  });

  final String localId;
  final QuestionType type;
  final String stem;
  final List<QuestionOption> options;
  final List<String> correctAnswers;
  final String explanation;
  final String moduleId;
  final String suggestedModuleName;
  final List<String> knowledgePoints;
  final AnswerSource answerSource;
  final bool aiEnriched;
  final String contentHash;
  final String normalizedStem;
  final DuplicateKind duplicateKind;
  final String? duplicateQuestionId;
  final ImportResolution resolution;
  final bool excluded;

  bool get hasOptionError => options.length < 2;

  bool get isMissingAnswer =>
      correctAnswers.isEmpty || answerSource == AnswerSource.missing;

  ParsedCandidateQuestion copyWith({
    String? localId,
    QuestionType? type,
    String? stem,
    List<QuestionOption>? options,
    List<String>? correctAnswers,
    String? explanation,
    String? moduleId,
    String? suggestedModuleName,
    List<String>? knowledgePoints,
    AnswerSource? answerSource,
    bool? aiEnriched,
    String? contentHash,
    String? normalizedStem,
    DuplicateKind? duplicateKind,
    Object? duplicateQuestionId = _importUnset,
    ImportResolution? resolution,
    bool? excluded,
  }) {
    return ParsedCandidateQuestion(
      localId: localId ?? this.localId,
      type: type ?? this.type,
      stem: stem ?? this.stem,
      options: options ?? this.options,
      correctAnswers: correctAnswers ?? this.correctAnswers,
      explanation: explanation ?? this.explanation,
      moduleId: moduleId ?? this.moduleId,
      suggestedModuleName: suggestedModuleName ?? this.suggestedModuleName,
      knowledgePoints: knowledgePoints ?? this.knowledgePoints,
      answerSource: answerSource ?? this.answerSource,
      aiEnriched: aiEnriched ?? this.aiEnriched,
      contentHash: contentHash ?? this.contentHash,
      normalizedStem: normalizedStem ?? this.normalizedStem,
      duplicateKind: duplicateKind ?? this.duplicateKind,
      duplicateQuestionId: identical(duplicateQuestionId, _importUnset)
          ? this.duplicateQuestionId
          : duplicateQuestionId as String?,
      resolution: resolution ?? this.resolution,
      excluded: excluded ?? this.excluded,
    );
  }

  Map<String, dynamic> toJson() => {
        'localId': localId,
        'type': type.storageValue,
        'stem': stem,
        'options': options.map((o) => o.toJson()).toList(),
        'correctAnswers': correctAnswers,
        'explanation': explanation,
        'moduleId': moduleId,
        'suggestedModuleName': suggestedModuleName,
        'knowledgePoints': knowledgePoints,
        'answerSource': answerSource.storageValue,
        'aiEnriched': aiEnriched,
        'contentHash': contentHash,
        'normalizedStem': normalizedStem,
        'duplicateKind': duplicateKind.storageValue,
        'duplicateQuestionId': duplicateQuestionId,
        'resolution': resolution.storageValue,
        'excluded': excluded,
      };

  factory ParsedCandidateQuestion.fromJson(Map<String, dynamic> json) {
    return ParsedCandidateQuestion(
      localId: json['localId'] as String? ?? '',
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
      suggestedModuleName: json['suggestedModuleName'] as String? ?? '',
      knowledgePoints: (json['knowledgePoints'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      answerSource: AnswerSource.fromStorage(json['answerSource'] as String?),
      aiEnriched: json['aiEnriched'] as bool? ?? false,
      contentHash: json['contentHash'] as String? ?? '',
      normalizedStem: json['normalizedStem'] as String? ?? '',
      duplicateKind: DuplicateKind.fromStorage(json['duplicateKind'] as String?),
      duplicateQuestionId: json['duplicateQuestionId'] as String?,
      resolution: ImportResolution.fromStorage(json['resolution'] as String?),
      excluded: json['excluded'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ParsedCandidateQuestion &&
        other.localId == localId &&
        other.type == type &&
        other.stem == stem &&
        listEquals(other.options, options) &&
        listEquals(other.correctAnswers, correctAnswers) &&
        other.explanation == explanation &&
        other.moduleId == moduleId &&
        other.suggestedModuleName == suggestedModuleName &&
        listEquals(other.knowledgePoints, knowledgePoints) &&
        other.answerSource == answerSource &&
        other.aiEnriched == aiEnriched &&
        other.contentHash == contentHash &&
        other.normalizedStem == normalizedStem &&
        other.duplicateKind == duplicateKind &&
        other.duplicateQuestionId == duplicateQuestionId &&
        other.resolution == resolution &&
        other.excluded == excluded;
  }

  @override
  int get hashCode => Object.hash(
        localId,
        type,
        stem,
        Object.hashAll(options),
        Object.hashAll(correctAnswers),
        explanation,
        moduleId,
        suggestedModuleName,
        Object.hashAll(knowledgePoints),
        answerSource,
        aiEnriched,
        contentHash,
        normalizedStem,
        duplicateKind,
        duplicateQuestionId,
        resolution,
        excluded,
      );
}

@immutable
class ImportJob {
  const ImportJob({
    required this.id,
    required this.sourceName,
    required this.rawText,
    required this.totalChunks,
    required this.completedChunks,
    required this.parsedItems,
    required this.status,
    required this.updatedAt,
  });

  final String id;
  final String sourceName;
  final String rawText;
  final int totalChunks;
  final int completedChunks;
  final List<ParsedCandidateQuestion> parsedItems;
  final ImportJobStatus status;
  final int updatedAt;

  ImportJob copyWith({
    String? id,
    String? sourceName,
    String? rawText,
    int? totalChunks,
    int? completedChunks,
    List<ParsedCandidateQuestion>? parsedItems,
    ImportJobStatus? status,
    int? updatedAt,
  }) {
    return ImportJob(
      id: id ?? this.id,
      sourceName: sourceName ?? this.sourceName,
      rawText: rawText ?? this.rawText,
      totalChunks: totalChunks ?? this.totalChunks,
      completedChunks: completedChunks ?? this.completedChunks,
      parsedItems: parsedItems ?? this.parsedItems,
      status: status ?? this.status,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceName': sourceName,
        'rawText': rawText,
        'totalChunks': totalChunks,
        'completedChunks': completedChunks,
        'parsedItems': parsedItems.map((p) => p.toJson()).toList(),
        'status': status.storageValue,
        'updatedAt': updatedAt,
      };

  factory ImportJob.fromJson(Map<String, dynamic> json) {
    return ImportJob(
      id: json['id'] as String? ?? '',
      sourceName: json['sourceName'] as String? ?? '',
      rawText: json['rawText'] as String? ?? '',
      totalChunks: (json['totalChunks'] as num?)?.toInt() ?? 0,
      completedChunks: (json['completedChunks'] as num?)?.toInt() ?? 0,
      parsedItems: (json['parsedItems'] as List<dynamic>? ?? const [])
          .map(
            (e) => ParsedCandidateQuestion.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      status: ImportJobStatus.fromStorage(json['status'] as String?),
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'source_name': sourceName,
        'raw_text': rawText,
        'total_chunks': totalChunks,
        'completed_chunks': completedChunks,
        'parsed_items_json':
            jsonEncode(parsedItems.map((p) => p.toJson()).toList()),
        'status': status.storageValue,
        'updated_at': updatedAt,
      };

  factory ImportJob.fromMap(Map<String, Object?> map) {
    final rawItems =
        jsonDecode((map['parsed_items_json'] as String?) ?? '[]') as List<dynamic>;
    return ImportJob(
      id: map['id'] as String? ?? '',
      sourceName: map['source_name'] as String? ?? '',
      rawText: map['raw_text'] as String? ?? '',
      totalChunks: (map['total_chunks'] as num?)?.toInt() ?? 0,
      completedChunks: (map['completed_chunks'] as num?)?.toInt() ?? 0,
      parsedItems: rawItems
          .map(
            (e) => ParsedCandidateQuestion.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      status: ImportJobStatus.fromStorage(map['status'] as String?),
      updatedAt: (map['updated_at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ImportJob &&
        other.id == id &&
        other.sourceName == sourceName &&
        other.rawText == rawText &&
        other.totalChunks == totalChunks &&
        other.completedChunks == completedChunks &&
        listEquals(other.parsedItems, parsedItems) &&
        other.status == status &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        sourceName,
        rawText,
        totalChunks,
        completedChunks,
        Object.hashAll(parsedItems),
        status,
        updatedAt,
      );
}
