import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:charset/charset.dart';
import 'package:csv/csv.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../models/import_job.dart';
import '../models/question.dart';
import 'local_question_parser.dart';

/// Thrown when a PDF appears to be scanned / image-only with near-zero
/// extractable text density.
class ScannedPdfNotSupportedException implements Exception {
  const ScannedPdfNotSupportedException({
    this.message = '检测到该 PDF 为扫描版或几乎无可选中文字，暂不支持 OCR/图片识别，请导入文字版 PDF、Word 或 TXT 文档。',
    this.pageCount = 0,
    this.nonWhitespaceChars = 0,
  });

  final String message;
  final int pageCount;
  final int nonWhitespaceChars;

  @override
  String toString() => message;
}

/// Platform bridge abstraction for extracting text-layer content from PDF files.
abstract class PdfTextBridge {
  Future<({String text, int pageCount})> extractText(String path);
}

/// Default [PdfTextBridge] implementation delegating to the Android
/// `politics_quiz/pdf` method channel.
class MethodChannelPdfTextBridge implements PdfTextBridge {
  const MethodChannelPdfTextBridge();

  static const MethodChannel _channel = MethodChannel('politics_quiz/pdf');

  @override
  Future<({String text, int pageCount})> extractText(String path) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'extractText',
      {'path': path},
    );
    if (result == null) {
      return (text: '', pageCount: 0);
    }
    return (
      text: (result['text'] as String?) ?? '',
      pageCount: (result['pageCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Extracts plain text and structured MCQ rows from `.txt`, `.md`, `.docx`,
/// text-layer `.pdf`, `.csv`, and `.json` sources.
class TextExtractor {
  TextExtractor({PdfTextBridge? pdfBridge})
      : _pdfBridge = pdfBridge ?? const MethodChannelPdfTextBridge();

  static const int _minCharsPerPdfPage = 20;
  static const Uuid _uuid = Uuid();

  final PdfTextBridge _pdfBridge;

  /// Extracts text from in-memory bytes for `.txt`, `.md`, `.docx`, `.csv`,
  /// and `.json` files.
  Future<String> extractFromBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    final ext = p.extension(fileName).toLowerCase();
    switch (ext) {
      case '.docx':
        return _extractDocxText(bytes);
      case '.pdf':
        throw UnsupportedError('请使用文件路径导入 PDF 文档，以便检测页数与文字密度。');
      case '.doc':
        throw UnsupportedError('暂不支持旧版 .doc 格式，请先另存为 .docx、.pdf 或 .txt 后再导入。');
      default:
        return _decodeTextBytes(bytes);
    }
  }

  /// Extracts text from a local file path, adding text-density validation for
  /// `.pdf` files.
  Future<String> extractFromFilePath(String path) async {
    final ext = p.extension(path).toLowerCase();
    if (ext == '.pdf') {
      final result = await _pdfBridge.extractText(path);
      final nonWhitespaceChars =
          result.text.replaceAll(RegExp(r'\s+'), '').length;
      if (result.pageCount > 0 &&
          nonWhitespaceChars / result.pageCount < _minCharsPerPdfPage) {
        throw ScannedPdfNotSupportedException(
          pageCount: result.pageCount,
          nonWhitespaceChars: nonWhitespaceChars,
        );
      }
      return result.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    }

    final bytes = await File(path).readAsBytes();
    return extractFromBytes(fileName: p.basename(path), bytes: bytes);
  }

  /// Attempts direct structured parsing for `.csv` and `.json` banks with
  /// flexible Chinese/English column and field names. Returns `null` when the
  /// file is not a recognized structured format.
  List<ParsedCandidateQuestion>? tryExtractStructuredRows({
    required String fileName,
    required Uint8List bytes,
  }) {
    final ext = p.extension(fileName).toLowerCase();
    switch (ext) {
      case '.csv':
        return _parseCsvRows(bytes);
      case '.json':
        return _parseJsonRows(bytes);
      default:
        return null;
    }
  }

  String _decodeTextBytes(Uint8List bytes) {
    if (bytes.isEmpty) return '';

    final effectiveBytes = _stripUtf8Bom(bytes);
    String decoded;
    try {
      decoded = utf8.decode(effectiveBytes, allowMalformed: false);
    } on FormatException {
      try {
        decoded = gbk.decode(effectiveBytes);
      } on FormatException {
        decoded = const GbkCodec(allowMalformed: true).decode(effectiveBytes);
      }
    }

    return decoded
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
  }

  Uint8List _stripUtf8Bom(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return Uint8List.sublistView(bytes, 3);
    }
    return bytes;
  }

  String _extractDocxText(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? documentEntry;
    for (final file in archive.files) {
      final normalizedName = file.name.replaceAll('\\', '/').toLowerCase();
      if (normalizedName == 'word/document.xml') {
        documentEntry = file;
        break;
      }
    }
    if (documentEntry == null) {
      throw const FormatException('Word 文档解析失败：未找到 word/document.xml 正文文件。');
    }

    final xmlBytes = documentEntry.readBytes();
    if (xmlBytes == null || xmlBytes.isEmpty) {
      throw const FormatException('Word 文档解析失败：正文内容为空。');
    }

    final document = XmlDocument.parse(_decodeTextBytes(xmlBytes));
    final paragraphs = <String>[];
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.localName == 'p') {
        final buffer = StringBuffer();
        _collectParagraphText(element, buffer);
        final text = buffer.toString();
        if (text.trim().isNotEmpty) {
          paragraphs.add(text.trimRight());
        }
      }
    }
    return paragraphs.join('\n');
  }

  void _collectParagraphText(XmlElement node, StringBuffer buffer) {
    for (final child in node.children.whereType<XmlElement>()) {
      switch (child.localName) {
        case 'p':
          // Avoid double-counting nested paragraphs (e.g. inside text boxes).
          continue;
        case 't':
          buffer.write(child.innerText);
        case 'tab':
          buffer.write('\t');
        case 'br':
        case 'cr':
          buffer.write('\n');
        default:
          _collectParagraphText(child, buffer);
      }
    }
  }

  List<ParsedCandidateQuestion>? _parseCsvRows(Uint8List bytes) {
    final text = _decodeTextBytes(bytes);
    if (text.trim().isEmpty) return null;

    final List<List<dynamic>> rows;
    try {
      rows = const CsvDecoder(
        skipEmptyLinesGreedy: true,
        dynamicTyping: false,
      ).convert(text);
    } on FormatException {
      return null;
    }

    if (rows.length < 2) return null;

    final headers = rows.first.map((cell) => _normalizeKey(cell.toString())).toList();
    final stemIdx = _findHeaderIndex(headers, _stemAliases);
    if (stemIdx == null) return null;

    final typeIdx = _findHeaderIndex(headers, _typeAliases);
    final answerIdx = _findHeaderIndex(headers, _answerAliases);
    final explanationIdx = _findHeaderIndex(headers, _explanationAliases);
    final moduleIdx = _findHeaderIndex(headers, _moduleAliases);
    final kpIdx = _findHeaderIndex(headers, _knowledgePointAliases);
    final optionsColIdx = _findHeaderIndex(headers, _optionsAliases);

    final optionColIndices = <String, int>{};
    for (var code = 0x41; code <= 0x48; code++) {
      final key = String.fromCharCode(code);
      final lower = key.toLowerCase();
      final idx = _findHeaderIndex(headers, {
        lower,
        '选项$lower',
        'option$lower',
        'opt$lower',
        '$lower选项',
        'choice$lower',
      });
      if (idx != null) {
        optionColIndices[key] = idx;
      }
    }

    String cellAt(List<dynamic> row, int? index) {
      if (index == null || index < 0 || index >= row.length) return '';
      return row[index]?.toString().trim() ?? '';
    }

    final candidates = <ParsedCandidateQuestion>[];
    for (var i = 1; i < rows.length; i++) {
      final row = rows[i];
      final stem = cellAt(row, stemIdx);
      if (stem.isEmpty) continue;

      final options = <QuestionOption>[];
      for (final entry in optionColIndices.entries) {
        final optionText = cellAt(row, entry.value);
        if (optionText.isNotEmpty) {
          options.add(QuestionOption(key: entry.key, text: optionText));
        }
      }
      if (options.isEmpty && optionsColIdx != null) {
        options.addAll(_parseOptionsDynamic(cellAt(row, optionsColIdx)));
      }

      final rawAnswer = cellAt(row, answerIdx);
      final answers = parseLabeledAnswers(rawAnswer);
      final rawType = cellAt(row, typeIdx);
      final rawExplanation = cellAt(row, explanationIdx);
      final rawModule = cellAt(row, moduleIdx);
      final rawKps = cellAt(row, kpIdx);

      candidates.add(
        buildCandidateQuestion(
          localId: _uuid.v4(),
          stem: stem,
          options: options,
          answers: answers,
          explanation: rawExplanation,
          suggestedModuleName: rawModule,
          knowledgePoints: _parseKnowledgePointsDynamic(rawKps),
          typeHint: _parseTypeHint(rawType),
        ),
      );
    }

    return candidates.isEmpty ? null : candidates;
  }

  List<ParsedCandidateQuestion>? _parseJsonRows(Uint8List bytes) {
    final text = _decodeTextBytes(bytes);
    if (text.trim().isEmpty) return null;

    final dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return null;
    }

    final List<dynamic>? rawList;
    if (decoded is List) {
      rawList = decoded;
    } else if (decoded is Map && decoded['questions'] is List) {
      rawList = decoded['questions'] as List<dynamic>;
    } else {
      return null;
    }

    final candidates = <ParsedCandidateQuestion>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final normalizedMap = <String, dynamic>{};
      item.forEach((key, value) {
        normalizedMap[_normalizeKey(key.toString())] = value;
      });

      final stem = _firstNonEmptyString(normalizedMap, _stemAliases);
      if (stem.isEmpty) continue;

      final optionsRaw = _firstValue(normalizedMap, _optionsAliases);
      final options = <QuestionOption>[];
      if (optionsRaw != null) {
        options.addAll(_parseOptionsDynamic(optionsRaw));
      }
      if (options.isEmpty) {
        for (var code = 0x41; code <= 0x48; code++) {
          final key = String.fromCharCode(code);
          final lower = key.toLowerCase();
          final value = _firstNonEmptyString(normalizedMap, {
            lower,
            '选项$lower',
            'option$lower',
            'opt$lower',
            '$lower选项',
            'choice$lower',
          });
          if (value.isNotEmpty) {
            options.add(QuestionOption(key: key, text: value));
          }
        }
      }

      final answerRaw = _firstValue(normalizedMap, _answerAliases);
      final answers = _parseAnswersDynamic(answerRaw);
      final rawType = _firstNonEmptyString(normalizedMap, _typeAliases);
      final explanation =
          _firstNonEmptyString(normalizedMap, _explanationAliases);
      final moduleName = _firstNonEmptyString(normalizedMap, _moduleAliases);
      final kpsRaw = _firstValue(normalizedMap, _knowledgePointAliases);

      candidates.add(
        buildCandidateQuestion(
          localId: _uuid.v4(),
          stem: stem,
          options: options,
          answers: answers,
          explanation: explanation,
          suggestedModuleName: moduleName,
          knowledgePoints: _parseKnowledgePointsDynamic(kpsRaw),
          typeHint: _parseTypeHint(rawType),
        ),
      );
    }

    return candidates.isEmpty ? null : candidates;
  }

  List<QuestionOption> _parseOptionsDynamic(dynamic raw) {
    if (raw == null) return const [];

    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return const [];
      if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
        try {
          return _parseOptionsDynamic(jsonDecode(trimmed));
        } on FormatException {
          // Fall through to plain-text splitting.
        }
      }
      final marker = RegExp(r'(?:^|[\s\u3000;；|]+)([A-HＡ-Ｈ])\s*[.．、)）:：]\s*');
      final matches = marker.allMatches(trimmed).toList();
      if (matches.isEmpty) return const [];
      final options = <QuestionOption>[];
      for (var i = 0; i < matches.length; i++) {
        final m = matches[i];
        final key = normalizeOptionKey(m.group(1)!);
        if (key.isEmpty) continue;
        final end = i + 1 < matches.length ? matches[i + 1].start : trimmed.length;
        final text = trimmed.substring(m.end, end).trim();
        options.add(QuestionOption(key: key, text: text));
      }
      return options;
    }

    if (raw is Map) {
      final options = <QuestionOption>[];
      raw.forEach((key, value) {
        final normalizedKey = normalizeOptionKey(key.toString());
        final text = value?.toString().trim() ?? '';
        if (normalizedKey.isNotEmpty && text.isNotEmpty) {
          options.add(QuestionOption(key: normalizedKey, text: text));
        }
      });
      options.sort((a, b) => a.key.compareTo(b.key));
      return options;
    }

    if (raw is List) {
      final options = <QuestionOption>[];
      for (var i = 0; i < raw.length; i++) {
        final entry = raw[i];
        if (entry is Map) {
          final keyRaw = (entry['key'] ??
                  entry['label'] ??
                  entry['option'] ??
                  entry['id'] ??
                  '')
              .toString();
          final text = (entry['text'] ??
                  entry['value'] ??
                  entry['content'] ??
                  entry['labelText'] ??
                  '')
              .toString()
              .trim();
          var key = normalizeOptionKey(keyRaw);
          if (key.isEmpty && i < 8) {
            key = String.fromCharCode(0x41 + i);
          }
          if (key.isNotEmpty && text.isNotEmpty) {
            options.add(QuestionOption(key: key, text: text));
          }
        } else if (entry is String) {
          final trimmed = entry.trim();
          if (trimmed.isEmpty) continue;
          final leadingMatch =
              RegExp(r'^([A-HＡ-Ｈ])\s*[.．、)）:：]\s*(.*)$').firstMatch(trimmed);
          if (leadingMatch != null) {
            final key = normalizeOptionKey(leadingMatch.group(1)!);
            final text = leadingMatch.group(2)!.trim();
            if (key.isNotEmpty && text.isNotEmpty) {
              options.add(QuestionOption(key: key, text: text));
              continue;
            }
          }
          if (i < 8) {
            options.add(
              QuestionOption(key: String.fromCharCode(0x41 + i), text: trimmed),
            );
          }
        }
      }
      return options;
    }

    return const [];
  }

  List<String> _parseAnswersDynamic(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      final keys = <String>{};
      for (final item in raw) {
        keys.addAll(parseLabeledAnswers(item.toString()));
      }
      final sorted = keys.toList()..sort();
      return sorted;
    }
    return parseLabeledAnswers(raw.toString());
  }

  List<String> _parseKnowledgePointsDynamic(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return const [];
    return text
        .split(RegExp(r'[,，;；、/|]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  QuestionType? _parseTypeHint(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    if (normalized.contains('多') ||
        normalized.contains('multi') ||
        normalized.contains('不定项')) {
      return QuestionType.multiple;
    }
    if (normalized.contains('单') || normalized.contains('single')) {
      return QuestionType.single;
    }
    return null;
  }

  String _normalizeKey(String raw) {
    return normalizeFullWidthAscii(raw)
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s_\-]+'), '');
  }

  int? _findHeaderIndex(List<String> headers, Set<String> aliases) {
    for (var i = 0; i < headers.length; i++) {
      if (aliases.contains(headers[i])) return i;
    }
    return null;
  }

  dynamic _firstValue(Map<String, dynamic> map, Set<String> aliases) {
    for (final alias in aliases) {
      if (map.containsKey(alias) && map[alias] != null) {
        return map[alias];
      }
    }
    return null;
  }

  String _firstNonEmptyString(Map<String, dynamic> map, Set<String> aliases) {
    final value = _firstValue(map, aliases);
    if (value == null) return '';
    return value.toString().trim();
  }

  static const Set<String> _stemAliases = {
    '题干',
    '题目',
    '问题',
    'stem',
    'question',
    'title',
    'content',
  };

  static const Set<String> _typeAliases = {
    '题型',
    '类型',
    'type',
    'questiontype',
  };

  static const Set<String> _optionsAliases = {
    '选项',
    'options',
  };

  static const Set<String> _answerAliases = {
    '正确答案',
    '参考答案',
    '标准答案',
    '答案',
    'correctanswers',
    'correctanswer',
    'answers',
    'answer',
    'ans',
  };

  static const Set<String> _explanationAliases = {
    '答案解析',
    '解析',
    '详解',
    '说明',
    'explanation',
    'analysis',
    'rationale',
  };

  static const Set<String> _moduleAliases = {
    '模块',
    '所属模块',
    '分类',
    '章节',
    '科目',
    'module',
    'modulename',
    'suggestedmodulename',
    'category',
    'chapter',
    'subject',
  };

  static const Set<String> _knowledgePointAliases = {
    '知识点',
    '考点',
    '标签',
    'knowledgepoints',
    'knowledgepoint',
    'tags',
    'tag',
  };
}
