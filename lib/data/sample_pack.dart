import '../models/module.dart';
import '../models/question.dart';
import 'database_helper.dart';

/// Provides a small built-in sample pack of 12 Chinese Politics MCQs
/// (6 single-choice + 6 multiple-choice across the 6 core modules) so users
/// can test exam generation, grading, and mistake review offline before
/// importing their own question bank or configuring an AI key.
///
/// All sample questions are tagged with [QuestionSource.builtin] and are
/// strictly excluded from user-imported knowledge-point extraction queries.
class SamplePackData {
  SamplePackData._();

  static const String samplePackId = 'pack_builtin_sample';

  static ({QuestionPack pack, List<Question> questions}) buildPackAndQuestions(
    Map<String, String> moduleIdsByName,
  ) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final pack = QuestionPack(
      id: samplePackId,
      name: '政治核心精选示例题库（12题）',
      sourceType: 'builtin',
      createdAt: now,
    );

    String resolveModuleId(String name) =>
        moduleIdsByName[name] ??
        moduleIdsByName[DatabaseHelper.fallbackModuleName] ??
        DatabaseHelper.fallbackModuleId;

    Question build({
      required String id,
      required String moduleName,
      required QuestionType type,
      required String stem,
      required List<QuestionOption> options,
      required List<String> correctAnswers,
      required String explanation,
      required List<String> knowledgePoints,
      required int offset,
    }) {
      final normalized = normalizeAnswers(correctAnswers);
      return Question(
        id: id,
        packId: samplePackId,
        type: type,
        stem: stem,
        options: options,
        correctAnswers: normalized,
        explanation: explanation,
        moduleId: resolveModuleId(moduleName),
        knowledgePoints: knowledgePoints,
        source: QuestionSource.builtin,
        answerSource: AnswerSource.verified,
        aiEnriched: false,
        inBank: true,
        contentHash: computeContentHash(
          type: type,
          stem: stem,
          options: options,
        ),
        createdAt: now + offset,
        updatedAt: now + offset,
      );
    }

