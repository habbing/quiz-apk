import 'package:flutter/foundation.dart';

@immutable
class PoliticsModule {
  const PoliticsModule({
    required this.id,
    required this.name,
    required this.sortOrder,
    required this.isBuiltin,
  });

  final String id;
  final String name;
  final int sortOrder;
  final bool isBuiltin;

  PoliticsModule copyWith({
    String? id,
    String? name,
    int? sortOrder,
    bool? isBuiltin,
  }) {
    return PoliticsModule(
      id: id ?? this.id,
      name: name ?? this.name,
      sortOrder: sortOrder ?? this.sortOrder,
      isBuiltin: isBuiltin ?? this.isBuiltin,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'sortOrder': sortOrder,
        'isBuiltin': isBuiltin,
      };

  factory PoliticsModule.fromJson(Map<String, dynamic> json) {
    return PoliticsModule(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
      isBuiltin: json['isBuiltin'] as bool? ?? false,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'sort_order': sortOrder,
        'is_builtin': isBuiltin ? 1 : 0,
      };

  factory PoliticsModule.fromMap(Map<String, Object?> map) {
    return PoliticsModule(
      id: map['id'] as String? ?? '',
      name: map['name'] as String? ?? '',
      sortOrder: (map['sort_order'] as num?)?.toInt() ?? 0,
      isBuiltin: ((map['is_builtin'] as num?)?.toInt() ?? 0) == 1,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PoliticsModule &&
        other.id == id &&
        other.name == name &&
        other.sortOrder == sortOrder &&
        other.isBuiltin == isBuiltin;
  }

  @override
  int get hashCode => Object.hash(id, name, sortOrder, isBuiltin);
}

@immutable
class QuestionPack {
  const QuestionPack({
    required this.id,
    required this.name,
    required this.sourceType,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String sourceType;
  final int createdAt;

  QuestionPack copyWith({
    String? id,
    String? name,
    String? sourceType,
    int? createdAt,
  }) {
    return QuestionPack(
      id: id ?? this.id,
      name: name ?? this.name,
      sourceType: sourceType ?? this.sourceType,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'sourceType': sourceType,
        'createdAt': createdAt,
      };

  factory QuestionPack.fromJson(Map<String, dynamic> json) {
    return QuestionPack(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sourceType: json['sourceType'] as String? ?? 'import',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'source_type': sourceType,
        'created_at': createdAt,
      };

  factory QuestionPack.fromMap(Map<String, Object?> map) {
    return QuestionPack(
      id: map['id'] as String? ?? '',
      name: map['name'] as String? ?? '',
      sourceType: map['source_type'] as String? ?? 'import',
      createdAt: (map['created_at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is QuestionPack &&
        other.id == id &&
        other.name == name &&
        other.sourceType == sourceType &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(id, name, sourceType, createdAt);
}
