import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/app_settings.dart';

/// Exception thrown by [OpenAiCompatClient] with a user-facing Simplified
/// Chinese diagnostic message and optional HTTP status code.
class AiClientException implements Exception {
  const AiClientException(
    this.message, {
    this.statusCode,
    this.isRetryable = false,
  });

  final String message;
  final int? statusCode;

  /// Whether a caller may safely retry this failure once as a transient error.
  ///
  /// True for timeouts, network errors, HTTP 429/5xx, and schema mismatches;
  /// false for 4xx client/auth errors, local config errors, and already-retried
  /// double-JSON failures from [OpenAiCompatClient.chatJson].
  final bool isRetryable;

  @override
  String toString() => statusCode != null
      ? 'AiClientException($statusCode): $message'
      : 'AiClientException: $message';
}

/// Direct HTTP client for OpenAI-compatible `/chat/completions` endpoints.
class OpenAiCompatClient {
  OpenAiCompatClient({http.Client? httpClient})
      : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;

  static const String _jsonRetryReminder =
      '【格式纠正要求】你上一次的回复不是合法 JSON。'
      '本次请严格只输出合法的 JSON 对象或数组，不要包含任何解释性文字、'
      '前后缀或 Markdown 代码块，也不要有尾随逗号。';

  /// Sends a chat completion request and returns the assistant message text.
  Future<String> chatCompletion({
    required AppSettings settings,
    required String systemPrompt,
    required String userPrompt,
    double temperature = 0.2,
  }) async {
    final apiKey = settings.apiKey.trim();
    if (apiKey.isEmpty) {
      throw const AiClientException('请先在设置中填写 API Key');
    }
    final model = settings.model.trim();
    if (model.isEmpty) {
      throw const AiClientException('请先在设置中填写模型名称');
    }
    final uri = _buildChatCompletionsUri(settings.baseUrl);
    final timeout = Duration(
      seconds: settings.timeoutSeconds > 0 ? settings.timeoutSeconds : 60,
    );

    final payload = jsonEncode({
      'model': model,
      'temperature': temperature,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': userPrompt},
      ],
    });

