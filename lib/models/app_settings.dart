import 'package:flutter/foundation.dart';

enum AiProviderPreset {
  deepseek(
    storageValue: 'deepseek',
    displayName: 'DeepSeek',
    defaultBaseUrl: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
  ),
  qwen(
    storageValue: 'qwen',
    displayName: '通义千问 (DashScope)',
    defaultBaseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-plus',
  ),
  kimi(
    storageValue: 'kimi',
    displayName: 'Kimi (Moonshot)',
    defaultBaseUrl: 'https://api.moonshot.cn/v1',
    defaultModel: 'moonshot-v1-8k',
  ),
  zhipu(
    storageValue: 'zhipu',
    displayName: '智谱 (BigModel)',
    defaultBaseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModel: 'glm-4-flash',
  ),
  openai(
    storageValue: 'openai',
    displayName: 'OpenAI',
    defaultBaseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
  ),
  custom(
    storageValue: 'custom',
    displayName: '自定义 (OpenAI 兼容)',
    defaultBaseUrl: '',
    defaultModel: '',
  );

  const AiProviderPreset({
    required this.storageValue,
    required this.displayName,
    required this.defaultBaseUrl,
    required this.defaultModel,
  });

  final String storageValue;
  final String displayName;
  final String defaultBaseUrl;
  final String defaultModel;

  static AiProviderPreset fromStorage(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in AiProviderPreset.values) {
      if (value.storageValue == normalized || value.name == normalized) {
        return value;
      }
    }
    return AiProviderPreset.deepseek;
  }
}

@immutable
class AppSettings {
  const AppSettings({
    required this.providerPreset,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    required this.timeoutSeconds,
    required this.defaultSingleScore,
    required this.defaultMultiScore,
    required this.autoNextOnSingle,
    required this.defaultShuffleOptions,
    required this.autoMasterThreshold,
  });

  factory AppSettings.defaults() {
    return const AppSettings(
      providerPreset: AiProviderPreset.deepseek,
      baseUrl: 'https://api.deepseek.com/v1',
      apiKey: '',
      model: 'deepseek-chat',
      timeoutSeconds: 60,
      defaultSingleScore: 1.0,
      defaultMultiScore: 2.0,
      autoNextOnSingle: false,
      defaultShuffleOptions: false,
      autoMasterThreshold: 2,
    );
  }

  final AiProviderPreset providerPreset;
  final String baseUrl;
  final String apiKey;
  final String model;
  final int timeoutSeconds;
  final double defaultSingleScore;
  final double defaultMultiScore;
  final bool autoNextOnSingle;
  final bool defaultShuffleOptions;
  final int autoMasterThreshold;

  bool get hasApiKey => apiKey.trim().isNotEmpty;

  AppSettings copyWith({
    AiProviderPreset? providerPreset,
    String? baseUrl,
    String? apiKey,
    String? model,
    int? timeoutSeconds,
    double? defaultSingleScore,
    double? defaultMultiScore,
    bool? autoNextOnSingle,
    bool? defaultShuffleOptions,
    int? autoMasterThreshold,
  }) {
    return AppSettings(
      providerPreset: providerPreset ?? this.providerPreset,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
      defaultSingleScore: defaultSingleScore ?? this.defaultSingleScore,
      defaultMultiScore: defaultMultiScore ?? this.defaultMultiScore,
      autoNextOnSingle: autoNextOnSingle ?? this.autoNextOnSingle,
      defaultShuffleOptions:
          defaultShuffleOptions ?? this.defaultShuffleOptions,
      autoMasterThreshold: autoMasterThreshold ?? this.autoMasterThreshold,
    );
  }