    final questions = <Question>[
      // 马原 (1 single + 1 multiple)
      build(
        id: 'builtin_mayuan_s1',
        moduleName: '马原',
        type: QuestionType.single,
        stem: '马克思主义哲学认为，物质的唯一特性是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '客观实在性'),
          QuestionOption(key: 'B', text: '运动性'),
          QuestionOption(key: 'C', text: '可知性'),
          QuestionOption(key: 'D', text: '时空连续性'),
        ],
        correctAnswers: const ['A'],
        explanation: '列宁指出，物质是标志客观实在的哲学范畴，客观实在性是物质的唯一特性。',
        knowledgePoints: const ['物质观'],
        offset: 1,
      ),
      build(
        id: 'builtin_mayuan_m1',
        moduleName: '马原',
        type: QuestionType.multiple,
        stem: '实践在认识活动中的决定作用表现在（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '实践是认识的来源'),
          QuestionOption(key: 'B', text: '实践是认识发展的动力'),
          QuestionOption(key: 'C', text: '实践是认识的目的'),
          QuestionOption(key: 'D', text: '实践是检验认识真理性的唯一标准'),
        ],
        correctAnswers: const ['A', 'B', 'C', 'D'],
        explanation: '实践对认识的决定作用集中体现在来源、动力、目的和检验真理的唯一标准四个方面。',
        knowledgePoints: const ['实践与认识'],
        offset: 2,
      ),
      // 毛中特 (1 single + 1 multiple)
      build(
        id: 'builtin_maozhongte_s1',
        moduleName: '毛中特',
        type: QuestionType.single,
        stem: '毛泽东思想的活的灵魂有三个基本方面，即实事求是、群众路线和（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '统一战线'),
          QuestionOption(key: 'B', text: '独立自主'),
          QuestionOption(key: 'C', text: '武装斗争'),
          QuestionOption(key: 'D', text: '党的建设'),
        ],
        correctAnswers: const ['B'],
        explanation: '实事求是、群众路线、独立自主是毛泽东思想活的灵魂的三个基本方面；统一战线、武装斗争、党的建设是新民主主义革命的三大法宝。',
        knowledgePoints: const ['毛泽东思想活的灵魂'],
        offset: 3,
      ),
      build(
        id: 'builtin_maozhongte_m1',
        moduleName: '毛中特',
        type: QuestionType.multiple,
        stem: '新民主主义革命的三大法宝是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '统一战线'),
          QuestionOption(key: 'B', text: '武装斗争'),
          QuestionOption(key: 'C', text: '党的建设'),
          QuestionOption(key: 'D', text: '土地革命'),
        ],
        correctAnswers: const ['A', 'B', 'C'],
        explanation: '毛泽东在《〈共产党人〉发刊词》中总结中国革命的三大法宝是统一战线、武装斗争、党的建设。',
        knowledgePoints: const ['新民主主义革命理论'],
        offset: 4,
      ),
      // 习思想 (1 single + 1 multiple)
      build(
        id: 'builtin_xisixiang_s1',
        moduleName: '习思想',
        type: QuestionType.single,
        stem: '习近平新时代中国特色社会主义思想的核心要义是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '实现共同富裕'),
          QuestionOption(key: 'B', text: '全面依法治国'),
          QuestionOption(key: 'C', text: '坚持和发展中国特色社会主义'),
          QuestionOption(key: 'D', text: '推进生态文明建设'),
        ],
        correctAnswers: const ['C'],
        explanation: '坚持和发展中国特色社会主义是改革开放以来党的全部理论和实践的主题，也是习近平新时代中国特色社会主义思想的核心要义。',
        knowledgePoints: const ['新时代中国特色社会主义'],
        offset: 5,
      ),
      build(
        id: 'builtin_xisixiang_m1',
        moduleName: '习思想',
        type: QuestionType.multiple,
        stem: '党的二十大报告指出，中国式现代化的中国特色包括（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '人口规模巨大的现代化'),
          QuestionOption(key: 'B', text: '全体人民共同富裕的现代化'),
          QuestionOption(key: 'C', text: '物质文明和精神文明相协调的现代化'),
          QuestionOption(key: 'D', text: '以资本为中心的现代化'),
        ],
        correctAnswers: const ['A', 'B', 'C'],
        explanation: '中国式现代化是人口规模巨大的现代化、全体人民共同富裕的现代化、物质文明和精神文明相协调的现代化、人与自然和谐共生的现代化、走和平发展道路的现代化；“以资本为中心”不符合中国式现代化特征。',
        knowledgePoints: const ['中国式现代化'],
        offset: 6,
      ),
      // 史纲 (1 single + 1 multiple)
      build(
        id: 'builtin_shigang_s1',
        moduleName: '史纲',
        type: QuestionType.single,
        stem: '中国共产党历史上确立“思想建党、政治建军”原则的会议是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '八七会议'),
          QuestionOption(key: 'B', text: '遵义会议'),
          QuestionOption(key: 'C', text: '古田会议'),
          QuestionOption(key: 'D', text: '瓦窑堡会议'),
        ],
        correctAnswers: const ['C'],
        explanation: '1929年12月召开的古田会议确立了“思想建党、政治建军”的原则，是人民军队建设史上的重要里程碑。',
        knowledgePoints: const ['古田会议'],
        offset: 7,
      ),
      build(
        id: 'builtin_shigang_m1',
        moduleName: '史纲',
        type: QuestionType.multiple,
        stem: '1935年遵义会议集中解决的当时具有决定意义的问题是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '军事问题'),
          QuestionOption(key: 'B', text: '组织问题'),
          QuestionOption(key: 'C', text: '政治路线问题'),
          QuestionOption(key: 'D', text: '思想路线问题'),
        ],
        correctAnswers: const ['A', 'B'],
        explanation: '遵义会议集中解决了当时具有决定意义的军事问题和组织问题，没有在当时全面清算政治路线和思想路线问题。',
        knowledgePoints: const ['遵义会议'],
        offset: 8,
      ),
      // 思修 (1 single + 1 multiple)
      build(
        id: 'builtin_sixiu_s1',
        moduleName: '思修',
        type: QuestionType.single,
        stem: '社会主义核心价值观在社会层面的价值取向是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '富强、民主、文明、和谐'),
          QuestionOption(key: 'B', text: '自由、平等、公正、法治'),
          QuestionOption(key: 'C', text: '爱国、敬业、诚信、友善'),
          QuestionOption(key: 'D', text: '创新、协调、绿色、开放'),
        ],
        correctAnswers: const ['B'],
        explanation: '“富强、民主、文明、和谐”是国家层面的价值目标，“自由、平等、公正、法治”是社会层面的价值取向，“爱国、敬业、诚信、友善”是公民层面的价值准则。',
        knowledgePoints: const ['社会主义核心价值观'],
        offset: 9,
      ),
      build(
        id: 'builtin_sixiu_m1',
        moduleName: '思修',
        type: QuestionType.multiple,
        stem: '中华传统美德的基本精神包括（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '重视整体利益，强调责任奉献'),
          QuestionOption(key: 'B', text: '推崇“仁爱”原则，注重以和为贵'),
          QuestionOption(key: 'C', text: '提倡人伦价值，重视道德义务'),
          QuestionOption(key: 'D', text: '强调个人至上，排斥集体规范'),
        ],
        correctAnswers: const ['A', 'B', 'C'],
        explanation: '中华传统美德强调整体利益与责任奉献、“仁爱”与以和为贵、人伦价值与道德义务，反对极端个人主义。',
        knowledgePoints: const ['中华传统美德'],
        offset: 10,
      ),
      // 时政 (1 single + 1 multiple)
      build(
        id: 'builtin_shizheng_s1',
        moduleName: '时政',
        type: QuestionType.single,
        stem: '党的二十大报告指出，全面建设社会主义现代化国家的首要任务是（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '扩大内需'),
          QuestionOption(key: 'B', text: '提高对外开放水平'),
          QuestionOption(key: 'C', text: '推进城乡融合'),
          QuestionOption(key: 'D', text: '高质量发展'),
        ],
        correctAnswers: const ['D'],
        explanation: '高质量发展是全面建设社会主义现代化国家的首要任务，发展是党执政兴国的第一要务。',
        knowledgePoints: const ['高质量发展'],
        offset: 11,
      ),
      build(
        id: 'builtin_shizheng_m1',
        moduleName: '时政',
        type: QuestionType.multiple,
        stem: '发展新质生产力是推动高质量发展的内在要求和重要着力点，新质生产力具有的特征包括（ ）。',
        options: const [
          QuestionOption(key: 'A', text: '高科技'),
          QuestionOption(key: 'B', text: '高效能'),
          QuestionOption(key: 'C', text: '高质量'),
          QuestionOption(key: 'D', text: '高消耗'),
        ],
        correctAnswers: const ['A', 'B', 'C'],
        explanation: '新质生产力是以创新为主导，摆脱传统经济增长方式和生产力发展路径，具有高科技、高效能、高质量特征的先进生产力质态。',
        knowledgePoints: const ['新质生产力'],
        offset: 12,
      ),
    ];

    return (pack: pack, questions: questions);
  }
}
