import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:charset/charset.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/text_extractor.dart';

class _FakePdfTextBridge implements PdfTextBridge {
  _FakePdfTextBridge({required this.text, required this.pageCount});

  final String text;
  final int pageCount;

  @override
  Future<({String text, int pageCount})> extractText(String path) async {
    return (text: text, pageCount: pageCount);
  }
}

Uint8List _buildDocxBytes(List<String> paragraphs, {bool withTabAndBreak = false}) {
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    ..write('<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">')
    ..write('<w:body>');
  for (final paragraph in paragraphs) {
    buffer.write('<w:p><w:r><w:t>');
    buffer.write(
      paragraph
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;'),
    );
    buffer.write('</w:t></w:r></w:p>');
  }
  if (withTabAndBreak) {
    buffer.write(
      '<w:p><w:r><w:t>A. 选项甲</w:t><w:tab/><w:t>B. 选项乙</w:t><w:br/><w:t>C. 选项丙</w:t></w:r></w:p>',
    );
  }
  buffer.write('</w:body></w:document>');

  final archive = Archive()
    ..addFile(ArchiveFile.string('word/document.xml', buffer.toString()))
    ..addFile(ArchiveFile.string('[Content_Types].xml', '<Types/>'));

  return ZipEncoder().encodeBytes(archive);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TextExtractor text decoding', () {
    test('decodes UTF-8 and UTF-8 BOM .txt and .md cleanly', () async {
      final extractor = TextExtractor();
      const content = '1. 中国特色社会主义最本质的特征是（ ）。\nA. 中国共产党领导';
      final utf8Bytes = Uint8List.fromList(utf8.encode(content));
      final bomBytes = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8Bytes]);

      expect(
        await extractor.extractFromBytes(fileName: 'bank.txt', bytes: utf8Bytes),
        content,
      );
      expect(
        await extractor.extractFromBytes(fileName: 'notes.md', bytes: bomBytes),
        content,
      );
    });

    test('decodes GBK-encoded .txt bytes losslessly', () async {
      final extractor = TextExtractor();
      const content =
          '一、单项选择题\n1. 辩证唯物主义认为，物质的唯一特性是（ ）。\nA. 客观实在性\nB. 可知性\nC. 运动性\nD. 规律性\n【答案】A';
      final gbkBytes = Uint8List.fromList(gbk.encode(content));

      final decoded = await extractor.extractFromBytes(
        fileName: 'gbk_bank.txt',
        bytes: gbkBytes,
      );
      expect(decoded, content);
    });

    test('normalizes CRLF line endings to LF', () async {
      final extractor = TextExtractor();
      final bytes = Uint8List.fromList(utf8.encode('第一行\r\n第二行\r第三行'));
      expect(
        await extractor.extractFromBytes(fileName: 'win.txt', bytes: bytes),
        '第一行\n第二行\n第三行',
      );
    });
  });

  group('TextExtractor docx extraction', () {
    test('extracts paragraph-separated Chinese text from in-memory .docx ZIP',
        () async {
      final extractor = TextExtractor();
      final docxBytes = _buildDocxBytes(
        [
          '一、单项选择题',
          '1. 实践是检验真理的唯一标准，是因为（ ）。',
          '【答案】B',
        ],
        withTabAndBreak: true,
      );

      final text = await extractor.extractFromBytes(
        fileName: 'politics.docx',
        bytes: docxBytes,
      );
      expect(
        text,
        '一、单项选择题\n1. 实践是检验真理的唯一标准，是因为（ ）。\n【答案】B\nA. 选项甲\tB. 选项乙\nC. 选项丙',
      );
    });
  });

  group('TextExtractor PDF extraction', () {
    test('throws ScannedPdfNotSupportedException for low text density PDF',
        () async {
      final extractor = TextExtractor(
        pdfBridge: _FakePdfTextBridge(
          text: '一二三四五六七八九十十一${' ' * 300}\n\t',
          pageCount: 5,
        ),
      );

      await expectLater(
        () => extractor.extractFromFilePath('/tmp/scanned.pdf'),
        throwsA(
          isA<ScannedPdfNotSupportedException>().having(
            (e) => e.toString(),
            'message',
            contains('扫描'),
          ),
        ),
      );
    });

    test('returns extracted text for valid text-layer PDF', () async {
      final validText =
          '1. 马克思主义哲学的直接理论来源是德国古典哲学。A. 黑格尔辩证法 B. 费尔巴哈唯物主义 C. 英国古典政治经济学 D. 法国空想社会主义 答案：AB';
      final extractor = TextExtractor(
        pdfBridge: _FakePdfTextBridge(text: validText, pageCount: 2),
      );

      final result = await extractor.extractFromFilePath('/tmp/valid.pdf');
      expect(result, validText);
    });

    test('extractFromFilePath reads non-PDF files from disk with GBK fallback',
        () async {
      final dir = await Directory.systemTemp.createTemp('politics_ext_test_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File(p.join(dir.path, 'sample.txt'));
      const content = '1. 矛盾的同一性和斗争性是矛盾的两个基本属性。';
      await file.writeAsBytes(gbk.encode(content));

      final extractor = TextExtractor();
      expect(await extractor.extractFromFilePath(file.path), content);
    });

    test('MethodChannelPdfTextBridge calls politics_quiz/pdf channel', () async {
      const channel = MethodChannel('politics_quiz/pdf');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      MethodCall? captured;
      messenger.setMockMethodCallHandler(channel, (call) async {
        captured = call;
        return {'text': '正文内容', 'pageCount': 1};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const bridge = MethodChannelPdfTextBridge();
      final result = await bridge.extractText('/data/test.pdf');
      expect(captured?.method, 'extractText');
      expect(captured?.arguments, {'path': '/data/test.pdf'});
      expect(result.text, '正文内容');
      expect(result.pageCount, 1);
    });
  });

  group('TextExtractor structured CSV/JSON rows', () {
    test('parses Chinese header CSV including GBK encoding and full-width keys',
        () {
      final extractor = TextExtractor();
      const csvText = '题型,题干,选项Ａ,选项Ｂ,选项Ｃ,选项Ｄ,答案,解析,模块,知识点\n'
          '单选,马克思主义中国化的第一次历史性飞跃是（ ）,毛泽东思想,邓小平理论,三个代表,科学发展观,ａ,遵义会议后逐步形成,毛中特,马克思主义中国化\n'
          '多选,新发展理念包括（ ）,创新,协调,绿色,共享,ＤＢ,新发展理念包含创新协调绿色开放共享,习思想,新发展理念;高质量发展\n';
      final bytes = Uint8List.fromList(gbk.encode(csvText));

      final rows = extractor.tryExtractStructuredRows(
        fileName: 'bank.csv',
        bytes: bytes,
      );

      expect(rows, isNotNull);
      expect(rows, hasLength(2));

      expect(rows![0].type, QuestionType.single);
      expect(rows[0].options.map((o) => o.key).toList(), ['A', 'B', 'C', 'D']);
      expect(rows[0].correctAnswers, ['A']);
      expect(rows[0].answerSource, AnswerSource.provided);
      expect(rows[0].suggestedModuleName, '毛中特');
      expect(rows[0].knowledgePoints, ['马克思主义中国化']);

      expect(rows[1].type, QuestionType.multiple);
      expect(rows[1].correctAnswers, ['B', 'D']);
      expect(rows[1].knowledgePoints, ['新发展理念', '高质量发展']);
    });

    test('strips English answer labels in CSV before parsing answer letters',
        () {
      final extractor = TextExtractor();
      const csvText = 'stem,option_a,option_b,option_c,option_d,answer\n'
          '测试题干,甲,乙,丙,丁,answer: C\n'
          '多选题干,甲,乙,丙,丁,ans: ＤＢ\n';
      final bytes = Uint8List.fromList(utf8.encode(csvText));

      final rows = extractor.tryExtractStructuredRows(
        fileName: 'english.csv',
        bytes: bytes,
      );

      expect(rows, isNotNull);
      expect(rows, hasLength(2));
      expect(rows![0].correctAnswers, ['C']);
      expect(rows[0].type, QuestionType.single);
      expect(rows[1].correctAnswers, ['B', 'D']);
      expect(rows[1].type, QuestionType.multiple);
    });

    test('parses JSON array and wrapped questions object with full-width keys',
        () {
      final extractor = TextExtractor();
      final listJson = jsonEncode([
        {
          'stem': '人民民主专政的本质是（ ）。',
          'options': [
            {'key': 'Ａ', 'text': '人民当家作主'},
            {'key': 'Ｂ', 'text': '依法治国'},
          ],
          'answer': 'answer: Ａ',
          'explanation': '核心考点',
        }
      ]);

      final rowsFromList = extractor.tryExtractStructuredRows(
        fileName: 'list.json',
        bytes: Uint8List.fromList(utf8.encode(listJson)),
      );
      expect(rowsFromList, isNotNull);
      expect(rowsFromList, hasLength(1));
      expect(rowsFromList![0].options.map((o) => o.key).toList(), ['A', 'B']);
      expect(rowsFromList[0].correctAnswers, ['A']);
      expect(rowsFromList[0].explanation, '核心考点');

      final wrappedJson = jsonEncode({
        'questions': [
          {
            '题干': '坚持和发展中国特色社会主义的总任务包括（ ）。',
            '选项': {'Ａ': '实现社会主义现代化', 'Ｂ': '实现中华民族伟大复兴'},
            '参考答案': 'ＢＡ',
            '解析': '党的十九大报告明确指出',
            '知识点': ['总任务', '中华民族伟大复兴'],
          }
        ]
      });

      final rowsFromWrapped = extractor.tryExtractStructuredRows(
        fileName: 'wrapped.json',
        bytes: Uint8List.fromList(utf8.encode(wrappedJson)),
      );
      expect(rowsFromWrapped, isNotNull);
      expect(rowsFromWrapped, hasLength(1));
      expect(rowsFromWrapped![0].type, QuestionType.multiple);
      expect(rowsFromWrapped[0].options.map((o) => o.key).toList(), ['A', 'B']);
      expect(rowsFromWrapped[0].correctAnswers, ['A', 'B']);
      expect(rowsFromWrapped[0].knowledgePoints, ['总任务', '中华民族伟大复兴']);
    });

    test('returns null for unstructured extensions or invalid json', () {
      final extractor = TextExtractor();
      expect(
        extractor.tryExtractStructuredRows(
          fileName: 'notes.txt',
          bytes: Uint8List.fromList(utf8.encode('普通文本')),
        ),
        isNull,
      );
      expect(
        extractor.tryExtractStructuredRows(
          fileName: 'broken.json',
          bytes: Uint8List.fromList(utf8.encode('{not valid json')),
        ),
        isNull,
      );
    });
  });
}
