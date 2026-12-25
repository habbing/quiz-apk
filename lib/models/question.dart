import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

enum QuestionType {
  single('single', '单选题'),
  multiple('multiple', '多选题');

  const QuestionType(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static QuestionType fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in QuestionType.values) {
      if (value.storageValue == normalized || value.name == normalized) {
        return value;
      }
    }
    return QuestionType.single;
  }
}

enum QuestionSource {
  imported('imported', '导入'),
  aiGenerated('ai_generated', 'AI生成'),
  builtin('builtin', '示例');

  const QuestionSource(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static QuestionSource fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in QuestionSource.values) {
      if (value.storageValue == normalized || value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return QuestionSource.imported;
  }
}

enum AnswerSource {
  provided('provided', '原文提供'),
  aiInferred('ai_inferred', 'AI推断'),
  verified('verified', '已复核'),
  missing('missing', '缺答案');

  const AnswerSource(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static AnswerSource fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in AnswerSource.values) {
      if (value.storageValue == normalized || value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return AnswerSource.missing;
  }
}

const Set<String> _validAnswerKeys = {'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'};

/// Parses a raw answer string (supporting full-width `Ａ-Ｈ`/`ａ-ｈ`,
/// separators, lowercase, duplicates, and arbitrary order) into sorted
/// uppercase ASCII option keys in `A`–`H`.
List<String> parseAnswerString(String raw) {
  if (raw.isEmpty) return const [];
  final keys = <String>{};
  for (final codeUnit in raw.runes) {
    int normalized = codeUnit;
    if (normalized >= 0xFF21 && normalized <= 0xFF3A) {
      // Full-width A-Z -> ASCII A-Z
      normalized -= 0xFEE0;
    } else if (normalized >= 0xFF41 && normalized <= 0xFF5A) {
      // Full-width a-z -> ASCII a-z
      normalized -= 0xFEE0;
    }
    final char = String.fromCharCode(normalized).toUpperCase();
    if (_validAnswerKeys.contains(char)) {
      keys.add(char);
    }
  }
  final sorted = keys.toList()..sort();
  return sorted;
}

/// Normalizes an iterable of answer strings into deduplicated, sorted
/// uppercase ASCII option keys in `A`–`H`.
List<String> normalizeAnswers(Iterable<String> raw) {
  final keys = <String>{};
  for (final entry in raw) {
    keys.addAll(parseAnswerString(entry));
  }
  final sorted = keys.toList()..sort();
  return sorted;
}

/// Normalizes punctuation, full-width characters, casing, and redundant spacing
/// for stem-similarity warnings and content-hash computation.
String normalizeStemForWarning(String stem) {
  final buffer = StringBuffer();
  for (final rune in stem.runes) {
    if (rune == 0x3000) {
      buffer.write(' ');
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else {
      switch (rune) {
        case 0x3002: // 。
          buffer.write('.');
        case 0x3001: // 、
          buffer.write(',');
        case 0x201C: // “
        case 0x201D: // ”
          buffer.write('"');
        case 0x2018: // ‘
        case 0x2019: // ’
          buffer.write("'");
        case 0x2014: // —
          buffer.write('-');
        default:
          buffer.writeCharCode(rune);
      }
    }
  }
  var normalized = buffer.toString().toLowerCase();
  normalized = normalized.replaceAll(RegExp(r'\s+'), ' ').trim();
  normalized = normalized.replaceAllMapped(
    RegExp(r'\s*([()\[\],.:;?!])\s*'),
    (m) => m.group(1)!,
  );
  return normalized;
}

/// Computes a SHA-256 content fingerprint based on question type, normalized
/// stem, and sorted normalized option texts (independent of option keys).
String computeContentHash({
  required QuestionType type,
  required String stem,
  required List<QuestionOption> options,
}) {
  final normalizedStem = normalizeStemForWarning(stem);
  final normalizedOptions = options
      .map((o) => normalizeStemForWarning(o.text))
      .toList()
    ..sort();
  final payload =
      '${type.name}|$normalizedStem|${normalizedOptions.join('\x1f')}';
  return sha256.convert(utf8.encode(payload)).toString();
}

@immutable
class QuestionOption {
  const QuestionOption({
    required this.key,
    required this.text,
  });

  final String key;
  final String text;

  QuestionOption copyWith({
    String? key,
    String? text,
  }) {
    return QuestionOption(
      key: key ?? this.key,
      text: text ?? this.text,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'text': text,
      };

  factory QuestionOption.fromJson(Map<String, dynamic> json) {
    return QuestionOption(
      key: (json['key'] as String? ?? '').trim().toUpperCase(),
      text: json['text'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is QuestionOption && other.key == key && other.text == text;
  }

  @override
  int get hashCode => Object.hash(key, text);
}

@immutable
class Question {
  const Question({
    required this.id,
    required this.packId,
    required this.type,
    required this.stem,
    required this.options,
    required this.correctAnswers,
    required this.explanation,
    required this.moduleId,
    required this.knowledgePoints,
    required this.source,
    required this.answerSource,
    required this.aiEnriched,
    required this.inBank,
    required this.contentHash,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String packId;
  final QuestionType type;
  final String stem;
  final List<QuestionOption> options;
  final List<String> correctAnswers;
  final String explanation;
  final String moduleId;
  final List<String> knowledgePoints;
  final QuestionSource source;
  final AnswerSource answerSource;
  final bool aiEnriched;
  final bool inBank;
  final String contentHash;
  final int createdAt;
  final int updatedAt;

  bool get isPlayable =>
      options.length >= 2 &&
      correctAnswers.isNotEmpty &&
      answerSource != AnswerSource.missing;

  Question copyWith({
    String? id,
    String? packId,
    QuestionType? type,
    String? stem,
    List<QuestionOption>? options,
    List<String>? correctAnswers,
    String? explanation,
    String? moduleId,
    List<String>? knowledgePoints,
    QuestionSource? source,
    AnswerSource? answerSource,
    bool? aiEnriched,
    bool? inBank,
    String? contentHash,
    int? createdAt,
    int? updatedAt,
  }) {
    return Question(
      id: id ?? this.id,
      packId: packId ?? this.packId,
      type: type ?? this.type,
      stem: stem ?? this.stem,
      options: options ?? this.options,
      correctAnswers: correctAnswers ?? this.correctAnswers,
      explanation: explanation ?? this.explanation,
      moduleId: moduleId ?? this.moduleId,
      knowledgePoints: knowledgePoints ?? this.knowledgePoints,
      source: source ?? this.source,
      answerSource: answerSource ?? this.answerSource,
      aiEnriched: aiEnriched ?? this.aiEnriched,
      inBank: inBank ?? this.inBank,
      contentHash: contentHash ?? this.contentHash,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'packId': packId,
        'type': type.storageValue,
        'stem': stem,
        'options': options.map((o) => o.toJson()).toList(),
        'correctAnswers': correctAnswers,
        'explanation': explanation,
        'moduleId': moduleId,
        'knowledgePoints': knowledgePoints,
        'source': source.storageValue,
        'answerSource': answerSource.storageValue,
        'aiEnriched': aiEnriched,
        'inBank': inBank,
        'contentHash': contentHash,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory Question.fromJson(Map<String, dynamic> json) {
    final rawOptions = (json['options'] as List<dynamic>? ?? const []);
    final rawAnswers = (json['correctAnswers'] as List<dynamic>? ?? const [])
        .map((e) => e.toString());
    final rawKps = (json['knowledgePoints'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    return Question(
      id: json['id'] as String? ?? '',
      packId: json['packId'] as String? ?? '',
      type: QuestionType.fromStorage(json['type'] as String?),
      stem: json['stem'] as String? ?? '',
      options: rawOptions
          .map((e) => QuestionOption.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      correctAnswers: normalizeAnswers(rawAnswers),
      explanation: json['explanation'] as String? ?? '',
      moduleId: json['moduleId'] as String? ?? '',
      knowledgePoints: rawKps,
      source: QuestionSource.fromStorage(json['source'] as String?),
      answerSource: AnswerSource.fromStorage(json['answerSource'] as String?),
      aiEnriched: json['aiEnriched'] as bool? ?? false,
      inBank: json['inBank'] as bool? ?? true,
      contentHash: json['contentHash'] as String? ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'pack_id': packId,
        'type': type.storageValue,
        'stem': stem,
        'options_json': jsonEncode(options.map((o) => o.toJson()).toList()),
        'correct_answers_json': jsonEncode(correctAnswers),
        'explanation': explanation,
        'module_id': moduleId,
        'knowledge_points_json': jsonEncode(knowledgePoints),
        'source': source.storageValue,
        'answer_source': answerSource.storageValue,
        'ai_enriched': aiEnriched ? 1 : 0,
        'in_bank': inBank ? 1 : 0,
        'content_hash': contentHash,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  factory Question.fromMap(Map<String, Object?> map) {
    final decodedOptions =
        jsonDecode((map['options_json'] as String?) ?? '[]') as List<dynamic>;
    final decodedAnswers =
        jsonDecode((map['correct_answers_json'] as String?) ?? '[]')
            as List<dynamic>;
    final decodedKps =
        jsonDecode((map['knowledge_points_json'] as String?) ?? '[]')
            as List<dynamic>;
    return Question(
      id: map['id'] as String? ?? '',
      packId: map['pack_id'] as String? ?? '',
      type: QuestionType.fromStorage(map['type'] as String?),
      stem: map['stem'] as String? ?? '',
      options: decodedOptions
          .map((e) => QuestionOption.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      correctAnswers: normalizeAnswers(decodedAnswers.map((e) => e.toString())),
      explanation: map['explanation'] as String? ?? '',
      moduleId: map['module_id'] as String? ?? '',
      knowledgePoints: decodedKps.map((e) => e.toString()).toList(),
      source: QuestionSource.fromStorage(map['source'] as String?),
      answerSource: AnswerSource.fromStorage(map['answer_source'] as String?),
      aiEnriched: ((map['ai_enriched'] as num?)?.toInt() ?? 0) == 1,
      inBank: ((map['in_bank'] as num?)?.toInt() ?? 1) == 1,
      contentHash: map['content_hash'] as String? ?? '',
      createdAt: (map['created_at'] as num?)?.toInt() ?? 0,
      updatedAt: (map['updated_at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Question &&
        other.id == id &&
        other.packId == packId &&
        other.type == type &&
        other.stem == stem &&
        listEquals(other.options, options) &&
        listEquals(other.correctAnswers, correctAnswers) &&
        other.explanation == explanation &&
        other.moduleId == moduleId &&
        listEquals(other.knowledgePoints, knowledgePoints) &&
        other.source == source &&
        other.answerSource == answerSource &&
        other.aiEnriched == aiEnriched &&
        other.inBank == inBank &&
        other.contentHash == contentHash &&
        other.createdAt == createdAt &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        packId,
        type,
        stem,
        Object.hashAll(options),
        Object.hashAll(correctAnswers),
        explanation,
        moduleId,
        Object.hashAll(knowledgePoints),
        source,
        answerSource,
        aiEnriched,
        inBank,
        contentHash,
        createdAt,
        updatedAt,
      );
}
