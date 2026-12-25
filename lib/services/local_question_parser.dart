import 'package:uuid/uuid.dart';

import '../models/import_job.dart';
import '../models/question.dart';

/// Result produced by [LocalQuestionParser.parse].
class LocalParseResult {
  const LocalParseResult({
    required this.questions,
    required this.confidence,
    required this.recommendAiDirectParse,
  });

  final List<ParsedCandidateQuestion> questions;
  final double confidence;
  final bool recommendAiDirectParse;
}

/// Converts full-width ASCII (`！`–`～`) to standard ASCII and leaves all
/// other characters unchanged.
String normalizeFullWidthAscii(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (rune == 0x3000) {
      buffer.write(' ');
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// Normalizes an option key (including full-width `Ａ-Ｈ`/`ａ-ｈ` and optional
/// trailing punctuation) into uppercase ASCII `A`–`H`, or `''` if invalid.
String normalizeOptionKey(String raw) {
  final normalized = normalizeFullWidthAscii(raw)
      .trim()
      .replaceAll(RegExp(r'^[（(\[【]+|[.．、)）:：\]】\s]+$'), '')
      .toUpperCase();
  if (normalized.length == 1) {
    final code = normalized.codeUnitAt(0);
    if (code >= 0x41 && code <= 0x48) {
      return normalized;
    }
  }
  return '';
}

final RegExp _answerLabelPrefixPattern = RegExp(
  r'^(?:【(?:参考|标准|正确)?答案】|\[(?:参考|标准|正确)?答案\]|'
  r'(?:参考|标准|正确)?答案\s*[:：=]?\s*|'
  r'(?:correct[_\s-]*answers?|answers?|ans)\s*[:：=]\s*|'
  r'(?:correct[_\s-]*answers?|answers?|ans)\s+)',
  caseSensitive: false,
);

/// Strips Chinese and English answer labels such as `【答案】`, `答案：`,
/// `answer:`, and `ans:` so [parseAnswerString] never extracts letters from
/// the label text itself.
String stripAnswerLabels(String raw) {
  var value = normalizeFullWidthAscii(raw).trim();
  while (value.isNotEmpty) {
    final match = _answerLabelPrefixPattern.firstMatch(value);
    if (match == null) break;
    value = value.substring(match.end).trimLeft();
  }
  // If the remaining text is solely a bare label word with no value, clear it.
  if (RegExp(r'^(?:correct[_\s-]*answers?|answers?|ans)$', caseSensitive: false)
      .hasMatch(value)) {
    return '';
  }
  return value;
}

/// Parses a raw answer cell/field after stripping Chinese/English answer labels.
List<String> parseLabeledAnswers(String raw) {
  final cleaned = stripAnswerLabels(raw);
  if (cleaned.isEmpty) return const [];
  return parseAnswerString(cleaned);
}

/// Builds a [ParsedCandidateQuestion] with normalized answers, inferred type,
/// `normalizedStem`, and `contentHash`.
ParsedCandidateQuestion buildCandidateQuestion({
  required String localId,
  required String stem,
  required List<QuestionOption> options,
  required List<String> answers,
  String explanation = '',
  String suggestedModuleName = '',
  List<String> knowledgePoints = const [],
  QuestionType? typeHint,
}) {
  final cleanStem = stem.trim();
  final normalizedAnswers = normalizeAnswers(answers);
  final inferredType = normalizedAnswers.length > 1
      ? QuestionType.multiple
      : (typeHint ?? QuestionType.single);
  final answerSource = normalizedAnswers.isNotEmpty
      ? AnswerSource.provided
      : AnswerSource.missing;

  return ParsedCandidateQuestion(
    localId: localId,
    type: inferredType,
    stem: cleanStem,
    options: options,
    correctAnswers: normalizedAnswers,
    explanation: explanation.trim(),
    moduleId: '',
    suggestedModuleName: suggestedModuleName.trim(),
    knowledgePoints: knowledgePoints
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toList(),
    answerSource: answerSource,
    aiEnriched: false,
    contentHash: computeContentHash(
      type: inferredType,
      stem: cleanStem,
      options: options,
    ),
    normalizedStem: normalizeStemForWarning(cleanStem),
  );
}

/// Rule-based pre-parser for Chinese Politics multiple-choice question banks.
class LocalQuestionParser {
  const LocalQuestionParser();

  static const Uuid _uuid = Uuid();

  static final RegExp _answerKeyHeaderPattern = RegExp(
    r'^\s*(?:#+\s*)?(?:[一二三四五六七八九十百千]+[、.．]\s*)?'
    r'(?:【|\[|\(|（)?'
    r'(?:参考答案及解析|参考答案与解析|参考答案|标准答案|答案与解析|答案解析|答案汇总)'
    r'(?:】|\]|\)|）)?\s*[:：]?\s*(.*)$',
  );

  static final RegExp _numberedQuestionStartPattern = RegExp(
    r'^\s*(?:'
    r'第\s*(\d{1,4})\s*(?:题\s*)?(?:[.、．)）:：](?![0-9])|\s+(?=[（(\[【\u4e00-\u9fff]))'
    r'|(\d{1,4})\s*(?:题\s*)?[.、．)）:：](?![0-9])'
    r'|(\d{1,3})\s+(?!(?:年|月|日|号|周年|届|大|世纪|年代))(?=[（(\[【\u4e00-\u9fff])'
    r'|[（(]\s*(\d{1,4})\s*[）)]'
    r')\s*',
  );

  static final RegExp _leadingTypeTagPattern = RegExp(
    r'^(?:【|\[|\(|（)\s*(?:单项?选择?题?|多项?选择?题?|不定项选择?题?)\s*(?:】|\]|\)|）)\s*',
  );

  static final RegExp _stemParenthesizedAnswerPattern = RegExp(
    r'[（(]\s*([A-HＡ-Ｈa-hａ-ｈ](?:[\s,，、/／]*[A-HＡ-Ｈa-hａ-ｈ])*)\s*[）)]',
  );

  static final RegExp _inlineOptionMarkerPattern = RegExp(
    r'(?:^|[\s\u3000]+)([A-HＡ-Ｈ])\s*[.．、)）:：]\s*',
  );

  static final RegExp _answerEntryPattern = RegExp(
    r'[（(]?(\d{1,4})[)）]?\s*(?:[.、．:：]|\s+(?=(?:answer|ans|答案|[A-HＡ-Ｈ])))?\s*'
    r'(?:(?:【(?:参考|标准|正确)?答案】|(?:参考|标准|正确)?答案|correct[_\s-]*answers?|answers?|ans)\s*[:：=]?\s*)?'
    r'([A-HＡ-Ｈa-hａ-ｈ](?:[\s,，、/／]*[A-HＡ-Ｈa-hａ-ｈ])*)'
    r'(?=$|[\s\u3000,，;；、。.．:：()（）\[\]【】/／\-—]|(?:【(?:答案)?解析】|\[(?:答案)?解析\]|(?:答案)?解析\s*[:：]))',
    caseSensitive: false,
  );

  static final RegExp _explanationPrefixPattern = RegExp(
    r'^(?:【(?:答案)?解析】|\[(?:答案)?解析\]|(?:答案)?解析\s*[:：]?|分析\s*[:：]?|详解\s*[:：]?|explanation\s*[:：])\s*(.*)$',
    caseSensitive: false,
  );

  static final RegExp _inlineMetadataTokenPattern = RegExp(
    r'(?:^|[\s\u3000]+)(?:'
    r'(?<ansTag>【(?:参考|标准|正确)?答案】|\[(?:参考|标准|正确)?答案\]|(?:参考|标准|正确)?答案\s*[:：]|(?:correct[_\s-]*answers?|answers?|ans)\s*[:：=])'
    r'|(?<expTag>【(?:答案)?解析】|\[(?:答案)?解析\]|(?:答案)?解析\s*[:：]|(?:分析|详解)\s*[:：]|explanation\s*[:：])'
    r'|(?<kpTag>【(?:知识点|考点)】|\[(?:知识点|考点)\]|(?:知识点|考点)\s*[:：])'
    r'|(?<typeTag>【题型】|\[题型\]|题型\s*[:：])'
    r')',
    caseSensitive: false,
  );

  /// Parses [rawText] locally into candidate MCQs with a confidence score and
  /// recommendation flag for falling back to direct AI parsing.
  LocalParseResult parse(String rawText) {
    final normalizedText = rawText
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');

    if (normalizedText.trim().isEmpty) {
      return const LocalParseResult(
        questions: [],
        confidence: 0.0,
        recommendAiDirectParse: true,
      );
    }

    final split = _splitAnswerKeySection(normalizedText);
    final answerKey = _parseAnswerKey(split.answerKeyText);
    final rawBlocks = _splitQuestionBlocks(split.bodyText);

    final questions = <ParsedCandidateQuestion>[];
    for (final block in rawBlocks) {
      final candidate = _parseBlock(block, answerKey);
      if (candidate != null) {
        questions.add(candidate);
      }
    }

    if (questions.isEmpty) {
      return const LocalParseResult(
        questions: [],
        confidence: 0.0,
        recommendAiDirectParse: true,
      );
    }

    final validOptionCount = questions
        .where(
          (q) =>
              q.options.length >= 2 &&
              q.options.every((o) => o.text.trim().isNotEmpty),
        )
        .length;
    final answeredCount =
        questions.where((q) => q.correctAnswers.isNotEmpty).length;

    final validOptionRatio = validOptionCount / questions.length;
    final answerRatio = answeredCount / questions.length;

    var confidence = (validOptionRatio * 0.6 + answerRatio * 0.4).clamp(0.0, 1.0);
    if (normalizedText.length > 400 && questions.length < 2) {
      confidence = confidence > 0.4 ? 0.4 : confidence;
    }

    final recommendAiDirectParse = questions.isEmpty ||
        (normalizedText.length > 400 && questions.length < 2) ||
        validOptionRatio < 0.6;

    return LocalParseResult(
      questions: questions,
      confidence: confidence,
      recommendAiDirectParse: recommendAiDirectParse,
    );
  }

  ({String bodyText, String answerKeyText}) _splitAnswerKeySection(
    String text,
  ) {
    final lines = text.split('\n');
    for (var i = 1; i < lines.length; i++) {
      final match = _answerKeyHeaderPattern.firstMatch(lines[i]);
      if (match == null) continue;

      final inlineTail = (match.group(1) ?? '').trim();
      final restLines = lines.sublist(i + 1);
      final candidateTail = [
        if (inlineTail.isNotEmpty) inlineTail,
        ...restLines,
      ].join('\n');

      final firstContentLine = inlineTail.isNotEmpty
          ? inlineTail
          : restLines.firstWhere(
              (l) => l.trim().isNotEmpty,
              orElse: () => '',
            );
      if (firstContentLine.isEmpty) continue;

      final startsWithSection = _detectSectionType(firstContentLine) != null;
      final startsWithAnswerEntry =
          _answerEntryPattern.matchAsPrefix(firstContentLine.trimLeft()) != null;

      if ((startsWithSection || startsWithAnswerEntry) &&
          !_hasSubsequentQuestionBlock(restLines) &&
          _parseAnswerKey(candidateTail).isNotEmpty) {
        return (
          bodyText: lines.sublist(0, i).join('\n'),
          answerKeyText: candidateTail,
        );
      }
    }
    return (bodyText: text, answerKeyText: '');
  }

  bool _hasSubsequentQuestionBlock(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final normalized = normalizeFullWidthAscii(line);
      final qMatch = _numberedQuestionStartPattern.firstMatch(normalized);
      if (qMatch == null) continue;
      if (_isPureAnswerKeyLine(trimmed)) continue;
      if (_hasUpcomingSequentialOptions(
        lines,
        startIndex: i,
        stripLeadingEnd: qMatch.end,
      )) {
        return true;
      }
    }
    return false;
  }

  bool _isPureAnswerKeyLine(String line) {
    final normalized = normalizeFullWidthAscii(line.trim());
    final first = _answerEntryPattern.matchAsPrefix(normalized);
    if (first == null) return false;
    final afterFirst = normalized.substring(first.end).trim();
    if (afterFirst.isEmpty || _explanationPrefixPattern.hasMatch(afterFirst)) {
      return true;
    }
    var cursor = 0;
    while (cursor < normalized.length) {
      while (cursor < normalized.length &&
          RegExp(r'[\s;,；，、。.]').hasMatch(normalized[cursor])) {
        cursor++;
      }
      if (cursor >= normalized.length) return true;
      final next = _answerEntryPattern.matchAsPrefix(
        normalized.substring(cursor),
      );
      if (next == null) return false;
      cursor += next.end;
    }
    return true;
  }

  bool _hasUpcomingSequentialOptions(
    List<String> lines, {
    required int startIndex,
    int stripLeadingEnd = 0,
  }) {
    int? lastKeyCode;
    var optionCount = 0;

    for (var i = startIndex; i < lines.length; i++) {
      final rawLine = i == startIndex && stripLeadingEnd > 0
          ? lines[i].substring(stripLeadingEnd)
          : lines[i];
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      if (i > startIndex) {
        if (_detectSectionType(trimmed) != null) break;
        if (_numberedQuestionStartPattern
            .hasMatch(normalizeFullWidthAscii(rawLine))) {
          break;
        }
      }

      final markers = _inlineOptionMarkerPattern.allMatches(rawLine).toList();
      final selected = _selectSequentialMarkers(
        markers,
        afterCode: lastKeyCode,
      );
      if (selected.isNotEmpty) {
        optionCount += selected.length;
        lastKeyCode = normalizeOptionKey(selected.last.group(1)!).codeUnitAt(0);
        if (optionCount >= 2) return true;
      }
    }
    return false;
  }

  _AnswerKeyIndex _parseAnswerKey(String text) {
    final index = _AnswerKeyIndex();
    if (text.trim().isEmpty) return index;

    QuestionType? currentSection;
    _AnswerKeyEntry? lastEntry;

    for (final rawLine in text.split('\n')) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      final sectionHint = _detectSectionType(trimmed);
      if (sectionHint != null) {
        currentSection = sectionHint;
        lastEntry = null;
        continue;
      }

      final expLineMatch = _explanationPrefixPattern.firstMatch(trimmed);
      if (expLineMatch != null && lastEntry != null) {
        final piece = (expLineMatch.group(1) ?? '').trim();
        if (piece.isNotEmpty) {
          lastEntry.appendExplanation(piece);
        }
        continue;
      }

      var cursor = 0;
      var matchedAny = false;
      while (cursor < trimmed.length) {
        while (cursor < trimmed.length &&
            RegExp(r'[\s;,；，、。.]').hasMatch(trimmed[cursor])) {
          cursor++;
        }
        if (cursor >= trimmed.length) break;

        final normalizedTail = normalizeFullWidthAscii(trimmed.substring(cursor));
        final match = _answerEntryPattern.matchAsPrefix(normalizedTail);
        if (match == null) {
          final remainder = trimmed.substring(cursor).trim();
          final inlineExpMatch = _explanationPrefixPattern.firstMatch(remainder);
          if (matchedAny && inlineExpMatch != null && lastEntry != null) {
            final piece = (inlineExpMatch.group(1) ?? '').trim();
            if (piece.isNotEmpty) {
              lastEntry.appendExplanation(piece);
            }
          } else if (!matchedAny && lastEntry != null && remainder.isNotEmpty) {
            lastEntry.appendExplanation(remainder);
          }
          break;
        }

        final numStr = match.group(1);
        final rawAns = match.group(2) ?? '';
        final number = int.tryParse(numStr ?? '');
        final answers = parseLabeledAnswers(rawAns);

        if (number != null && answers.isNotEmpty) {
          final entry = _AnswerKeyEntry(
            number: number,
            sectionType: currentSection,
            answers: answers,
          );
          index.add(entry);
          lastEntry = entry;
          matchedAny = true;
        }
        cursor += match.end;
      }
    }

    return index;
  }

  List<_RawQuestionBlock> _splitQuestionBlocks(String bodyText) {
    final blocks = <_RawQuestionBlock>[];
    final lines = bodyText.split('\n');
    QuestionType? currentSectionType;
    _RawQuestionBlock? current;
    var inExplanation = false;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        if (current != null) current.lines.add('');
        continue;
      }
      if (RegExp(r'^-{3,}$|^={3,}$').hasMatch(trimmed)) {
        continue;
      }

      final sectionType = _detectSectionType(trimmed);
      if (sectionType != null) {
        currentSectionType = sectionType;
        if (current != null && current.hasContent) {
          blocks.add(current);
          current = null;
        }
        inExplanation = false;
        continue;
      }

      final normalizedLeading = normalizeFullWidthAscii(line);
      final qMatch = _numberedQuestionStartPattern.firstMatch(normalizedLeading);
      if (qMatch != null) {
        final keepInExplanation = current != null &&
            inExplanation &&
            !_hasUpcomingSequentialOptions(
              lines,
              startIndex: i,
              stripLeadingEnd: qMatch.end,
            );
        if (keepInExplanation) {
          current.lines.add(line);
          continue;
        }
        if (current != null && current.hasContent) {
          blocks.add(current);
        }
        final numText = qMatch.group(1) ??
            qMatch.group(2) ??
            qMatch.group(3) ??
            qMatch.group(4);
        final number = int.tryParse(numText ?? '');
        final firstLineContent = line.substring(qMatch.end).trim();
        current = _RawQuestionBlock(
          number: number,
          sectionType: currentSectionType,
          lines: [if (firstLineContent.isNotEmpty) firstLineContent],
        );
        inExplanation = false;
        continue;
      }

      if (current != null) {
        current.lines.add(line);
        final segments = _splitInlineMetadata(trimmed);
        if (segments.tags.isNotEmpty) {
          inExplanation = segments.tags.last.field == _MetadataField.explanation;
        }
      }
    }

    if (current != null && current.hasContent) {
      blocks.add(current);
    }

    return blocks;
  }

  QuestionType? _detectSectionType(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.length > 40) return null;
    if (trimmed.contains('（') && trimmed.contains('）') && trimmed.contains('？')) {
      return null;
    }
    if (RegExp(r'^\d+[.、．)）:：]').hasMatch(normalizeFullWidthAscii(trimmed))) {
      return null;
    }
    // Avoid mistaking prose lines mentioning 单选/多选 inside a sentence.
    final looksLikeHeader = RegExp(
      r'^(?:#+\s*|[一二三四五六七八九十百千]+[、.．]\s*|第[一二三四五六七八九十]+部分\s*)'
      r'(?:单项?选择?题?|多项?选择?题?|不定项选择?题?)(?:\s|$|[（(\[【:：、,，.])|'
      r'^(?:【|\[|\(|（)?(?:单项?选择?题?|多项?选择?题?|不定项选择?题?)(?:】|\]|\)|）)?\s*'
      r'(?:[:：]?\s*$|\s*[（(][^）)]*(?:分|题)[^）)]*[）)]\s*$)',
    ).hasMatch(trimmed);
    if (!looksLikeHeader) return null;

    if (trimmed.contains('多选') ||
        trimmed.contains('多项选择') ||
        trimmed.contains('不定项')) {
      return QuestionType.multiple;
    }
    if (trimmed.contains('单选') || trimmed.contains('单项选择')) {
      return QuestionType.single;
    }
    return null;
  }

  ParsedCandidateQuestion? _parseBlock(
    _RawQuestionBlock block,
    _AnswerKeyIndex answerKey,
  ) {
    var typeHint = block.sectionType;
    final stemAndOptionLines = <String>[];
    final answerTokens = <String>[];
    final explanationLines = <String>[];
    final knowledgePoints = <String>[];
    _MetadataField? activeMeta;

    for (final rawLine in block.lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      final segments = _splitInlineMetadata(line);
      if (segments.leadingText.isNotEmpty) {
        if (activeMeta == _MetadataField.explanation) {
          explanationLines.add(segments.leadingText);
        } else if (activeMeta == null) {
          stemAndOptionLines.add(segments.leadingText);
        }
      }

      for (final seg in segments.tags) {
        activeMeta = seg.field;
        switch (seg.field) {
          case _MetadataField.answer:
            answerTokens.add(seg.value);
          case _MetadataField.explanation:
            if (seg.value.isNotEmpty) explanationLines.add(seg.value);
          case _MetadataField.knowledgePoints:
            knowledgePoints.addAll(
              seg.value
                  .split(RegExp(r'[,，;；、/|]+'))
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty),
            );
          case _MetadataField.type:
            if (seg.value.contains('多') ||
                seg.value.toLowerCase().contains('multi')) {
              typeHint = QuestionType.multiple;
            } else if (seg.value.contains('单') ||
                seg.value.toLowerCase().contains('single')) {
              typeHint = QuestionType.single;
            }
        }
      }
    }

    final parsedBody = _splitStemAndOptions(stemAndOptionLines);
    var stem = parsedBody.stem;

    // Detect leading inline type tag such as （多选题） / 【单选题】.
    final tagMatch = _leadingTypeTagPattern.firstMatch(stem);
    if (tagMatch != null) {
      final tagText = tagMatch.group(0)!;
      if (tagText.contains('多') || tagText.contains('不定项')) {
        typeHint = QuestionType.multiple;
      } else if (tagText.contains('单')) {
        typeHint ??= QuestionType.single;
      }
      stem = stem.substring(tagMatch.end).trim();
    }

    final answers = <String>{};
    for (final token in answerTokens) {
      answers.addAll(parseLabeledAnswers(token));
    }

    // Extract parenthesized inline answer from stem if no explicit answer exists.
    if (answers.isEmpty) {
      final stemAnsMatch = _stemParenthesizedAnswerPattern.firstMatch(stem);
      if (stemAnsMatch != null) {
        final found = parseAnswerString(stemAnsMatch.group(1)!);
        if (found.isNotEmpty) {
          answers.addAll(found);
          stem = stem.replaceRange(stemAnsMatch.start, stemAnsMatch.end, '（ ）');
        }
      }
    }

    var explanation = explanationLines.join('\n').trim();

    // Pair with end-of-document answer key when answer or explanation is missing.
    if (block.number != null) {
      final paired = answerKey.lookup(
        number: block.number!,
        sectionType: block.sectionType,
      );
      if (paired != null) {
        if (answers.isEmpty) {
          answers.addAll(paired.answers);
        }
        if (explanation.isEmpty && paired.explanation.isNotEmpty) {
          explanation = paired.explanation;
        }
      }
    }

    if (stem.trim().isEmpty) return null;

    return buildCandidateQuestion(
      localId: _uuid.v4(),
      stem: stem,
      options: parsedBody.options,
      answers: answers.toList(),
      explanation: explanation,
      knowledgePoints: knowledgePoints,
      typeHint: typeHint,
    );
  }

  ({String leadingText, List<_MetadataSegment> tags}) _splitInlineMetadata(
    String line,
  ) {
    final matches = _inlineMetadataTokenPattern.allMatches(line).toList();
    if (matches.isEmpty) {
      return (leadingText: line, tags: const []);
    }

    final leadingText = line.substring(0, matches.first.start).trim();
    final tags = <_MetadataSegment>[];

    for (var i = 0; i < matches.length; i++) {
      final match = matches[i];
      final valueEnd = i + 1 < matches.length ? matches[i + 1].start : line.length;
      final value = line.substring(match.end, valueEnd).trim();

      final _MetadataField field;
      if (match.namedGroup('ansTag') != null) {
        field = _MetadataField.answer;
      } else if (match.namedGroup('expTag') != null) {
        field = _MetadataField.explanation;
      } else if (match.namedGroup('kpTag') != null) {
        field = _MetadataField.knowledgePoints;
      } else {
        field = _MetadataField.type;
      }
      tags.add(_MetadataSegment(field: field, value: value));
    }

    return (leadingText: leadingText, tags: tags);
  }

  ({String stem, List<QuestionOption> options}) _splitStemAndOptions(
    List<String> lines,
  ) {
    final stemLines = <String>[];
    final options = <QuestionOption>[];
    var inOptions = false;
    int? lastKeyCode;

    void appendMarkersFromLine(String line, List<RegExpMatch> markers) {
      for (var i = 0; i < markers.length; i++) {
        final marker = markers[i];
        final key = normalizeOptionKey(marker.group(1)!);
        final textEnd =
            i + 1 < markers.length ? markers[i + 1].start : line.length;
        final text = line.substring(marker.end, textEnd).trim();
        options.add(QuestionOption(key: key, text: text));
        lastKeyCode = key.codeUnitAt(0);
      }
    }

    for (final line in lines) {
      final allMarkers = _inlineOptionMarkerPattern.allMatches(line).toList();

      if (!inOptions) {
        // Keep only strictly increasing markers starting at 'A'.
        final startIdx = allMarkers.indexWhere(
          (m) => normalizeOptionKey(m.group(1)!) == 'A',
        );
        if (startIdx != -1) {
          final firstMarker = allMarkers[startIdx];
          final startsAtLineBegin = firstMarker.start == 0;
          final seqMarkers = _selectSequentialMarkers(
            allMarkers.sublist(startIdx),
            afterCode: null,
          );
          if (startsAtLineBegin || seqMarkers.length >= 2) {
            final prefix = line.substring(0, firstMarker.start).trim();
            if (prefix.isNotEmpty) stemLines.add(prefix);
            inOptions = true;
            appendMarkersFromLine(line, seqMarkers);
            continue;
          }
        }
        stemLines.add(line);
      } else {
        final seqMarkers = _selectSequentialMarkers(
          allMarkers,
          afterCode: lastKeyCode,
        );
        if (seqMarkers.isNotEmpty) {
          final prefix = line.substring(0, seqMarkers.first.start).trim();
          if (prefix.isNotEmpty && options.isNotEmpty) {
            final last = options.removeLast();
            options.add(last.copyWith(text: '${last.text} $prefix'.trim()));
          }
          appendMarkersFromLine(line, seqMarkers);
        } else if (options.isNotEmpty) {
          final last = options.removeLast();
          options.add(last.copyWith(text: '${last.text} $line'.trim()));
        }
      }
    }

    return (stem: stemLines.join('\n').trim(), options: options);
  }

  List<RegExpMatch> _selectSequentialMarkers(
    List<RegExpMatch> candidates, {
    required int? afterCode,
  }) {
    final selected = <RegExpMatch>[];
    var currentCode = afterCode;
    for (final match in candidates) {
      final key = normalizeOptionKey(match.group(1)!);
      if (key.isEmpty) continue;
      final code = key.codeUnitAt(0);
      if (currentCode == null) {
        if (key == 'A') {
          selected.add(match);
          currentCode = code;
        }
      } else if (code > currentCode) {
        selected.add(match);
        currentCode = code;
      }
    }
    return selected;
  }
}