  Map<String, dynamic> toJson() => {
        'providerPreset': providerPreset.storageValue,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
        'timeoutSeconds': timeoutSeconds,
        'defaultSingleScore': defaultSingleScore,
        'defaultMultiScore': defaultMultiScore,
        'autoNextOnSingle': autoNextOnSingle,
        'defaultShuffleOptions': defaultShuffleOptions,
        'autoMasterThreshold': autoMasterThreshold,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final defaults = AppSettings.defaults();
    final preset = AiProviderPreset.fromStorage(
      json['providerPreset'] as String?,
    );
    return AppSettings(
      providerPreset: preset,
      baseUrl: json['baseUrl'] as String? ?? preset.defaultBaseUrl,
      apiKey: json['apiKey'] as String? ?? defaults.apiKey,
      model: json['model'] as String? ?? preset.defaultModel,
      timeoutSeconds:
          (json['timeoutSeconds'] as num?)?.toInt() ?? defaults.timeoutSeconds,
      defaultSingleScore: (json['defaultSingleScore'] as num?)?.toDouble() ??
          defaults.defaultSingleScore,
      defaultMultiScore: (json['defaultMultiScore'] as num?)?.toDouble() ??
          defaults.defaultMultiScore,
      autoNextOnSingle:
          json['autoNextOnSingle'] as bool? ?? defaults.autoNextOnSingle,
      defaultShuffleOptions: json['defaultShuffleOptions'] as bool? ??
          defaults.defaultShuffleOptions,
      autoMasterThreshold: (json['autoMasterThreshold'] as num?)?.toInt() ??
          defaults.autoMasterThreshold,
    );
  }

  Map<String, Object?> toMap() => {
        'provider_preset': providerPreset.storageValue,
        'base_url': baseUrl,
        'api_key': apiKey,
        'model': model,
        'timeout_seconds': timeoutSeconds,
        'default_single_score': defaultSingleScore,
        'default_multi_score': defaultMultiScore,
        'auto_next_on_single': autoNextOnSingle ? 1 : 0,
        'default_shuffle_options': defaultShuffleOptions ? 1 : 0,
        'auto_master_threshold': autoMasterThreshold,
      };

  factory AppSettings.fromMap(Map<String, Object?> map) {
    final defaults = AppSettings.defaults();
    final preset = AiProviderPreset.fromStorage(
      map['provider_preset'] as String?,
    );
    return AppSettings(
      providerPreset: preset,
      baseUrl: map['base_url'] as String? ?? preset.defaultBaseUrl,
      apiKey: map['api_key'] as String? ?? defaults.apiKey,
      model: map['model'] as String? ?? preset.defaultModel,
      timeoutSeconds: (map['timeout_seconds'] as num?)?.toInt() ??
          defaults.timeoutSeconds,
      defaultSingleScore: (map['default_single_score'] as num?)?.toDouble() ??
          defaults.defaultSingleScore,
      defaultMultiScore: (map['default_multi_score'] as num?)?.toDouble() ??
          defaults.defaultMultiScore,
      autoNextOnSingle:
          ((map['auto_next_on_single'] as num?)?.toInt() ?? 0) == 1,
      defaultShuffleOptions:
          ((map['default_shuffle_options'] as num?)?.toInt() ?? 0) == 1,
      autoMasterThreshold: (map['auto_master_threshold'] as num?)?.toInt() ??
          defaults.autoMasterThreshold,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppSettings &&
        other.providerPreset == providerPreset &&
        other.baseUrl == baseUrl &&
        other.apiKey == apiKey &&
        other.model == model &&
        other.timeoutSeconds == timeoutSeconds &&
        other.defaultSingleScore == defaultSingleScore &&
        other.defaultMultiScore == defaultMultiScore &&
        other.autoNextOnSingle == autoNextOnSingle &&
        other.defaultShuffleOptions == defaultShuffleOptions &&
        other.autoMasterThreshold == autoMasterThreshold;
  }

  @override
  int get hashCode => Object.hash(
        providerPreset,
        baseUrl,
        apiKey,
        model,
        timeoutSeconds,
        defaultSingleScore,
        defaultMultiScore,
        autoNextOnSingle,
        defaultShuffleOptions,
        autoMasterThreshold,
      );
}