    final http.Response response;
    try {
      response = await _httpClient
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json; charset=utf-8',
              'Authorization': 'Bearer $apiKey',
            },
            body: payload,
          )
          .timeout(timeout);
    } on TimeoutException {
      throw AiClientException(
        'AI 请求超时（${timeout.inSeconds} 秒），请稍后重试或调大超时时间',
        isRetryable: true,
      );
    } on http.ClientException catch (e) {
      throw AiClientException(
        '网络请求失败：${e.message}',
        isRetryable: true,
      );
    }

    final bodyText = utf8.decode(response.bodyBytes, allowMalformed: true);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AiClientException(
        _formatHttpErrorMessage(response.statusCode, bodyText),
        statusCode: response.statusCode,
        isRetryable: response.statusCode == 429 || response.statusCode >= 500,
      );
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(bodyText);
    } on FormatException {
      throw const AiClientException('AI 响应格式异常，无法解析 JSON');
    }

    final content = _extractAssistantContent(decoded);
    if (content == null || content.trim().isEmpty) {
      throw const AiClientException('AI 返回内容为空');
    }
    return content;
  }

  /// Sends a chat completion request and parses the response as JSON,
  /// automatically stripping markdown code fences and trailing commas.
  ///
  /// Retries once with an explicit JSON-only correction reminder if the first
  /// response cannot be parsed as JSON. HTTP and network errors propagate
  /// immediately without triggering a format retry.
  Future<dynamic> chatJson({
    required AppSettings settings,
    required String systemPrompt,
    required String userPrompt,
    double temperature = 0.2,
  }) async {
    final firstReply = await chatCompletion(
      settings: settings,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      temperature: temperature,
    );
    try {
      return _parseRelaxedJson(firstReply);
    } on FormatException {
      final retryReply = await chatCompletion(
        settings: settings,
        systemPrompt: systemPrompt,
        userPrompt: '$userPrompt\n\n$_jsonRetryReminder',
        temperature: temperature,
      );
      try {
        return _parseRelaxedJson(retryReply);
      } on FormatException {
        throw const AiClientException(
          'AI 连续两次未返回合法 JSON，请稍后重试',
          isRetryable: false,
        );
      }
    }
  }

  /// Performs a minimal connectivity probe against the configured endpoint.
  Future<({bool ok, String message, int latencyMs})> testConnection(
    AppSettings settings,
  ) async {
    if (settings.apiKey.trim().isEmpty) {
      return (ok: false, message: '请先填写 API Key', latencyMs: 0);
    }
    if (settings.baseUrl.trim().isEmpty) {
      return (ok: false, message: '请先填写接口 Base URL', latencyMs: 0);
    }
    if (settings.model.trim().isEmpty) {
      return (ok: false, message: '请先填写模型名称', latencyMs: 0);
    }

    final stopwatch = Stopwatch()..start();
    try {
      await chatCompletion(
        settings: settings,
        systemPrompt: '你是一个连通性测试助手。',
        userPrompt: '请仅回复 OK',
        temperature: 0.0,
      );
      stopwatch.stop();
      final elapsed = stopwatch.elapsedMilliseconds;
      return (
        ok: true,
        message: '连接成功（${settings.model.trim()}，${elapsed}ms）',
        latencyMs: elapsed,
      );
    } on AiClientException catch (e) {
      stopwatch.stop();
      return (
        ok: false,
        message: e.message,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } catch (e) {
      stopwatch.stop();
      return (
        ok: false,
        message: '连接失败：$e',
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    }
  }

  Uri _buildChatCompletionsUri(String rawBaseUrl) {
    var normalized = rawBaseUrl.trim();
    if (normalized.isEmpty) {
      throw const AiClientException('请先在设置中填写接口 Base URL');
    }
    while (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    final endpoint = normalized.endsWith('/chat/completions')
        ? normalized
        : '$normalized/chat/completions';
    final uri = Uri.tryParse(endpoint);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw AiClientException('接口地址格式无效：$rawBaseUrl');
    }
    return uri;
  }

  String _formatHttpErrorMessage(int statusCode, String bodyText) {
    final detail = _extractServerErrorMessage(bodyText);
    final suffix = detail.isEmpty ? '' : '：$detail';
    if (statusCode == 401) {
      return 'API Key 无效或已过期（HTTP 401）$suffix';
    }
    if (statusCode == 403) {
      return '没有权限访问该接口或模型（HTTP 403）$suffix';
    }
    if (statusCode == 404) {
      return '接口地址或模型不存在（HTTP 404）$suffix';
    }
    if (statusCode == 429) {
      return '请求过于频繁或额度不足（HTTP 429）$suffix';
    }
    if (statusCode >= 500) {
      return 'AI 服务暂时不可用（HTTP $statusCode）$suffix';
    }
    return 'AI 接口请求失败（HTTP $statusCode）$suffix';
  }

  String _extractServerErrorMessage(String bodyText) {
    final trimmed = bodyText.trim();
    if (trimmed.isEmpty) return '';
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final error = decoded['error'];
        if (error is Map<String, dynamic>) {
          final msg = error['message']?.toString().trim() ?? '';
          if (msg.isNotEmpty) return msg;
        } else if (error is String && error.trim().isNotEmpty) {
          return error.trim();
        }
        final topMsg = decoded['message']?.toString().trim() ?? '';
        if (topMsg.isNotEmpty) return topMsg;
      }
    } on FormatException {
      // Fall through to plain-text snippet.
    }
    return trimmed.length > 160 ? '${trimmed.substring(0, 160)}…' : trimmed;
  }

  String? _extractAssistantContent(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) return null;
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return null;
    final first = choices.first;
    if (first is! Map<String, dynamic>) return null;
    final message = first['message'];
    if (message is! Map<String, dynamic>) return null;
    final content = message['content'];
    if (content is String) return content;
    if (content is List) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is Map && part['text'] != null) {
          buffer.write(part['text'].toString());
        } else if (part is String) {
          buffer.write(part);
        }
      }
      return buffer.toString();
    }
    return null;
  }

  dynamic _parseRelaxedJson(String raw) {
    final cleaned = raw.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
    if (cleaned.isEmpty) {
      throw const FormatException('Empty AI response');
    }

    final direct = _tryDecodeWithRepair(cleaned);
    if (direct.ok) return direct.value;

    final fencePattern = RegExp(r'```(?:json|JSON)?\s*([\s\S]*?)```');
    for (final match in fencePattern.allMatches(cleaned)) {
      final block = (match.group(1) ?? '').trim();
      if (block.isEmpty) continue;
      final attempt = _tryDecodeWithRepair(block);
      if (attempt.ok) return attempt.value;
    }

    for (final candidate in _extractBalancedJsonCandidates(cleaned)) {
      final attempt = _tryDecodeWithRepair(candidate);
      if (attempt.ok) return attempt.value;
    }

    throw const FormatException('Unable to parse JSON from AI response');
  }

  ({bool ok, dynamic value}) _tryDecodeWithRepair(String input) {
    try {
      return (ok: true, value: jsonDecode(input));
    } on FormatException {
      final repaired = _stripTrailingCommas(input);
      if (repaired == input) return (ok: false, value: null);
      try {
        return (ok: true, value: jsonDecode(repaired));
      } on FormatException {
        return (ok: false, value: null);
      }
    }
  }

  /// Removes commas immediately preceding `}` or `]` outside JSON string
  /// literals so embedded punctuation inside Chinese/English text stays intact.
  String _stripTrailingCommas(String input) {
    final out = StringBuffer();
    var inString = false;
    var escaped = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (inString) {
        out.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }

      if (ch == '"') {
        inString = true;
        out.write(ch);
        continue;
      }

      if (ch == ',') {
        var lookahead = i + 1;
        while (lookahead < input.length &&
            _isJsonWhitespace(input.codeUnitAt(lookahead))) {
          lookahead++;
        }
        if (lookahead < input.length &&
            (input[lookahead] == '}' || input[lookahead] == ']')) {
          continue;
        }
      }

      out.write(ch);
    }

    return out.toString();
  }

  Iterable<String> _extractBalancedJsonCandidates(String input) sync* {
    for (var start = 0; start < input.length; start++) {
      final open = input[start];
      if (open != '{' && open != '[') continue;
      final end = _findMatchingClose(input, start);
      if (end != -1) {
        yield input.substring(start, end + 1);
        start = end;
      }
    }
  }

  int _findMatchingClose(String input, int start) {
    final stack = <String>[];
    var inString = false;
    var escaped = false;

    for (var i = start; i < input.length; i++) {
      final ch = input[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }

      if (ch == '"') {
        inString = true;
      } else if (ch == '{') {
        stack.add('}');
      } else if (ch == '[') {
        stack.add(']');
      } else if (ch == '}' || ch == ']') {
        if (stack.isEmpty || stack.last != ch) return -1;
        stack.removeLast();
        if (stack.isEmpty) return i;
      }
    }
    return -1;
  }

  bool _isJsonWhitespace(int codeUnit) {
    return codeUnit == 0x20 ||
        codeUnit == 0x09 ||
        codeUnit == 0x0A ||
        codeUnit == 0x0D;
  }
}
