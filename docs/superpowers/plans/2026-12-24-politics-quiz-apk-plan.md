# Politics Quiz APK Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build and package an installable Android Release APK (Flutter) for Chinese Politics multiple-choice exam preparation supporting text-based question bank import & hybrid AI organization, automatic paper generation, spoiler-free exam taking, post-submit strict grading & mistake tracking, and AI-assisted similar-question selection & practice.

**Architecture:** Local-first Flutter application backed by SQLite (`sqflite`, tested via `sqflite_common_ffi`), a native Android Kotlin `MethodChannel` bridging Apache 2.0 `pdfbox-android` for CJK PDF text-layer extraction, and a direct OpenAI-compatible HTTP client (`/chat/completions`). A clean domain/data/service/state/UI layering keeps all parsing, deduplication, exam grading, mistake state transitions, and AI JSON repair independently unit-testable, while `ChangeNotifier` (`AppController`) drives a 4-tab Material 3 Simplified Chinese UI.

**Tech Stack:** Flutter 3.50.0, Dart 3.14.0, SQLite (`sqflite ^2.4.8`, `sqflite_common_ffi ^2.4.8`), Android SDK 35 (`minSdk 24`, `targetSdk 35`, Kotlin + `com.tom-roush:pdfbox-android:2.0.27.0`), `http ^1.7.0`, `file_picker ^13.6.3`, `archive ^4.8.0`, `xml ^7.2.0`, `charset ^2.0.1`, `csv ^9.0.0`, `crypto ^3.0.8`, `shared_preferences ^2.5.6`, `wakelock_plus ^1.8.2`, `path_provider ^2.1.7`, `path ^1.9.1`, `uuid ^4.7.0`.

**Spec:** `/home/antigravity/politics_quiz_app/docs/superpowers/specs/2026-12-24-politics-quiz-apk-design.md`

## Global Constraints

- **Target platform:** Android APK (`minSdk 24` / Android 7.0+, `targetSdk 35`), Simplified Chinese (`zh-CN`) primary UI.
- **Question scope:** Multiple-choice questions ONLY (`single` 单选题 and `multiple` 多选题). No fill-in-the-blank, short answer, or essay types.
- **Text-only import:** Support `.txt`, `.md`, `.docx`, text-layer `.pdf`, `.csv`, `.json`, and direct pasted text. No image/OCR/vision pipelines; scanned PDFs with near-zero text density must surface a clear Chinese error.
- **Strict knowledge-point provenance (user requirement):** Knowledge points (`知识点`) MUST ONLY be organized and extracted from the user's own imported question bank. NEVER bundle/inject external syllabus knowledge-point catalogs into AI prompts, and NEVER perform external web searches for knowledge points. Only reuse tags already extracted from `source = 'imported'` questions.
- **AI connectivity:** Direct OpenAI-compatible `/chat/completions` calls configured by the user (presets: DeepSeek, 通义千问 DashScope, Kimi Moonshot, 智谱 BigModel, OpenAI, Custom). All bank browsing, exam generation, quiz taking, grading, and mistake review must work 100% offline.
- **No answer spoilers:** Never reveal correct answers or explanations while taking an exam; in Similar Question Studio, keep candidate answers collapsed/hidden by default unless user explicitly toggles preview per card.
- **Strict scoring:** Single choice = exact match (default 1 pt); multiple choice = exact set match (default 2 pts; partial, extra, wrong, or unanswered = 0 pts). Normalize full-width letters and unsorted letters (`ＢＡ` → `["A", "B"]`).
- **Gradle Maven mirror:** In Android `settings.gradle.kts` and `build.gradle.kts`, configure `maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2") }` BEFORE `mavenCentral()` because `repo1.maven.org` returns HTTP 429 in this build environment.
- **Data safety:** Submitted exam records embed immutable question & option-order snapshots so editing/deleting questions later never alters past scores or review screens. Unsaved practiced AI similar questions live in `questions` with `in_bank = 0`, enter `mistake_records` if wrong, stay excluded from formal bank counts/general exams, and promote in-place to `in_bank = 1` preserving history & notes.

## Review Focus

1. **GBK/GB18030 `.txt` banks & scanned `.pdf` files:** Chinese `.txt` files often use GBK encoding and users may mistakenly pick scanned image PDFs; expected behavior is clean GBK decoding without mojibake and explicit `ScannedPdfNotSupportedException` for low-text-density PDFs -> pinned in **Task 3**.
2. **Generic Politics stems with distinct options + inline multi-options + end-of-file `参考答案` with full-width letters:** Distinct questions often share「下列说法正确的是（）」; options may sit on one line and answers at the end as `1.ＢＡ`; expected behavior is accurate answer pairing, `["A","B"]` normalization, multi-choice detection, and distinct `contentHash` values -> pinned in **Task 1** and **Task 3**.
3. **Strict user-bank-only knowledge-point prompts + malformed AI JSON + mid-import cancel/failure:** AI prompts must contain ONLY modules and previously extracted user-imported knowledge points (zero external syllabus/search); fenced/trailing-comma JSON must auto-repair and retry once; mid-run failure or cancel must keep all parsed items (`aiEnriched = false` tail) in Mode 1 and persist a resumable `ImportJob` checkpoint in Mode 2 -> pinned in **Task 4**.
4. **Ephemeral (`in_bank = 0`) AI mistake lifecycle & immutable historical exam snapshots:** Wrong unsaved AI questions must appear in `mistake_records` and past exams while staying out of formal bank counts/general pools, promote seamlessly to `in_bank = 1` preserving notes/streak, and editing/deleting a bank question must not alter submitted exam snapshots -> pinned in **Task 2** and **Task 5**.
5. **Exact-match multi-choice grading under shuffled options + auto-mastery/reactivation + spoiler-free candidate selection:** Visual selections on shuffled options must map back to canonical keys before exact-set grading; reaching `autoMasterThreshold` consecutive correct answers auto-masters an active mistake while a wrong answer reactivates a mastered one; Similar Studio hides answers by default and launches only user-checked candidates -> pinned in **Task 5** and **Task 10**.

---

## File Structure Map

```
/home/antigravity/politics_quiz_app/
├── pubspec.yaml
├── android/
│   ├── settings.gradle.kts
│   ├── build.gradle.kts
│   └── app/
│       ├── build.gradle.kts
│       └── src/main/
│           ├── AndroidManifest.xml
│           └── kotlin/com/politicsquiz/app/MainActivity.kt
├── lib/
│   ├── main.dart
│   ├── models/
│   │   ├── question.dart
│   │   ├── module.dart
│   │   ├── exam.dart
│   │   ├── mistake.dart
│   │   ├── ai_similar.dart
│   │   ├── import_job.dart
│   │   └── app_settings.dart
│   ├── data/
│   │   ├── database_helper.dart
│   │   ├── sample_pack.dart
│   │   ├── question_repository.dart
│   │   ├── exam_repository.dart
│   │   ├── mistake_repository.dart
│   │   ├── session_repository.dart
│   │   ├── settings_repository.dart
│   │   └── backup_service.dart
│   ├── services/
│   │   ├── text_extractor.dart
│   │   ├── local_question_parser.dart
│   │   ├── openai_compat_client.dart
│   │   ├── ai_import_organizer.dart
│   │   ├── exam_engine.dart
│   │   └── ai_similar_service.dart
│   ├── state/
│   │   └── app_controller.dart
│   └── ui/
│       ├── theme.dart
│       ├── home_shell.dart
│       └── screens/
│           ├── quiz_home_screen.dart
│           ├── exam_taking_screen.dart
│           ├── exam_result_screen.dart
│           ├── bank_screen.dart
│           ├── import_flow_screen.dart
│           ├── question_edit_screen.dart
│           ├── mistakes_screen.dart
│           ├── mistake_detail_screen.dart
│           ├── similar_studio_screen.dart
│           └── settings_screen.dart
└── test/
    ├── models/question_model_test.dart
    ├── data/database_repositories_test.dart
    ├── services/text_extractor_test.dart
    ├── services/local_question_parser_test.dart
    ├── services/openai_compat_client_test.dart
    ├── services/ai_import_organizer_test.dart
    ├── services/exam_engine_test.dart
    ├── services/ai_similar_service_test.dart
    └── ui/app_flows_widget_test.dart
```

