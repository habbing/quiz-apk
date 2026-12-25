import 'package:flutter_test/flutter_test.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/services/local_question_parser.dart';

void main() {
  const parser = LocalQuestionParser();

  test(
      'parses mixed sections, inline answers, single-line multi-options, and parenthesized stem answers',
      () {
    const raw = '''
一、单项选择题
1. 下列说法属于唯物主义观点的是（ ）。
A. 甲  B. 乙  C. 丙  D. 丁
【答案】A
【解析】甲体现了物质第一性。

2. 实践是认识的来源体现于（ C ）。
A. 先验论
B. 反映论
C. 实践论
D. 不可知论

二、多项选择题
3. 中国式现代化的中国特色包括（ ）。
Ａ. 人口规模巨大的现代化  Ｂ. 全体人民共同富裕的现代化
Ｃ. 物质文明和精神文明相协调的现代化  Ｄ. 人与自然和谐共生的现代化
答案：ＢＤ
解析：注意选项AB说法片面。
''';

    final result = parser.parse(raw);

    expect(result.questions, hasLength(3));
    expect(result.recommendAiDirectParse, isFalse);
    expect(result.confidence, greaterThanOrEqualTo(0.9));

    final q1 = result.questions[0];
    expect(q1.type, QuestionType.single);
    expect(q1.options.map((o) => o.key).toList(), ['A', 'B', 'C', 'D']);
    expect(q1.options.map((o) => o.text).toList(), ['甲', '乙', '丙', '丁']);
    expect(q1.correctAnswers, ['A']);
    expect(q1.answerSource, AnswerSource.provided);
    expect(q1.explanation, '甲体现了物质第一性。');

    final q2 = result.questions[1];
    expect(q2.type, QuestionType.single);
    expect(q2.correctAnswers, ['C']);
    expect(q2.answerSource, AnswerSource.provided);
    expect(q2.stem, isNot(contains('C')));

    final q3 = result.questions[2];
    expect(q3.type, QuestionType.multiple);
    expect(q3.options.map((o) => o.key).toList(), ['A', 'B', 'C', 'D']);
    expect(q3.correctAnswers, ['B', 'D']);
    expect(q3.explanation, '注意选项AB说法片面。');
  });

  test('strips English answer labels before parsing answer keys', () {
    const raw = '''
1. 测试英文答案标签的题干（ ）
A. 选项一
B. 选项二
C. 选项三
D. 选项四
answer: B

2. 测试缩写标签的题干（ ）
A. 选项一
B. 选项二
C. 选项三
D. 选项四
ans: ＤＢ
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(2));
    expect(result.questions[0].correctAnswers, ['B']);
    expect(result.questions[0].type, QuestionType.single);
    expect(result.questions[1].correctAnswers, ['B', 'D']);
    expect(result.questions[1].type, QuestionType.multiple);
  });

  test('pairs compact end-of-document 参考答案 block with full-width letters', () {
    const raw = '''
1. 第一题题干（ ）
A. 甲1  B. 乙1  C. 丙1  D. 丁1

2. 第二题题干（ ）
A. 甲2
B. 乙2
C. 丙2
D. 丁2

3. 第三题题干（ ）
A. 甲3
B. 乙3
C. 丙3
D. 丁3

参考答案
1.A 2.ＢＣ 3.D
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(3));
    expect(result.questions[0].correctAnswers, ['A']);
    expect(result.questions[0].type, QuestionType.single);
    expect(result.questions[1].correctAnswers, ['B', 'C']);
    expect(result.questions[1].type, QuestionType.multiple);
    expect(result.questions[2].correctAnswers, ['D']);
    expect(result.questions[2].type, QuestionType.single);
    expect(result.recommendAiDirectParse, isFalse);
  });

  test('pairs end-of-document 答案解析 with explanations and handles section resets',
      () {
    const raw = '''
一、单项选择题
1. 单选第一题（ ）
A. 选项A
B. 选项B
C. 选项C
D. 选项D

二、多项选择题
1. 多选第一题（ ）
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁

参考答案及解析
一、单项选择题
1. A 解析：单选解析内容，此处提到BC不构成答案。
二、多项选择题
1. ＤＢ 解析：多选解析内容第一行
多选解析补充第二行
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(2));

    expect(result.questions[0].type, QuestionType.single);
    expect(result.questions[0].correctAnswers, ['A']);
    expect(result.questions[0].explanation, '单选解析内容，此处提到BC不构成答案。');

    expect(result.questions[1].type, QuestionType.multiple);
    expect(result.questions[1].correctAnswers, ['B', 'D']);
    expect(result.questions[1].explanation, contains('多选解析内容第一行'));
    expect(result.questions[1].explanation, contains('多选解析补充第二行'));
  });

  test('detects low confidence on unstructured notes lacking options', () {
    const notes = '''
马克思主义哲学复习提纲：
辩证唯物主义认为世界是物质的，物质决定意识，意识对物质具有能动作用。
矛盾是事物发展的源泉和动力，主要矛盾和次要矛盾辩证统一。
人民群众是历史的创造者，必须坚持群众观点和群众路线。
''';

    final result = parser.parse(notes);
    expect(result.recommendAiDirectParse, isTrue);
    expect(result.confidence, lessThan(0.5));
  });

  test('sets recommendAiDirectParse true for empty text or long sparse text', () {
    expect(parser.parse('   \n\t  ').recommendAiDirectParse, isTrue);

    final longSparse = '''
1. 仅有的一道题（ ）
A. 甲
B. 乙
${'这是一段很长的背景材料用于测试长文本但题目极少的情况。' * 25}
''';
    final sparseResult = parser.parse(longSparse);
    expect(longSparse.length, greaterThan(400));
    expect(sparseResult.recommendAiDirectParse, isTrue);
  });

  test(
      'keeps distinct questions sharing generic stem 下列说法正确的是（） with distinct contentHash',
      () {
    const raw = '''
1. 下列说法正确的是（）
A. 物质是不依赖于人的意识并能为人的意识所反映的客观实在
B. 意识是世界本原
C. 存在就是被感知
D. 绝对精神决定一切
答案：A

2. 下列说法正确的是（）
A. 实践具有直接现实性
B. 实践是纯粹主观的精神活动
C. 认识是实践的唯一目的
D. 理论高于实践
答案：A
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(2));
    expect(result.questions[0].normalizedStem, result.questions[1].normalizedStem);
    expect(result.questions[0].contentHash, isNot(result.questions[1].contentHash));
  });

  test('does not split years or decimal numbers as new questions', () {
    const raw = '''
1. 1949年中华人民共和国成立，标志新民主主义革命基本胜利。
3.14是圆周率的近似值，下列说法正确的是（ ）
A. 新民主主义社会是过渡性质的社会
B. 已经进入社会主义初级阶段
答案：A
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(1));
    expect(result.questions[0].stem, contains('1949年'));
    expect(result.questions[0].stem, contains('3.14'));
    expect(result.questions[0].correctAnswers, ['A']);
  });

  test(
      'does not truncate subsequent questions on inline 答案解析 with numbered option analysis',
      () {
    const raw = '''
1. 第一题题干（ ）
A. 选项甲
B. 选项乙
C. 选项丙
D. 选项丁
答案：A
答案解析：
1. A正确，因为物质决定意识。
2. B错误，因为表述片面。

2. 另一题（ ）
A. 选项一
B. 选项二
C. 选项三
D. 选项四
答案：B
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(2));

    expect(result.questions[0].stem, contains('第一题题干'));
    expect(result.questions[0].options.map((o) => o.key).toList(),
        ['A', 'B', 'C', 'D']);
    expect(result.questions[0].correctAnswers, ['A']);
    expect(result.questions[0].explanation, contains('1. A正确，因为物质决定意识。'));
    expect(result.questions[0].explanation, contains('2. B错误，因为表述片面。'));

    expect(result.questions[1].stem, contains('另一题'));
    expect(result.questions[1].options.map((o) => o.key).toList(),
        ['A', 'B', 'C', 'D']);
    expect(result.questions[1].correctAnswers, ['B']);
  });

  test(
      'keeps wrapped continuation lines starting with year + space + CJK text in stem',
      () {
    const raw = '''
1. 关于重要历史节点，下列说法正确的是（ ）
2024 年召开了重要会议部署全面深化改革。
1949 年中华人民共和国成立标志着新民主主义革命基本胜利。
A. 表述正确
B. 表述错误
答案：A
''';

    final result = parser.parse(raw);
    expect(result.questions, hasLength(1));
    expect(result.questions[0].stem, contains('2024 年召开了重要会议'));
    expect(result.questions[0].stem, contains('1949 年中华人民共和国成立'));
    expect(result.questions[0].options.map((o) => o.key).toList(), ['A', 'B']);
    expect(result.questions[0].correctAnswers, ['A']);
  });
}
