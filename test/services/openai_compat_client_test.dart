import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:politics_quiz_app/models/app_settings.dart';
import 'package:politics_quiz_app/services/openai_compat_client.dart';

AppSettings _makeSettings({
  String baseUrl = 'https://api.deepseek.com/v1',
  String apiKey = 'sk-test-key',
  String model = 'deepseek-chat',
  int timeoutSeconds = 30,
}) {
  return AppSettings.defaults().copyWith(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    timeoutSeconds: timeoutSeconds,
  );
}

http.Response _jsonChatResponse(String content, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(
      jsonEncode({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': content,
            },
          },
        ],
      }),
    ),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  group('OpenAiCompatClient', () {
    test('normalizes trailing slash on baseUrl and sends Bearer token',
        () async {
      Uri? capturedUri;
      String? capturedAuth;
      Map<String, dynamic>? capturedBody;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedAuth = request.headers['authorization'] ??
            request.headers['Authorization'];
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return _jsonChatResponse('你好，连通成功');
      });

      final client = OpenAiCompatClient(httpClient: mockClient);
      final reply = await client.chatCompletion(
        settings: _makeSettings(
          baseUrl: 'https://api.deepseek.com/v1///',
          apiKey: '  sk-my-secret  ',
          model: 'deepseek-chat',
        ),
        systemPrompt: '系统提示',
        userPrompt: '用户提示',
        temperature: 0.3,
      );

      expect(reply, '你好，连通成功');
      expect(
        capturedUri.toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(capturedAuth, 'Bearer sk-my-secret');
      expect(capturedBody?['model'], 'deepseek-chat');
      expect(capturedBody?['temperature'], 0.3);
      expect(capturedBody?['messages'], [
        {'role': 'system', 'content': '系统提示'},
        {'role': 'user', 'content': '用户提示'},
      ]);
    });

    test('strips json markdown fences and repairs trailing commas cleanly',
        () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        return _jsonChatResponse('''
以下是整理后的结果：
```json
{
  "items": [
    {
      "localId": "q1",
      "text": "选项示例：a, ] b, } 不应被误删",
      "knowledgePoints": ["实践与认识",],
    },
  ],
}
```
希望能帮到你。
''');
      });

      final client = OpenAiCompatClient(httpClient: mockClient);
      final parsed = await client.chatJson(
        settings: _makeSettings(),
        systemPrompt: '返回JSON',
        userPrompt: '整理题目',
      );

      expect(callCount, 1);
      expect(parsed, isA<Map<String, dynamic>>());
      final items = (parsed as Map<String, dynamic>)['items'] as List<dynamic>;
      expect(items, hasLength(1));
      final first = items.first as Map<String, dynamic>;
      expect(first['localId'], 'q1');
      expect(first['text'], '选项示例：a, ] b, } 不应被误删');
      expect(first['knowledgePoints'], ['实践与认识']);
    });

    test('retries once when first response is non-JSON prose and succeeds',
        () async {
      var callCount = 0;
      final sentBodies = <Map<String, dynamic>>[];

      final mockClient = MockClient((request) async {
        callCount++;
        sentBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        if (callCount == 1) {
          return _jsonChatResponse('抱歉，我先用自然语言说明一下，没有输出 JSON。');
        }
        return _jsonChatResponse('{"ok": true, "items": [{"localId": "q1"}]}');
      });

      final client = OpenAiCompatClient(httpClient: mockClient);
      final parsed = await client.chatJson(
        settings: _makeSettings(),
        systemPrompt: '系统提示',
        userPrompt: '请输出 JSON',
      );

      expect(callCount, 2);
      expect((parsed as Map<String, dynamic>)['ok'], isTrue);
      final secondMessages =
          sentBodies[1]['messages'] as List<dynamic>;
      final secondUserPrompt =
          (secondMessages[1] as Map<String, dynamic>)['content'] as String;
      expect(secondUserPrompt, contains('JSON'));
    });

    test('throws AiClientException after two invalid JSON responses', () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        return _jsonChatResponse('完全不是 JSON 的响应 $callCount');
      });

      final client = OpenAiCompatClient(httpClient: mockClient);
      await expectLater(
        client.chatJson(
          settings: _makeSettings(),
          systemPrompt: 'sys',
          userPrompt: 'usr',
        ),
        throwsA(isA<AiClientException>()),
      );
      expect(callCount, 2);
    });

    test('testConnection surfaces clear Chinese diagnostics for missing key and 401',
        () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'error': {'message': 'Invalid API key provided'},
            }),
          ),
          401,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final client = OpenAiCompatClient(httpClient: mockClient);

      final missingKeyResult = await client.testConnection(
        _makeSettings(apiKey: '   '),
      );
      expect(missingKeyResult.ok, isFalse);
      expect(missingKeyResult.message, contains('API Key'));
      expect(callCount, 0);

      final unauthorizedResult = await client.testConnection(_makeSettings());
      expect(unauthorizedResult.ok, isFalse);
      expect(unauthorizedResult.message, contains('401'));
      expect(unauthorizedResult.message, contains('API Key'));
      expect(callCount, 1);
      expect(unauthorizedResult.latencyMs, greaterThanOrEqualTo(0));
    });

    test('testConnection returns ok true on valid completion', () async {
      final mockClient = MockClient((request) async {
        return _jsonChatResponse('OK');
      });

      final client = OpenAiCompatClient(httpClient: mockClient);
      final result = await client.testConnection(_makeSettings());

      expect(result.ok, isTrue);
      expect(result.message, contains('连接成功'));
      expect(result.latencyMs, greaterThanOrEqualTo(0));
    });

    test('chatCompletion rejects malformed HTTP errors with statusCode',
        () async {
      final mockClient = MockClient((request) async {
        return http.Response('Internal Server Error', 500);
      });

      final client = OpenAiCompatClient(httpClient: mockClient);
      await expectLater(
        client.chatCompletion(
          settings: _makeSettings(),
          systemPrompt: 'sys',
          userPrompt: 'usr',
        ),
        throwsA(
          isA<AiClientException>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.message, 'message', contains('500')),
        ),
      );
    });
  });
}