---

### Task 1: Flutter Project Scaffolding, Android PDFBox Bridge & Core Domain Models

**Files:**
- Create: `pubspec.yaml`, `android/settings.gradle.kts`, `android/build.gradle.kts`, `android/app/build.gradle.kts`, `android/app/src/main/AndroidManifest.xml`, `android/app/src/main/kotlin/com/politicsquiz/app/MainActivity.kt`
- Create: `lib/models/question.dart`, `lib/models/module.dart`, `lib/models/exam.dart`, `lib/models/mistake.dart`, `lib/models/ai_similar.dart`, `lib/models/import_job.dart`, `lib/models/app_settings.dart`
- Test: `test/models/question_model_test.dart`

**Interfaces:**
- Consumes: Flutter SDK (`flutter create`), `crypto`, `uuid`
- Produces:
  - Android `MethodChannel('politics_quiz/pdf')` method `extractText({'path': String}) -> Map<String, Object> {'text': String, 'pageCount': int}`
  - `enum QuestionType { single, multiple }`, `enum QuestionSource { imported, aiGenerated, builtin }`, `enum AnswerSource { provided, aiInferred, verified, missing }`
  - `class QuestionOption { final String key; final String text; }`
  - `class Question` (all SQLite fields including `inBank`, `aiEnriched`, `contentHash`, `isPlayable` getter = `options.length >= 2 && correctAnswers.isNotEmpty && answerSource != AnswerSource.missing`)
  - `List<String> normalizeAnswers(Iterable<String> raw)` and `List<String> parseAnswerString(String raw)`
  - `String computeContentHash({required QuestionType type, required String stem, required List<QuestionOption> options})`
  - `String normalizeStemForWarning(String stem)`
  - `class PoliticsModule`, `class QuestionPack`
  - `enum ExamSelectionStrategy { all, unseenFirst, unseenOnly, mistakeFirst, activeMistakesOnly }`
  - `class ExamConfig`, `class ExamItemSnapshot`, `class ExamPaper`, `class ExamScoreBreakdown`, `class TopicAccuracy`
  - `enum MistakeStatus { active, mastered }`, `class MistakeRecord`, `class MistakeFilter`
  - `enum SimilarTypePreference { matchMistakes, singleOnly, multipleOnly, mixed }`, `enum SimilarDifficulty { foundation, examLike, tricky }`
  - `class SimilarQuestionRequest`, `class SimilarCandidate`, `class AiSimilarSession`
  - `enum ImportResolution { skip, overwrite, keepBoth }`, `enum DuplicateKind { none, exactContent, stemOnly }`
  - `class ParsedCandidateQuestion`, `class ImportJob`
  - `enum AiProviderPreset { deepseek, qwen, kimi, zhipu, openai, custom }`, `class AppSettings`

- [ ] **Step 1: Initialize git repo and Flutter Android project preserving `docs/`**

Run inside `/home/antigravity/politics_quiz_app`:
```bash
git init
flutter create --org com.politicsquiz --project-name politics_quiz_app --platforms android .
```
Verify `docs/superpowers/specs/2026-12-24-politics-quiz-apk-design.md` and `docs/superpowers/plans/2026-12-24-politics-quiz-apk-plan.md` remain untouched. Configure `pubspec.yaml` with exact dependencies listed in Tech Stack and run `flutter pub get`.

- [ ] **Step 2: Configure Android Gradle mirror, SDK floors, manifest, and Kotlin PDFBox MethodChannel**

Update:
- `android/settings.gradle.kts` and `android/build.gradle.kts`: insert `maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2") }` BEFORE `mavenCentral()` in both `pluginManagement.repositories` and `allprojects.repositories`.
- `android/app/build.gradle.kts`: set `minSdk = 24`, `targetSdk = 35`, and add `implementation("com.tom-roush:pdfbox-android:2.0.27.0")` inside `dependencies {}`.
- `android/app/src/main/AndroidManifest.xml`: ensure `<uses-permission android:name="android.permission.INTERNET"/>` and `android:label="政刷通"`.
- `android/app/src/main/kotlin/com/politicsquiz/app/MainActivity.kt`: override `configureFlutterEngine`, initialize `PDFBoxResourceLoader.init(applicationContext)`, register `MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "politics_quiz/pdf")` handling `extractText` on a background thread (`Executors.newSingleThreadExecutor()`), opening `PDDocument.load(File(path))`, returning `mapOf("text" to PDFTextStripper().getText(doc), "pageCount" to doc.numberOfPages)`, closing `doc` in `finally`.

- [ ] **Step 3: Write failing model tests in `test/models/question_model_test.dart`**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:politics_quiz_app/models/question.dart';
import 'package:politics_quiz_app/models/app_settings.dart';