enum _MetadataField { answer, explanation, knowledgePoints, type }

class _MetadataSegment {
  const _MetadataSegment({required this.field, required this.value});

  final _MetadataField field;
  final String value;
}

class _RawQuestionBlock {
  _RawQuestionBlock({
    required this.number,
    required this.sectionType,
    required this.lines,
  });

  final int? number;
  final QuestionType? sectionType;
  final List<String> lines;

  bool get hasContent => lines.any((l) => l.trim().isNotEmpty);
}

class _AnswerKeyEntry {
  _AnswerKeyEntry({
    required this.number,
    required this.sectionType,
    required this.answers,
  });

  final int number;
  final QuestionType? sectionType;
  final List<String> answers;
  final StringBuffer _explanation = StringBuffer();

  String get explanation => _explanation.toString().trim();

  void appendExplanation(String text) {
    if (_explanation.isNotEmpty) {
      _explanation.write('\n');
    }
    _explanation.write(text);
  }
}

class _AnswerKeyIndex {
  final Map<(QuestionType, int), _AnswerKeyEntry> _bySectionAndNum = {};
  final Map<int, List<_AnswerKeyEntry>> _byNum = {};

  bool get isEmpty => _byNum.isEmpty;
  bool get isNotEmpty => _byNum.isNotEmpty;

  void add(_AnswerKeyEntry entry) {
    if (entry.sectionType != null) {
      _bySectionAndNum[(entry.sectionType!, entry.number)] = entry;
    }
    _byNum.putIfAbsent(entry.number, () => []).add(entry);
  }

  _AnswerKeyEntry? lookup({
    required int number,
    required QuestionType? sectionType,
  }) {
    if (sectionType != null) {
      final exact = _bySectionAndNum[(sectionType, number)];
      if (exact != null) return exact;
    }
    final list = _byNum[number];
    if (list != null && list.length == 1) {
      return list.first;
    }
    return null;
  }
}