void main() {
  test('parseAnswerString normalizes full-width, lowercase, duplicates, and order', () {
    expect(parseAnswerString('Ｂ、ａ，A'), ['A', 'B']);
    expect(parseAnswerString(' d b c '), ['B', 'C', 'D']);
    expect(parseAnswerString(''), isEmpty);
  });

  test('computeContentHash differentiates identical generic politics stems with different options', () {
    final h1 = computeContentHash(
      type: QuestionType.single,
      stem: '下列说法正确的是（  ）',
      options: const [
        QuestionOption(key: 'A', text: '实践是认识的来源'),
        QuestionOption(key: 'B', text: '认识先于实践'),
      ],
    );
    final h2 = computeContentHash(
      type: QuestionType.single,
      stem: '下列说法正确的是（）',
      options: const [
        QuestionOption(key: 'A', text: '矛盾具有普遍性'),
        QuestionOption(key: 'B', text: '矛盾只存在于自然界'),
      ],
    );
    final h1Reordered = computeContentHash(
      type: QuestionType.single,
      stem: '下列说法正确的是()',
      options: const [
        QuestionOption(key: 'A', text: '认识先于实践'),
        QuestionOption(key: 'B', text: '实践是认识的来源'),
      ],
    );
    expect(h1, isNot(equals(h2)));
    expect(h1, equals(h1Reordered));
  });

  test('Question.isPlayable excludes missing answers or fewer than 2 options', () {
    final missingAns = Question(
      id: 'q1', packId: 'p1', type: QuestionType.single, stem: '题干',
      options: const [QuestionOption(key: 'A', text: '一'), QuestionOption(key: 'B', text: '二')],
      correctAnswers: const [], explanation: '', moduleId: 'm1',
      knowledgePoints: const [], source: QuestionSource.imported,
      answerSource: AnswerSource.missing, aiEnriched: false, inBank: true,
      contentHash: 'h', createdAt: 0, updatedAt: 0,
    );
    expect(missingAns.isPlayable, isFalse);
    expect(missingAns.copyWith(correctAnswers: ['A'], answerSource: AnswerSource.aiInferred).isPlayable, isTrue);
  });

  test('AppSettings defaults match spec values and preset URLs', () {
    final s = AppSettings.defaults();
    expect(s.defaultSingleScore, 1.0);
    expect(s.defaultMultiScore, 2.0);
    expect(s.autoMasterThreshold, 2);
    expect(s.autoNextOnSingle, isFalse);
    expect(AiProviderPreset.deepseek.defaultBaseUrl, 'https://api.deepseek.com/v1');
    expect(AiProviderPreset.qwen.defaultBaseUrl, 'https://dashscope.aliyuncs.com/compatible-mode/v1');
  });
}
```

- [ ] **Step 4: Run test to verify it fails**

Run: `flutter test test/models/question_model_test.dart`
Expected: FAIL (missing `lib/models/*` files).

- [ ] **Step 5: Implement all 7 model files in `lib/models/`**

Implement immutable data classes with `copyWith`, `toJson`/`fromJson`, `toMap`/`fromMap` in:
- `lib/models/question.dart`: `parseAnswerString` converts full-width `Ａ-Ｈ`/`ａ-ｈ` to ASCII uppercase `A-H`, deduplicates, sorts ascending. `computeContentHash` normalizes punctuation/whitespace (`（）` -> `()`), lowercases, sorts normalized option texts (independent of A/B key), joins with `type.name`, SHA-256 hex via `crypto`.
- `lib/models/module.dart`, `lib/models/exam.dart`, `lib/models/mistake.dart`, `lib/models/ai_similar.dart`, `lib/models/import_job.dart`, `lib/models/app_settings.dart` (presets: DeepSeek, 通义千问 DashScope, Kimi Moonshot, 智谱 BigModel, OpenAI, Custom).

- [ ] **Step 6: Run tests and verify they pass**

Run: `flutter test test/models/question_model_test.dart`
Expected: PASS (all tests green).

- [ ] **Step 7: Commit**

```bash
git add .
git commit -m "feat: scaffold Flutter Android project, PDFBox bridge, and core models"
```

---

### Task 2: SQLite Database Layer, Repositories, Built-In Sample Pack & JSON Backup

**Files:**
- Create: `lib/data/database_helper.dart`
- Create: `lib/data/sample_pack.dart`
- Create: `lib/data/question_repository.dart`
- Create: `lib/data/exam_repository.dart`
- Create: `lib/data/mistake_repository.dart`
- Create: `lib/data/session_repository.dart`
- Create: `lib/data/settings_repository.dart`
- Create: `lib/data/backup_service.dart`
- Test: `test/data/database_repositories_test.dart`

**Interfaces:**
- Consumes: `lib/models/*`, `sqflite`, `shared_preferences`
- Produces:
  - `DatabaseHelper.open({String? path, DatabaseFactory? factory}) -> Future<Database>` (creates all 8 tables from spec 5.5 + seeds 6 default modules `马原`/`毛中特`/`习思想`/`史纲`/`思修`/`时政` + `其他/未分类`)
  - `SamplePackData.buildPackAndQuestions(Map<String, String> moduleIdsByName) -> ({QuestionPack pack, List<Question> questions})` (12 sample MCQs marked `source = QuestionSource.builtin`, zero external syllabus lookup)
  - `QuestionRepository`:
    - `getModules()`, `addModule(String name)`, `renameModule(String id, String newName)`, `deleteModule(String id)` (reassigns orphaned questions to `其他/未分类`)
    - `getPacks()`, `createPack(QuestionPack pack)`, `deletePack(String packId)` (returns deleted count; removes linked `mistake_records` while preserving `exam_papers`)
    - `insertQuestions(List<Question> items)`, `upsertByContentHash(Question q)` (preserves existing `id` & `mistake_records` on overwrite), `updateQuestion(Question q)`, `deleteQuestion(String id)` (deletes linked `mistake_records`, never touches `exam_papers`)
    - `queryQuestions({bool inBankOnly = true, String? moduleId, String? packId, QuestionType? type, QuestionSource? source, String? statusFilter, String? knowledgePoint, String? searchQuery})`
    - `countFormalBankQuestions() -> Future<int>` (strictly `in_bank = 1`)
    - `findByContentHashes(Iterable<String> hashes) -> Future<Map<String, Question>>`
    - `findByNormalizedStems(Iterable<String> stems) -> Future<Map<String, Question>>`
    - `getImportedKnowledgePoints({String? moduleId, int limit = 80}) -> Future<List<String>>` (STRICTLY queries `source = 'imported' AND in_bank = 1` ordered by frequency; NEVER returns built-in or external catalogs)
    - `promoteToBank(String questionId, {String? packId}) -> Future<void>` (flips `in_bank = 1` in-place)
    - `verifyInferredAnswer(String questionId) -> Future<void>` (sets `answer_source = 'verified'`)
    - `countLinkedMistakesForQuestion(String id)` / `countLinkedMistakesForPack(String packId)`
  - `ExamRepository`: `savePaper(ExamPaper)`, `getPaperById(String id)`, `getInProgressPaper()`, `getSubmittedPapers({int limit = 50})`, `deletePaper(String id)`
  - `MistakeRepository`: `getByQuestionId(String qId)`, `upsertRecord(MistakeRecord)`, `queryMistakes(MistakeFilter filter)`, `countActiveAndMastered() -> Future<({int active, int mastered})>`, `getTopWeakKnowledgePoints({int limit = 3})`, `updateNote(String qId, String note)`, `cacheAiAnalysis(String qId, String analysis)`, `setStatus(String qId, MistakeStatus status)`
  - `SessionRepository`: `saveSimilarSession(AiSimilarSession)`, `getLatestSimilarSession()`, `getSimilarSessions()`, `saveImportJob(ImportJob)`, `getActiveImportJob()`, `deleteImportJob(String id)`
  - `SettingsRepository`: `load()`, `save(AppSettings)`
  - `BackupService`: `exportAllToJson() -> Future<String>`, `restoreFromJson(String jsonStr, {required bool overwrite}) -> Future<({int questions, int mistakes, int exams})>`

- [ ] **Step 1: Write failing repository & backup tests in `test/data/database_repositories_test.dart`**

Include tests using `sqfliteFfiInit()` + `databaseFactoryFfi` + `inMemoryDatabasePath`:
1. Default 6 politics modules + `其他/未分类` seeded; custom module add/rename/delete reassigns questions to `其他/未分类`.
2. Ephemeral AI question (`in_bank = 0`): excluded from `countFormalBankQuestions()` and `queryQuestions(inBankOnly: true)`, enters `mistake_records` with note, and `promoteToBank(id)` flips `in_bank = 1` in-place preserving `wrongCount` and `note`.
3. `getImportedKnowledgePoints()` returns ONLY tags extracted from `source = 'imported'` questions, ignoring `source = 'builtin'` and `source = 'ai_generated'`.
4. `upsertByContentHash` updates explanation/tags on existing question ID without wiping its `mistake_records`.
5. Deleting a question/pack removes linked `mistake_records` while `exam_papers` stays intact.
6. `BackupService.exportAllToJson()` -> clear DB -> `restoreFromJson(..., overwrite: true)` restores all modules, packs, questions, mistakes, and submitted exams identically.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/data/database_repositories_test.dart`
Expected: FAIL (missing `lib/data/*`).

- [ ] **Step 3: Implement `database_helper.dart`, `sample_pack.dart`, all 5 repositories, and `backup_service.dart`**

Create all 8 tables matching Spec Section 5.5 with indices on `questions(content_hash)`, `questions(in_bank, module_id)`, `mistake_records(status, wrong_count)`, and `exam_papers(status, created_at)`. Make `SamplePackData` contain 12 concise, accurate Chinese Politics MCQs (6 single + 6 multiple across the 6 modules) tagged `source = QuestionSource.builtin`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/data/database_repositories_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/data test/data
git commit -m "feat: implement SQLite schema, repositories, sample pack, and JSON backup"
```

---

### Task 3: Multi-Format Text Extractor & Local Rule-Based Politics MCQ Pre-Parser

**Files:**
- Create: `lib/services/text_extractor.dart`
- Create: `lib/services/local_question_parser.dart`
- Test: `test/services/text_extractor_test.dart`
- Test: `test/services/local_question_parser_test.dart`

**Interfaces:**
- Consumes: `lib/models/question.dart`, `lib/models/import_job.dart`, `archive`, `xml`, `charset`, `csv`
- Produces:
  - `class ScannedPdfNotSupportedException implements Exception`
  - `abstract class PdfTextBridge { Future<({String text, int pageCount})> extractText(String path); }`
  - `class MethodChannelPdfTextBridge implements PdfTextBridge` (calls `MethodChannel('politics_quiz/pdf')`)
  - `class TextExtractor`:
    - `TextExtractor({PdfTextBridge? pdfBridge})`
    - `Future<String> extractFromBytes({required String fileName, required Uint8List bytes})` (for `.txt`, `.md`, `.docx`, `.csv`, `.json`)
    - `Future<String> extractFromFilePath(String path)` (adds `.pdf` with low-density check: if `pageCount > 0 && trimmedNonWhitespaceChars / pageCount < 20`, throw `ScannedPdfNotSupportedException`)
    - `List<ParsedCandidateQuestion>? tryExtractStructuredRows({required String fileName, required Uint8List bytes})` (fast direct mapping for `.csv`/`.json` with flexible Chinese/English column names)
  - `class LocalParseResult { final List<ParsedCandidateQuestion> questions; final double confidence; final bool recommendAiDirectParse; }`
  - `class LocalQuestionParser`:
    - `LocalParseResult parse(String rawText)`

- [ ] **Step 1: Write failing extractor and parser tests**

In `test/services/text_extractor_test.dart`:
- Decodes UTF-8 and GBK-encoded `.txt` bytes cleanly (encode Chinese politics question using `gbk.encode(...)` from `package:charset/charset.dart` and verify lossless decode).
- Builds a minimal valid `.docx` ZIP in memory with `word/document.xml` paragraphs and verifies paragraph-separated Chinese text extraction.
- Uses a fake `PdfTextBridge` returning 5 pages with only 12 chars of text and verifies `ScannedPdfNotSupportedException` is thrown; verifies valid text-layer PDF returns extracted text.
- Parses `.csv` and `.json` structured banks directly into `ParsedCandidateQuestion` list.

In `test/services/local_question_parser_test.dart`:
- Parses mixed section headers (`一、单项选择题`, `二、多项选择题`), inline answers (`【答案】A`, `答案：ＢＤ`), single-line multi-options (`A. 甲  B. 乙  C. 丙  D. 丁`), and parenthesized stem answers (`（ C ）`).
- Parses end-of-document `参考答案` block (`1.A 2.ＢＣ 3.D` and `1. A 解析：...`) and pairs answers/explanations back onto numbered questions.
- Detects low confidence (`recommendAiDirectParse == true`) on unstructured raw notes lacking A/B/C/D options.
- Keeps two distinct questions that share identical generic stem「下列说法正确的是（）」as two separate parsed candidates with distinct `contentHash`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `flutter test test/services/text_extractor_test.dart test/services/local_question_parser_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `text_extractor.dart` and `local_question_parser.dart`**

Implement:
- `text_extractor.dart`: UTF-8 with BOM strip -> fallback `gbk.decode` (`charset` package); `.docx` via `ZipDecoder().decodeBytes` + `XmlDocument.parse` iterating `<w:p>` elements and concatenating descendant `<w:t>` text; `.pdf` density threshold `< 20` non-whitespace chars/page throwing `ScannedPdfNotSupportedException`; `.csv` via `CsvDecoder` and `.json` accepting list or `{"questions": [...]}`.
- `local_question_parser.dart`: tracks current section type hint (`单选`/`多选`), extracts end-of-text answer-key section when present (regex matching `参考答案|答案与解析|答案解析`), splits numbered questions, splits options even when multiple options sit on one line, normalizes answers via `parseAnswerString`, infers `QuestionType.multiple` whenever `answers.length > 1` or section/tag says `多选`, computes `confidence` and sets `recommendAiDirectParse = questions.isEmpty || (rawText.length > 400 && questions.length < 2) || validOptionRatio < 0.6`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/services/text_extractor_test.dart test/services/local_question_parser_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/services/text_extractor.dart lib/services/local_question_parser.dart test/services/text_extractor_test.dart test/services/local_question_parser_test.dart
git commit -m "feat: add multi-format text extractor and local Chinese MCQ pre-parser"
```

---

### Task 4: OpenAI-Compatible Client & Hybrid AI Import Organizer

**Files:**
- Create: `lib/services/openai_compat_client.dart`
- Create: `lib/services/ai_import_organizer.dart`
- Test: `test/services/openai_compat_client_test.dart`
- Test: `test/services/ai_import_organizer_test.dart`

**Interfaces:**
- Consumes: `lib/models/*`, `lib/data/question_repository.dart`, `lib/data/session_repository.dart`, `lib/services/local_question_parser.dart`, `http`
- Produces:
  - `class AiClientException implements Exception { final String message; final int? statusCode; }`
  - `class OpenAiCompatClient`:
    - `OpenAiCompatClient({http.Client? httpClient})`
    - `Future<String> chatCompletion({required AppSettings settings, required String systemPrompt, required String userPrompt, double temperature = 0.2})`
    - `Future<dynamic> chatJson({required AppSettings settings, required String systemPrompt, required String userPrompt, double temperature = 0.2})` (extracts JSON even inside markdown fences, strips trailing commas, retries once with explicit JSON-only correction reminder if parsing fails)
    - `Future<({bool ok, String message, int latencyMs})> testConnection(AppSettings settings)`
  - `class ImportProgress { final int processed; final int total; final String stage; final bool usedAiDirectMode; }`
  - `class ImportPreviewResult { final List<ParsedCandidateQuestion> candidates; final int enrichedCount; final int unenrichedCount; final String? warningMessage; final String? resumableJobId; }`
  - `class ImportCancellationToken { void cancel(); bool get isCancelled; }`
  - `class AiImportOrganizer`:
    - `AiImportOrganizer({required LocalQuestionParser localParser, required OpenAiCompatClient aiClient, required QuestionRepository questionRepo, required SessionRepository sessionRepo})`
    - `Future<ImportPreviewResult> organizeText({required String sourceName, required String rawText, required AppSettings settings, bool forceAiDirect = false, bool useAi = true, ImportCancellationToken? cancelToken, void Function(ImportProgress)? onProgress})`
    - `Future<ImportPreviewResult> resumeImportJob({required ImportJob job, required AppSettings settings, ImportCancellationToken? cancelToken, void Function(ImportProgress)? onProgress})`
    - `Future<({int enriched, int failed})> enrichExistingQuestions({required List<Question> questions, required AppSettings settings, ImportCancellationToken? cancelToken, void Function(ImportProgress)? onProgress})`
    - `Future<List<ParsedCandidateQuestion>> annotateDuplicates(List<ParsedCandidateQuestion> candidates)` (sets `duplicateKind`: `exactContent` via `contentHash` -> default `ImportResolution.skip`, `stemOnly` -> `ImportResolution.keepBoth` with non-blocking warning)

- [ ] **Step 1: Write failing AI client and hybrid organizer tests**

In `test/services/openai_compat_client_test.dart`:
- Strips ````json ... ```` markdown fences and repairs trailing commas cleanly.
- Retries once when first HTTP response returns non-JSON prose and succeeds on second valid JSON response.
- Normalizes trailing slash on `baseUrl` (`https://api.deepseek.com/v1/` -> `.../chat/completions`) and sends `Authorization: Bearer <key>`.
- `testConnection` surfaces clear Chinese diagnostics for HTTP 401 and missing API key.

In `test/services/ai_import_organizer_test.dart`:
- **Mode 1 prompt purity test (Review Focus #3)**: Captures outgoing HTTP request body and asserts: (a) existing `imported` knowledge points from DB appear in prompt; (b) `builtin` sample knowledge points do NOT leak into prompt; (c) prompt explicitly instructs AI to extract knowledge points ONLY from the provided question text and reuse existing user-bank tags without external syllabus injection.
- **Mode 1 mid-run failure / cancel preservation**: With 25 locally parsed questions (batch size 12 -> 3 batches), mock HTTP succeeds on batch 1 and fails (500) on batch 2; verifies all 25 questions are returned in preview — batch 1 has `aiEnriched == true`, batches 2–3 retain local parse with `aiEnriched == false` and zero lost questions.
- **Mode 1 AI-inferred answer tagging**: Missing answer inferred by AI gets `answerSource == AnswerSource.aiInferred`; provided answer stays `AnswerSource.provided`.
- **Mode 2 chunked AI parse & checkpoint resume**: Unstructured 5000-char text splits into chunks, cancels after chunk 1, saves `ImportJob` in DB (`completedChunks == 1`), then `resumeImportJob` processes chunk 2, deduplicates overlap by `contentHash`, and clears the job on completion.
- **Duplicate annotation**: Exact `contentHash` match sets `DuplicateKind.exactContent` + `ImportResolution.skip`; same stem with different options sets `DuplicateKind.stemOnly` + `ImportResolution.keepBoth` (non-blocking).

- [ ] **Step 2: Run tests to verify they fail**

Run: `flutter test test/services/openai_compat_client_test.dart test/services/ai_import_organizer_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `openai_compat_client.dart` and `ai_import_organizer.dart`**

Key exact rules:
- Batch size in Mode 1 = 12 questions.
- Chunk size in Mode 2 = 2400 chars with 200-char overlap, cutting on newline boundaries where possible.
- Knowledge-point instruction in system prompt: `"知识点(knowledgePoints)必须严格只从题目自身内容提炼，并优先复用下方列出的用户已有题库知识点名称；严禁引入外部考纲或搜索补充未在题库中出现的知识点。"`.
- If `settings.apiKey.trim().isEmpty` or `useAi == false`, gracefully run local-only parse without HTTP calls.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/services/openai_compat_client_test.dart test/services/ai_import_organizer_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/services/openai_compat_client.dart lib/services/ai_import_organizer.dart test/services/openai_compat_client_test.dart test/services/ai_import_organizer_test.dart
git commit -m "feat: add OpenAI-compatible client and hybrid AI import organizer"
```

---

### Task 5: Exam Generation, Strict Grading Engine & Mistake State Machine

**Files:**
- Create: `lib/services/exam_engine.dart`
- Test: `test/services/exam_engine_test.dart`

**Interfaces:**
- Consumes: `lib/models/*`, `lib/data/question_repository.dart`, `lib/data/exam_repository.dart`, `lib/data/mistake_repository.dart`
- Produces:
  - `class GeneratedExamResult { final ExamPaper paper; final String? notice; }`
  - `class ExamSubmissionResult { final ExamPaper submittedPaper; final ExamScoreBreakdown breakdown; final List<String> wrongQuestionIds; final List<String> newlyMasteredQuestionIds; }`
  - `class ExamEngine`:
    - `ExamEngine({required QuestionRepository questionRepo, required ExamRepository examRepo, required MistakeRepository mistakeRepo})`
    - `Future<GeneratedExamResult> generateSimulationExam({required AppSettings settings, Random? random})` (16 single × `defaultSingleScore` + 17 multi × `defaultMultiScore`, gracefully scales to available playable formal bank questions with Chinese `notice`)
    - `Future<GeneratedExamResult> generateCustomExam({required ExamConfig config, required String title, Random? random})` (excludes unplayable/`missing`-answer questions; formal bank for general strategies, includes `in_bank = 0` active mistakes when strategy is `activeMistakesOnly` or `mistakeFirst`; builds immutable `ExamItemSnapshot` with optional shuffled `optionOrder`)
    - `Future<ExamPaper> createPaperFromQuestions({required String title, required List<Question> questions, required AppSettings settings, bool shuffleQuestions = false, bool shuffleOptions = false, Random? random})` (used for Redo Selected Mistakes & Selected AI Similar Questions)
    - `ExamScoreBreakdown gradeSnapshots(ExamPaper paper)` (pure grading function mapping user's visual/canonical answers cleanly against `ExamItemSnapshot.correctAnswers`)
    - `Future<ExamSubmissionResult> submitExam({required ExamPaper paper, required AppSettings settings})` (grades, persists `status = submitted`, updates `mistake_records`: wrong/unanswered -> `wrongCount + 1`, `correctStreak = 0`, `status = active`; active mistake answered right -> `correctStreak + 1`, auto-masters when `autoMasterThreshold > 0 && streak >= autoMasterThreshold`)

- [ ] **Step 1: Write failing exam engine tests in `test/services/exam_engine_test.dart`**

Tests must verify:
1. Simulation exam selects up to 16 single + 17 multi from playable formal bank only (`in_bank = 1`, `answerSource != missing`), and emits a non-null scaling notice when bank has fewer (e.g., 6 single + 6 multi -> 12-question paper with maxScore 18.0).
2. Shuffled option grading (Review Focus #5): when `optionOrder` permutes `['A','B','C','D']` to `['C','A','D','B']`, user selecting visual options corresponding to original `['A','B']` receives full 2 points; selecting only `['A']` (partial), `['A','B','C']` (extra), or unanswered all score 0 points.
3. Mistake state machine (Review Focus #5): wrong answer creates `MistakeRecord(wrongCount: 1, status: active)`; answering right once sets `correctStreak: 1` (still `active` when threshold=2); answering right a second time sets `status: mastered` and includes ID in `newlyMasteredQuestionIds`; answering wrong again reactivates to `status: active`, `wrongCount: 2`, `correctStreak: 0`; setting `autoMasterThreshold = 0` (manual only) never auto-masters.
4. Historical immutability (Review Focus #4): after submitting an exam, mutating the bank question's stem/answer or deleting the question leaves `examRepo.getPaperById(paper.id)` snapshots, score, and review completely unchanged.
5. Ephemeral (`in_bank = 0`) mistake eligibility: an `in_bank = 0` question answered wrong enters `mistake_records` and IS included when generating an `ExamSelectionStrategy.activeMistakesOnly` exam, while remaining excluded from `ExamSelectionStrategy.all`.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/services/exam_engine_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `lib/services/exam_engine.dart`**

Store user answers keyed by `questionId` using the **canonical original option keys** (UI displays options in `snapshot.optionOrder` order and maps tap back to `option.key`), so option shuffling never corrupts answer comparison or mistake history display.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/services/exam_engine_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/services/exam_engine.dart test/services/exam_engine_test.dart
git commit -m "feat: implement exam generation, strict MCQ grading, and mistake state machine"
```

---

### Task 6: AI Similar-Question Service & Local Same-Topic Matcher

**Files:**
- Create: `lib/services/ai_similar_service.dart`
- Test: `test/services/ai_similar_service_test.dart`

**Interfaces:**
- Consumes: `lib/models/*`, `lib/data/question_repository.dart`, `lib/data/mistake_repository.dart`, `lib/data/session_repository.dart`, `lib/services/openai_compat_client.dart`, `lib/services/exam_engine.dart`
- Produces:
  - `class AiSimilarService`:
    - `AiSimilarService({required OpenAiCompatClient aiClient, required QuestionRepository questionRepo, required MistakeRepository mistakeRepo, required SessionRepository sessionRepo, required ExamEngine examEngine})`
    - `Future<AiSimilarSession> generateSimilarQuestions({required SimilarQuestionRequest request, required AppSettings settings})` (passes selected source wrong questions + user's last wrong choices + their knowledge points + user requirements to AI; strictly NO external search; persists & returns `AiSimilarSession` with `SimilarCandidate` list)
    - `Future<List<SimilarCandidate>> findLocalUnpracticedSimilar({required List<Question> sourceQuestions, required List<String> targetKnowledgePoints, int limit = 20})` (zero-API matcher ranking unpracticed playable formal bank questions by: exact KP overlap count * 10 + substring/fuzzy KP overlap * 4 + same module * 2, excluding source questions)
    - `Future<ExamPaper> startPracticeFromSelectedCandidates({required List<SimilarCandidate> selectedCandidates, required bool saveAiToBank, required AppSettings settings})` (for local bank candidates uses existing `Question`; for AI candidates inserts into `questions` with `source = aiGenerated` and `inBank = saveAiToBank`; creates a single `ExamPaper` via `ExamEngine.createPaperFromQuestions`)
    - `Future<String> generateAndCacheDeepAnalysis({required Question question, required MistakeRecord? mistake, required AppSettings settings})` (calls AI to dissect misconception & distracting options, caches in `mistake_records.ai_deep_analysis`)

- [ ] **Step 1: Write failing tests in `test/services/ai_similar_service_test.dart`**

Tests must verify:
1. `generateSimilarQuestions` sends source question stems, user's last wrong choices, target knowledge points, and custom user prompt (`专攻易混概念`), parses structured candidates (`targetKnowledgePoint`, `similarityReason`, normalized `correctAnswers`), and saves `AiSimilarSession` to DB.
2. `findLocalUnpracticedSimilar` ranks an exact-KP unpracticed bank question above a same-module-only question, excludes already-practiced questions and source questions, and excludes `missing`-answer questions.
3. `startPracticeFromSelectedCandidates(saveAiToBank: false)` persists selected AI candidates with `inBank == false` (so `countFormalBankQuestions()` stays unchanged) and returns an `ExamPaper` containing ONLY the checked candidates; when `saveAiToBank: true`, inserts them with `inBank == true` under an AI-generated pack.
4. `generateAndCacheDeepAnalysis` caches explanation in `mistake_records.ai_deep_analysis`.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/services/ai_similar_service_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `lib/services/ai_similar_service.dart`**

Ensure prompt requests strict JSON array/object with `type` (`single`/`multiple`), `stem`, `options` (`[{key, text}]`), `correctAnswers`, `explanation`, `moduleName`, `targetKnowledgePoint`, `similarityReason`, and instructs AI to stay anchored strictly to the provided mistake questions & their knowledge points.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/services/ai_similar_service_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/services/ai_similar_service.dart test/services/ai_similar_service_test.dart
git commit -m "feat: implement AI similar-question studio service and local same-topic matcher"
```

---

### Task 7: App Controller, Material 3 Theme & Core Quiz Flow UI (Home, Exam Taking, Result/Review)

**Files:**
- Create: `lib/state/app_controller.dart`
- Create: `lib/ui/theme.dart`
- Create: `lib/ui/home_shell.dart`
- Create: `lib/ui/screens/quiz_home_screen.dart`
- Create: `lib/ui/screens/exam_taking_screen.dart`
- Create: `lib/ui/screens/exam_result_screen.dart`
- Modify: `lib/main.dart`

**Interfaces:**
- Consumes: All `lib/models/*`, `lib/data/*`, `lib/services/*`
- Produces:
  - `class AppController extends ChangeNotifier` exposing all repositories/services, `settings`, `modules`, `formalBankCount`, `activeMistakeCount`, `masteredMistakeCount`, `totalAnsweredCount`, `recentAccuracy`, `inProgressPaper`, `recentPapers`, `activeImportJob`, `refreshDashboard()`, `updateSettings(AppSettings)`, `seedSamplePackIfEmpty()`
  - `class PoliticsQuizApp extends StatelessWidget` (accepts injectable `AppController` for widget tests!)
  - `HomeShell` (4-tab `NavigationBar`: `刷题`, `题库`, `错题本`, `设置` — temporarily links stub placeholders for Tabs 2–4 until Tasks 8–9 wire the real screens)
  - `QuizHomeScreen`, `ExamTakingScreen(paperId: String)`, `ExamResultScreen(paperId: String, newlyMasteredIds: List<String>)`

- [ ] **Step 1: Implement `app_controller.dart`, `theme.dart`, and `main.dart`**

`theme.dart`: Clean Material 3 Chinese academic aesthetic (deep crimson-indigo seed `#9B1C2E` or academic navy `#1E3A5F`, warm off-white surface `#FAF9F6` in light mode + comfortable dark mode, clear badges for `单选` teal vs `多选` indigo, `错题` coral red, `正确` emerald green). `main.dart`: initializes SQLite, seeds built-in sample pack on very first launch (if DB has 0 packs), wraps `PoliticsQuizApp`.

- [ ] **Step 2: Implement `home_shell.dart` and `quiz_home_screen.dart`**

`QuizHomeScreen`:
- Dashboard card: 正式题库总量、待攻克错题、累计刷题、近5次正确率.
- Resumable banner if `controller.inProgressPaper != null` (`继续上次未完成的试卷`).
- Primary CTAs:「政治仿真卷（16单选+17多选）」and「自定义出卷」(bottom sheet/modal choosing pack/module/knowledge point/strategy/verified-only/single & multi counts/scores/shuffle options).
- Recent exam attempts list -> tap opens `ExamResultScreen`.

- [ ] **Step 3: Implement `exam_taking_screen.dart`**

- Completely spoiler-free: NEVER renders `correctAnswers` or `explanation`.
- Clear `单选` (radio selection, honors `settings.autoNextOnSingle`) vs `多选` (multi-toggle checkbox, never auto-next) cards rendered in `snapshot.optionOrder` order.
- Elapsed timer, flag (`标记存疑`) toggle, bottom Answer Sheet (`答题卡`) grid modal showing answered/unanswered/flagged states with instant jump.
- Auto-persists answers, flags, and elapsed seconds on every selection / page switch.
- Submit button checks unanswered count; if > 0, shows confirmation dialog (`还有 N 题未作答，确认交卷吗？` -> `去检查` / `仍然交卷`), then calls `examEngine.submitExam` and navigates with `pushReplacement` to `ExamResultScreen`.

- [ ] **Step 4: Implement `exam_result_screen.dart`**

- Score hero card (`得分 / 满分`, accuracy %, single vs multi breakdown, elapsed time).
- Newly mastered mistakes celebratory banner when `newlyMasteredIds.isNotEmpty`.
- Module & knowledge-point accuracy horizontal progress bars highlighting weakest areas.
- Filter tabs: `全部题目` / `仅看错题 (N)` / `存疑题`.
- Review cards show user choice vs correct answer, explanation, `AI推断答案，建议复核` badge + one-tap verify button, mistake note quick edit, `AI 深度拆解易错点` button, and if `inBank == false` a one-tap `保存到正式题库` button.
- Sticky bottom CTA when there are wrong questions: `针对本次错题，AI 整理类似题`.

- [ ] **Step 5: Run `flutter analyze` to verify zero errors**

Run: `flutter analyze`
Expected: `No issues found!`

- [ ] **Step 6: Commit**

```bash
git add lib/main.dart lib/state lib/ui
git commit -m "feat: add AppController, theme, and core exam home/taking/result screens"
```

---

### Task 8: Question Bank, Hybrid Import Flow & Question Editor Screens

**Files:**
- Create: `lib/ui/screens/bank_screen.dart`
- Create: `lib/ui/screens/import_flow_screen.dart`
- Create: `lib/ui/screens/question_edit_screen.dart`
- Modify: `lib/ui/home_shell.dart` (wire `BankScreen` into Tab 2)

**Interfaces:**
- Consumes: `AppController`, `TextExtractor`, `AiImportOrganizer`, `QuestionRepository`, `wakelock_plus`, `file_picker`
- Produces:
  - `BankScreen`
  - `ImportFlowScreen({ImportJob? resumeJob, bool initialPasteMode = false})`
  - `QuestionEditScreen({required Question question})`

- [ ] **Step 1: Implement `bank_screen.dart`**

- Top actions: `导入文件` (opens `FilePicker.platform.pickFiles` for `txt/md/docx/pdf/csv/json`) and `粘贴文字` (opens `ImportFlowScreen(initialPasteMode: true)`).
- Resumable banner if `controller.activeImportJob != null` (`继续未完成的导入`).
- Horizontal module filter chips (with gear/add button opening custom module manager: add, rename, delete non-system modules).
- Filter bar: Type (`全部/单选/多选`), Source (`全部/导入/AI生成/示例`), Status (`全部/未AI整理/待复核答案/缺答案`), Knowledge-point filter dropdown (populated from bank), keyword search.
- Batch actions menu: `管理导入批次` (delete pack with linked-mistake warning) & `AI 补全未整理/缺答案题` (runs `aiImportOrganizer.enrichExistingQuestions` with progress dialog & cancel button).
- Question list cards with status badges (`AI推断待复核`, `缺答案`, `未AI整理`) -> tap opens `QuestionEditScreen`.

- [ ] **Step 2: Implement `import_flow_screen.dart`**

- Intake stage: file summary or multi-line paste text box, toggle `启用 AI 智能分类与补全解析` (disabled with hint if API key empty, allowing local-only import), optional `强制 AI 分段解析（适合杂乱排版）` toggle, pack name input, `开始整理` button.
- Processing stage: enables `WakelockPlus.enable()` (and always calls `WakelockPlus.disable()` in `finally`), displays live progress bar (`已整理 X / Y 题`, current stage), and `取消并保留已整理题目` button.
- Preview stage:
  - Summary banner (单选 X 道 / 多选 Y 道 / 精确重复 D 道 / 异常需处理 E 道).
  - Global duplicate policy switcher (`跳过重复` / `覆盖更新已有题` / `仍作为新题导入`) + per-item override.
  - Non-blocking `仅题干相似（选项不同）` badge.
  - Hard validation blocker for items with `< 2` options (highlighted red with quick `编辑` or `排除` buttons; `确认入库` ignores excluded or requires fixing blocked items).
  - Soft warnings for `缺答案` and `AI推断答案`.
  - `确认入库` persists pack + questions (`insertQuestions` / `upsertByContentHash`), refreshes dashboard, pops with summary SnackBar.

- [ ] **Step 3: Implement `question_edit_screen.dart` and wire `BankScreen` into `HomeShell`**

- Full form to edit stem, type (`单选`/`多选`), dynamic option list (add/remove options A–H), answer toggle checkboxes/radios, explanation, module selector, comma/chip-based knowledge points.
- If `answerSource == AnswerSource.aiInferred`, prominent top banner with one-tap `确认答案无误` button.
- Delete button queries `countLinkedMistakesForQuestion` and shows confirmation dialog (`将同时移除关联错题记录，但保留历史试卷成绩单`).

- [ ] **Step 4: Run `flutter analyze`**

Run: `flutter analyze`
Expected: `No issues found!`

- [ ] **Step 5: Commit**

```bash
git add lib/ui/home_shell.dart lib/ui/screens/bank_screen.dart lib/ui/screens/import_flow_screen.dart lib/ui/screens/question_edit_screen.dart
git commit -m "feat: implement question bank, hybrid import preview, and editor screens"
```

---

### Task 9: Mistake Notebook, AI Similar-Question Studio & Settings Screens

**Files:**
- Create: `lib/ui/screens/mistakes_screen.dart`
- Create: `lib/ui/screens/mistake_detail_screen.dart`
- Create: `lib/ui/screens/similar_studio_screen.dart`
- Create: `lib/ui/screens/settings_screen.dart`
- Modify: `lib/ui/home_shell.dart` (wire `MistakesScreen` & `SettingsScreen`)
- Modify: `lib/ui/screens/exam_result_screen.dart` (wire CTA button to `SimilarStudioScreen`)

**Interfaces:**
- Consumes: `AppController`, `AiSimilarService`, `BackupService`, `OpenAiCompatClient`, `ExamEngine`
- Produces:
  - `MistakesScreen`
  - `MistakeDetailScreen({required String questionId})`
  - `SimilarStudioScreen({List<String> initialMistakeQuestionIds = const [], List<String> initialKnowledgePoints = const []})`
  - `SettingsScreen`

- [ ] **Step 1: Implement `mistakes_screen.dart` and `mistake_detail_screen.dart`**

- `MistakesScreen`: header stats (待攻克 / 已掌握 / Top 3 高频薄弱知识点 chips — tapping a weak KP chip filters or opens Similar Studio); filter chips (状态 / 模块 / 排序：出错次数降序 vs 最近出错); multi-select toggle mode showing bottom action bar: `重做选中错题 (N)` and `AI 整理类似题 (N)`. Cards display `AI临时题` tag when `question.inBank == false`.
- `MistakeDetailScreen`: full question & options highlighting `lastWrongChoices` (red) vs `correctAnswers` (green), explanation, persistent personal note TextField with save button, `AI 深度拆解易错点` button (displays & caches `aiDeepAnalysis`), `标记已掌握 / 重新激活` toggle, and one-tap `保存到正式题库` button when `inBank == false`.

- [ ] **Step 2: Implement `similar_studio_screen.dart`**

- Top section: source mistakes / weak knowledge points chips (removable/selectable).
- Requirement form: count selector (`3 / 5 / 10 / 15`), type preference (`自动匹配错题 / 仅单选 / 仅多选 / 混合`), difficulty (`夯实基础 / 贴近真题 / 易混拔高`), multi-select quick chips (`专攻易混概念`, `强化多选干扰项`, `换角度考查`, `结合时政材料`), free-text prompt field, `生成类似题` button (and `再生成一批` once generated).
- Dual-tab candidate area:
  - Tab 1: `AI 生成类似题` (persisted via `sessionRepo.getLatestSimilarSession()` so tab switches don't lose results).
  - Tab 2: `题库同考点未做题` (loaded locally via `aiSimilarService.findLocalUnpracticedSimilar`, zero API cost).
- Candidate checklist (spoiler-free!): checkbox per card (default all checked + 全选/全不选), badges (`单选`/`多选`, `AI生成`/`题库匹配`), `对应考点` & `相似说明`, stem & options; **answer & explanation strictly hidden until user taps `预览答案` on that card**.
- Sticky bottom bar: checkbox `同时将选中的 AI 题保存到正式题库` (default unchecked, respecting `in_bank = 0` ephemeral lifecycle) + primary button `开始做选中的题 (N)` -> calls `aiSimilarService.startPracticeFromSelectedCandidates` -> navigates to `ExamTakingScreen`.

- [ ] **Step 3: Implement `settings_screen.dart` and wire all remaining routes in `HomeShell` and `ExamResultScreen`**

- AI API section: preset chips (DeepSeek / 通义千问 / Kimi / 智谱 / OpenAI / 自定义) auto-populating Base URL & default model; Base URL, masked API Key (with show/hide eye icon), Model Name, Timeout (seconds) fields; `保存配置` and `测试连接` button showing success latency or clear error message.
- Exam & Mistake preferences: default single/multi scores, `单选作答后自动跳下一题` switch, `默认打乱选项顺序` switch, `错题自动掌握阈值` segmented selector (`1次 / 2次 / 3次 / 仅手动`).
- Data management: `导出 JSON 备份` (saves via `FilePicker.platform.saveFile` with fallback to app documents path dialog), `从 JSON 恢复备份` (file picker + confirm dialog choosing 合并导入 or 清空覆盖), `重新导入内置示例题库`.

- [ ] **Step 4: Run `flutter analyze`**

Run: `flutter analyze`
Expected: `No issues found!`

- [ ] **Step 5: Commit**

```bash
git add lib/ui
git commit -m "feat: implement mistake notebook, AI similar-question studio, and settings screens"
```

---

### Task 10: End-to-End Widget Tests, Full Verification & Release APK Packaging

**Files:**
- Create: `test/ui/app_flows_widget_test.dart`
- Verify: `build/app/outputs/flutter-apk/app-release.apk`

**Interfaces:**
- Consumes: `PoliticsQuizApp`, `AppController`, all services/repositories with `sqflite_common_ffi` and fake `http.Client`
- Produces: Passing full test suite + installable Release Android `.apk`

- [ ] **Step 1: Write end-to-end widget tests in `test/ui/app_flows_widget_test.dart`**

Cover three complete user journeys on an in-memory SQLite DB with a mocked OpenAI HTTP client:
1. **Paste Import Flow**: Switch to `题库` -> tap `粘贴文字` -> paste 2 Chinese politics MCQs (1 single + 1 multi) -> run local parse -> preview shows 2 questions -> tap `确认入库` -> verify formal bank count increased by 2.
2. **Exam Taking, Spoiler Check, Submit & Mistake Capture**: From `刷题` -> launch exam -> verify answer/explanation text is NOT rendered during exam -> answer 1 question right and 1 question wrong (or leave 1 unanswered and verify confirmation dialog appears) -> submit -> verify `ExamResultScreen` displays score and wrong annotation -> switch to `错题本` -> verify the wrong question appears in active mistakes.
3. **AI Similar Studio Spoiler-Free Selection & Ephemeral Promotion (Review Focus #5)**: From Mistake Detail / Exam Result -> open `SimilarStudioScreen` -> enter requirement -> tap `生成类似题` (mock returns 2 AI candidates) -> verify answers/explanations are NOT visible by default -> uncheck candidate #2 -> tap `开始做选中的题 (1)` -> verify quiz has strictly 1 question -> deliberately answer wrong & submit -> verify formal bank count did NOT increase (`in_bank = 0`) while mistake appears in `错题本` with `AI临时题` badge -> tap `保存到正式题库` -> verify formal bank count increases by 1 and mistake record/notes remain intact.

- [ ] **Step 2: Run full test suite and static analysis**

Run:
```bash
flutter analyze
flutter test
```
Expected: `flutter analyze` reports `No issues found!`, `flutter test` reports 100% PASS across all unit and widget tests.

- [ ] **Step 3: Build Android Release APK and verify output artifact**

Run:
```bash
flutter build apk --release
ls -lh build/app/outputs/flutter-apk/app-release.apk
```
Expected: Exit code 0, non-empty `build/app/outputs/flutter-apk/app-release.apk` produced (verify APK zip integrity with `unzip -t build/app/outputs/flutter-apk/app-release.apk | tail -n 5` and check Android manifest/classes are present).

- [ ] **Step 4: Commit final verified test suite and any build tweaks**

```bash
git add .
git commit -m "test: add end-to-end widget tests and verify release APK build"
```
