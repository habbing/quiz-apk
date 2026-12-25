# 直接导入错题本功能 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在错题本中新增「导入错题文件」和「粘贴错题」入口，复用现有混合解析与 AI 整理流水线，默认仅写入错题本（`in_bank = 0`）并支持预览页一键切换「同时加入正式题库」。

**Architecture:** 先在数据与整理层补齐不降级正式题的 `upsertByContentHash` 保护、`MistakeRepository.recordImportedMistakes` 幂等入账/重激活逻辑及 `AiImportOrganizer` 全库（含 `in_bank = 0`）查重参数；随后抽离共享文件导入启动器 `import_file_launcher.dart` 并在 `ImportFlowScreen` 上增加 `targetMistakeBook` 模式；最后在 `MistakesScreen`、`MistakeDetailScreen` 和 `ExamResultScreen` 接入入口、来源区分徽章（`仅错题本` vs `AI临时题`）和详情页编辑能力。

**Tech Stack:** Flutter 3.50 / Dart 3.14、`sqflite` + `sqflite_common_ffi`、`file_picker ^13.6.3`（静态 API）、`path_provider`、`flutter_test`。

**Spec:** `docs/superpowers/specs/2026-12-24-import-mistakes-design.md`

## Global Constraints

- 纯文字、纯选择题（单选/多选），不新增图片/OCR 识图。
- 不改变 SQLite 表结构（复用现有 8 张表与 `questions.in_bank` 字段）。
- 知识点严格仅从用户导入题库中提炼与复用，绝不引入外部考纲或联网搜索（保持 `getImportedKnowledgePoints()` 既有行为，确保既有测试全部通过）。
- 普通题库导入（`targetMistakeBook: false`）的默认行为与文案保持不变（默认 `in_bank = 1`）。
- 仅存在于错题本的导入题明确显示 `仅错题本`（与 `AI临时题` 区分）；在 `ExamResultScreen` 中，对 `aiGenerated` 仍保持 `未入正式题库` 以兼容现有端到端测试，对非 `aiGenerated` 的 `!inBank` 题显示 `仅错题本`。
- 所有 UI 文案使用简体中文，沿用 `Theme.of(context).colorScheme` 与 `QuizSemanticColors`（禁止硬编码亮暗色文字），在 360dp 宽屏 + 1.2x 字体缩放下无溢出。
- 兼容全部既有 121 条自动化测试且 `flutter analyze` 零告警。

## Review Focus

1. **覆盖更新正式题不降级、不脱包**：错题本导入模式（`同时加入正式题库 = OFF`）下对已存在于正式题库（`in_bank = 1`、`pack_id = 'pack_real'`）的重复题选择「覆盖更新已有题」，必须同时保留 `inBank == true` 与原 `packId == 'pack_real'`（Task 1 & Task 2 覆盖）。
2. **批内重复 ID 与并发已删题安全**：`recordImportedMistakes` 收到重复 `questionId` 时不可将 `mastered` 错题重复递增 `wrongCount`，遇到已不存在于 `questions` 表的 `questionId` 时应安全跳过而不触发 SQLite 外键异常（Task 1 覆盖）。
3. **全为跳过重复题时仍可入错题本且不建空批次**：错题本模式下若全部有效候选均为精确重复且选「跳过重复」，即使开启「同时加入正式题库」也不得写入空 `QuestionPack` 行，且提交按钮必须可点并将对应已有题加入/重激活至 `mistake_records`（Task 2 覆盖）。
4. **错题详情页编辑/删除后状态一致**：在 `MistakeDetailScreen` 点击编辑保存后应立即刷新题干/答案且不丢失未保存的笔记草稿；若在 `QuestionEditScreen` 内删除该题，返回时应自动 pop 回错题本列表而非滞留错误页（Task 3 覆盖）。
5. **窄屏 360dp / 1.2x 字体与多选模式兼容**：`MistakesScreen` 新增「导入错题文件」「粘贴错题」按钮在 360dp / 1.2x 字体下无 `RenderFlex` 溢出，进入多选模式时自动隐藏（Task 3 覆盖）。

## File Structure Map

- Modify: `lib/data/database_helper.dart` — 新增常量 `mistakeImportPackId = 'pack_mistake_import'`。
- Modify: `lib/data/question_repository.dart` — 增强 `upsertByContentHash` 防止降级 `in_bank = 1` 及篡改正式题原有 `pack_id`。
- Modify: `lib/data/mistake_repository.dart` — 新增 `recordImportedMistakes` 事务方法实现新增/重激活/保活规则。
- Modify: `lib/services/ai_import_organizer.dart` — 为 `annotateDuplicates`、`organizeText`、`resumeImportJob` 透传 `inBankOnly` / `duplicateInBankOnly`（默认 `true`）。
- Create: `lib/ui/widgets/import_file_launcher.dart` — 抽离共享文件选择、格式校验、PDF 临时副本、结构化抽取与跳转 `ImportFlowScreen` 逻辑。
- Modify: `lib/ui/screens/bank_screen.dart` — 复用 `pickAndLaunchFileImport`，清理已移出的文件选择/PDF 导入依赖。
- Modify: `lib/ui/screens/import_flow_screen.dart` — 增加 `targetMistakeBook` 模式、「同时加入正式题库」预览开关、条件建包及错题本写入逻辑。
- Modify: `lib/ui/screens/mistakes_screen.dart` — 顶部增加「导入错题文件」「粘贴错题」入口，区分 `仅错题本` vs `AI临时题` 徽章，更新空状态文案。
- Modify: `lib/ui/screens/mistake_detail_screen.dart` — 区分 `仅错题本` vs `AI临时题` 徽章与提示横幅，AppBar 新增「编辑」按钮。
- Modify: `lib/ui/screens/exam_result_screen.dart` — `!inBank` 非 `aiGenerated` 题显示 `仅错题本` 徽章。
- Modify: `test/data/database_repositories_test.dart` — 数据层 TDD 单测。
- Modify: `test/services/ai_import_organizer_test.dart` — 查重范围 TDD 单测。
- Create: `test/ui/import_mistakes_test.dart` — 错题导入全流程、边界场景及窄屏 Widget 测试。

---

### Task 1: Data & Organizer Support for Mistake-Book Import

**Files:**
- Modify: `lib/data/database_helper.dart:10-25`
- Modify: `lib/data/question_repository.dart:264-300`
- Modify: `lib/data/mistake_repository.dart:188-216`
- Modify: `lib/services/ai_import_organizer.dart:138-224,334-393,395-695`
- Test: `test/data/database_repositories_test.dart`
- Test: `test/services/ai_import_organizer_test.dart`

**Interfaces:**
- Produces:
  - `DatabaseHelper.mistakeImportPackId` (`static const String = 'pack_mistake_import'`)
  - `QuestionRepository.upsertByContentHash(Question q) -> Future<Question>`（保留 `inBank: existing.inBank || q.inBank`；当 `existing.inBank && !q.inBank` 时保留 `existing.packId`）
  - `MistakeRepository.recordImportedMistakes(Iterable<String> questionIds, {int? now}) -> Future<({int added, int reactivated, int alreadyActive})>`
  - `AiImportOrganizer.annotateDuplicates(List<ParsedCandidateQuestion> candidates, {bool inBankOnly = true}) -> Future<List<ParsedCandidateQuestion>>`
  - `AiImportOrganizer.organizeText({..., bool duplicateInBankOnly = true})`
  - `AiImportOrganizer.resumeImportJob({..., bool duplicateInBankOnly = true})`

- [ ] **Step 1: Write failing unit tests in `test/data/database_repositories_test.dart` and `test/services/ai_import_organizer_test.dart`**

In `test/data/database_repositories_test.dart`, add 3 tests:
1. `upsertByContentHash preserves inBank=true and original packId when overwritten by mistake-only question`:
   - Insert formal bank question `q_formal` (`packId: 'pack_formal'`, `inBank: true`, `explanation: '旧解析'`).
   - Call `upsertByContentHash` with same `contentHash`, `packId: DatabaseHelper.mistakeImportPackId`, `inBank: false`, `explanation: '更新后的错题解析'`.
   - Assert returned & persisted row has `id == 'q_formal'`, `inBank == true`, `packId == 'pack_formal'`, `explanation == '更新后的错题解析'`, and `countFormalBankQuestions() == 1`.
   - Also insert an `in_bank = 0` question `q_temp` (`packId: DatabaseHelper.mistakeImportPackId`, `inBank: false`), call `upsertByContentHash` with `inBank: true`, `packId: 'pack_promoted'`, assert `inBank == true` and `packId == 'pack_promoted'`.
2. `recordImportedMistakes inserts new active record, reactivates mastered preserving history, keeps active wrongCount, deduplicates IDs, and skips missing FK`:
   - Insert 3 questions `q_new`, `q_mastered`, `q_active`.
   - Seed `q_mastered` (`status: mastered`, `wrongCount: 3`, `correctStreak: 2`, `lastWrongChoices: ['B']`, `note: '重要笔记'`, `aiDeepAnalysis: '拆解缓存'`, `firstWrongAt: 100`, `lastWrongAt: 200`).
   - Seed `q_active` (`status: active`, `wrongCount: 4`, `correctStreak: 1`, `lastWrongChoices: ['C']`, `note: '活跃笔记'`, `aiDeepAnalysis: '活跃拆解'`, `firstWrongAt: 150`, `lastWrongAt: 250`).
   - Call `mistakeRepo.recordImportedMistakes(['q_new', 'q_mastered', 'q_mastered', 'q_active', '', 'q_nonexistent'], now: 9000)`.
   - Assert returned record equals `(added: 1, reactivated: 1, alreadyActive: 1)`.
   - Assert `q_new`: `status == active`, `wrongCount == 1`, `correctStreak == 0`, `lastWrongChoices == []`, `firstWrongAt == 9000`, `lastWrongAt == 9000`.
   - Assert `q_mastered`: `status == active`, `wrongCount == 4`（仅 +1，未被重复 ID 翻倍）, `correctStreak == 0`, `lastWrongChoices == ['B']`, `note == '重要笔记'`, `aiDeepAnalysis == '拆解缓存'`, `firstWrongAt == 100`, `lastWrongAt == 9000`.
   - Assert `q_active`: `status == active`, `wrongCount == 4`, `correctStreak == 1`, `lastWrongChoices == ['C']`, `note == '活跃笔记'`, `aiDeepAnalysis == '活跃拆解'`, `firstWrongAt == 150`, `lastWrongAt == 9000`.
   - Assert `getByQuestionId('q_nonexistent') == null`.

In `test/services/ai_import_organizer_test.dart`, add 1 test:
3. `annotateDuplicates and organizeText honor inBankOnly=false to detect duplicates against mistake-only questions`:
   - Insert an `inBank: false` question `q_mistake_only` (`packId: DatabaseHelper.mistakeImportPackId`).
   - Call `organizer.organizeText(sourceName: 'mistakes.txt', rawText: <same question text>, settings: _makeSettings(apiKey: ''), useAi: false)` (default `duplicateInBankOnly: true`): assert `duplicateKind == DuplicateKind.none`.
   - Call `organizer.organizeText(..., duplicateInBankOnly: false)`: assert `duplicateKind == DuplicateKind.exactContent`, `duplicateQuestionId == 'q_mistake_only'`, `resolution == ImportResolution.skip`.
   - Also verify `annotateDuplicates([candidate], inBankOnly: false)` matches `q_mistake_only`.

- [ ] **Step 2: Run new tests to verify they fail**

Run: `flutter test test/data/database_repositories_test.dart test/services/ai_import_organizer_test.dart`
Expected: FAIL (compile error: `mistakeImportPackId`, `recordImportedMistakes`, `duplicateInBankOnly` / `inBankOnly` undefined).

- [ ] **Step 3: Implement minimal data & organizer changes**

1. In `lib/data/database_helper.dart`: add `static const String mistakeImportPackId = 'pack_mistake_import';`.
2. In `lib/data/question_repository.dart` (`upsertByContentHash`): compute `final preservedInBank = existing.inBank || q.inBank;` and `final preservedPackId = (existing.inBank && !q.inBank) ? existing.packId : q.packId;`, passing both into `q.copyWith(...)`.
3. In `lib/data/mistake_repository.dart`: add `Future<({int added, int reactivated, int alreadyActive})> recordImportedMistakes(Iterable<String> questionIds, {int? now})` inside a single `db.transaction`:
   - Deduplicate non-empty IDs preserving order (`questionIds.where((id) => id.isNotEmpty).toSet().toList()`).
   - Return `(added: 0, reactivated: 0, alreadyActive: 0)` if empty.
   - Check existence in `DatabaseHelper.tableQuestions` before inserting/updating `tableMistakeRecords` so missing IDs are safely skipped without FK errors.
   - Apply exact new / `mastered` / `active` rules with timestamp `ts = now ?? DateTime.now().millisecondsSinceEpoch`.
4. In `lib/services/ai_import_organizer.dart`:
   - Add `{bool inBankOnly = true}` to `annotateDuplicates` and forward `inBankOnly: inBankOnly` to `findByContentHashes` and `findByNormalizedStems`.
   - Add `{bool duplicateInBankOnly = true}` to `organizeText`, `resumeImportJob`, `_runMode1Enrichment`, and `_runAiDirectChunks`, forwarding `inBankOnly: duplicateInBankOnly` to every `annotateDuplicates(...)` call.

- [ ] **Step 4: Run tests and analyzer**

Run: `flutter analyze && flutter test test/data/database_repositories_test.dart test/services/ai_import_organizer_test.dart`
Expected: `No issues found!` and all tests PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/data/database_helper.dart lib/data/question_repository.dart lib/data/mistake_repository.dart lib/services/ai_import_organizer.dart test/data/database_repositories_test.dart test/services/ai_import_organizer_test.dart
git commit -m "feat(data): support mistake-only import upsert protection, mistake activation, and full duplicate scan"
```

---

### Task 2: Shared File-Import Launcher & `ImportFlowScreen` Mistake-Book Mode

**Files:**
- Create: `lib/ui/widgets/import_file_launcher.dart`
- Modify: `lib/ui/screens/bank_screen.dart:1-25,198-319`
- Modify: `lib/ui/screens/import_flow_screen.dart:20-38,150-220,260-365,454-662,805-840,1074-1292`
- Test: `test/ui/import_mistakes_test.dart`

**Interfaces:**
- Consumes (from Task 1):
  - `DatabaseHelper.mistakeImportPackId`
  - `QuestionRepository.upsertByContentHash(Question q)`
  - `MistakeRepository.recordImportedMistakes(Iterable<String> questionIds, {int? now})`
  - `AiImportOrganizer.annotateDuplicates(candidates, {bool inBankOnly = true})`
  - `AiImportOrganizer.organizeText({..., bool duplicateInBankOnly = true})`
  - `AiImportOrganizer.resumeImportJob({..., bool duplicateInBankOnly = true})`
- Produces:
  - `pickAndLaunchFileImport(BuildContext context, {required AppController controller, bool targetMistakeBook = false, required void Function(String message) onMessage}) -> Future<bool>` in `lib/ui/widgets/import_file_launcher.dart`
  - `ImportFlowScreen({..., bool targetMistakeBook = false})`

- [ ] **Step 1: Write failing widget tests in `test/ui/import_mistakes_test.dart`**

Create `test/ui/import_mistakes_test.dart` (using in-memory `sqflite_common_ffi` + `AppController` + `pumpUntilFound`, matching `test/ui/bank_import_edit_test.dart` patterns) with 4 widget tests:
1. `ImportFlowScreen(targetMistakeBook: true) defaults to mistake-only import without creating a pack or increasing formal bank count`:
   - Launch `ImportFlowScreen(controller: controller, initialPasteMode: true, targetMistakeBook: true)`.
   - Assert title `'粘贴错题导入'`, enter 2 valid MCQs, tap `'开始整理'`.
   - In preview stage, assert switch `'同时加入正式题库'` exists and defaults to `false`, button shows `'确认导入错题本（2 道）'`.
   - Tap commit button, wait for pop (`result == true`).
   - Assert `countFormalBankQuestions()` unchanged (0), `getPacks()` empty, `queryQuestions(inBankOnly: false)` has 2 questions with `inBank == false` & `packId == DatabaseHelper.mistakeImportPackId`, and `mistakeRepo.queryMistakes(const MistakeFilter())` has 2 `active` mistakes with `wrongCount == 1`.
2. `ImportFlowScreen(targetMistakeBook: true) with 同时加入正式题库 ON inserts into both formal bank and mistake notebook with pack`:
   - Toggle `'同时加入正式题库'` ON, commit 1 MCQ.
   - Assert `countFormalBankQuestions() == 1`, `getPacks().length == 1` (`sourceType == 'mistake_paste'`), `queryMistakes(...)` has 1 `active` mistake referencing that question ID.
3. `ImportFlowScreen(targetMistakeBook: true) allows committing when all candidates are skipped duplicates from formal bank without creating empty pack`:
   - Seed 1 formal bank question `q_existing` (`inBank: true`, `packId: 'pack_orig'`), and also test a second case where `q_mastered` (`inBank: false`, `status: mastered`, `wrongCount: 2`, `note: '原笔记'`) exists.
   - Paste both identical questions into `ImportFlowScreen(initialPasteMode: true, targetMistakeBook: true)`.
   - Assert both are flagged `'精确重复'` with default `'跳过重复'`, toggle `'同时加入正式题库'` ON (to pin Review Focus #3!), and assert commit button `'确认导入错题本（2 道）'` is enabled.
   - Tap commit: assert NO new `QuestionPack` was created (only `'pack_orig'` remains), total `questions` count unchanged (2), `q_existing` now has an `active` mistake (`wrongCount == 1`), and `q_mastered` is reactivated to `active` (`wrongCount == 3`, `correctStreak == 0`, `note == '原笔记'`).
4. `ImportFlowScreen(targetMistakeBook: true) overwriting an existing formal bank duplicate keeps inBank=true and original packId`:
   - Seed formal bank question `q_formal` (`inBank: true`, `packId: 'pack_formal'`).
   - Paste same stem/options with updated explanation, keep `'同时加入正式题库'` OFF, switch duplicate resolution to `'覆盖更新已有题'`, tap commit.
   - Assert `getQuestionById('q_formal')` still has `inBank == true`, `packId == 'pack_formal'`, updated explanation, and now has an `active` `MistakeRecord`.

- [ ] **Step 2: Run new test to verify it fails**

Run: `flutter test test/ui/import_mistakes_test.dart`
Expected: FAIL (`targetMistakeBook` named parameter not defined on `ImportFlowScreen`).

- [ ] **Step 3: Implement `lib/ui/widgets/import_file_launcher.dart`, refactor `BankScreen`, and extend `ImportFlowScreen`**

1. Create `lib/ui/widgets/import_file_launcher.dart` exporting `Future<bool> pickAndLaunchFileImport(BuildContext context, {required AppController controller, bool targetMistakeBook = false, required void Function(String message) onMessage})`:
   - Preserve exact logic from `BankScreen._pickAndImportFile`: static `FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['txt', 'md', 'docx', 'pdf', 'csv', 'json'], dialogTitle: targetMistakeBook ? '选择错题文件' : '选择题库文件')`, `.doc` rejection message, `content://`/extensionless PDF temp-file copy with `finally` cleanup, `.csv`/`.json` `tryExtractStructuredRows`, empty content guard, `Navigator.of(context).push<bool>` to `ImportFlowScreen(..., targetMistakeBook: targetMistakeBook)`, `ScannedPdfNotSupportedException` AlertDialog, and error catches (`UnsupportedError`, `FormatException`, `PlatformException`, `MissingPluginException`, generic). Return `result == true`.
2. Refactor `BankScreen._pickAndImportFile` in `lib/ui/screens/bank_screen.dart` to call `pickAndLaunchFileImport(context, controller: widget.controller, targetMistakeBook: false, onMessage: _showSnack)`, refresh if `mounted`, and remove now-unused `dart:io`, `file_picker`, `flutter/services.dart`, `path`, `path_provider`, `text_extractor.dart` imports.
3. Update `lib/ui/screens/import_flow_screen.dart`:
   - Add `final bool targetMistakeBook;` (default `false`) and state `bool _alsoAddToBank = false;`.
   - Mode-aware titles (`导入错题` / `粘贴错题导入` / `正在整理错题` / `错题导入预览`), default pack name prefix (`错题粘贴导入` / `导入错题`), paste field label (`粘贴错题文本（仅支持单选/多选）`), and bottom bar button (`确认导入错题本（$actionCount 道）`).
   - Pass `inBankOnly: !widget.targetMistakeBook` to every `annotateDuplicates(...)` call (including `_editCandidate`) and `duplicateInBankOnly: !widget.targetMistakeBook` to `organizeText(...)` & `resumeImportJob(...)`.
   - In `_buildPreviewStage`: when `widget.targetMistakeBook`, display a `Card` with `SwitchListTile` titled `'同时加入正式题库'` (default `false`) and clear subtitle; when `exactDupCount > 0`, show helper note explaining skipped duplicates still enter/reactivate in Mistake Notebook.
   - In `_buildPreviewBottomBar`: count skipped exact duplicates that have a non-empty `duplicateQuestionId` toward `actionCount` when `widget.targetMistakeBook` is `true`.
   - In `_confirmImport`:
     - Collect `skippedDuplicateIds` for `exactContent` + `skip` when `widget.targetMistakeBook`.
     - Allow committing if `toInsert.isNotEmpty || toOverwrite.isNotEmpty || (widget.targetMistakeBook && skippedDuplicateIds.isNotEmpty)`.
     - Set `saveInBank = !widget.targetMistakeBook || _alsoAddToBank`, `effectivePackId = saveInBank ? packId : DatabaseHelper.mistakeImportPackId`.
     - Only call `createPack(...)` when `saveInBank && (toInsert.isNotEmpty || toOverwrite.isNotEmpty)` (using `sourceType: _isPasteInput ? 'mistake_paste' : 'mistake_import'` in mistake mode).
     - Capture returned `saved.id` from each `upsertByContentHash(q)`.
     - In mistake mode, call `mistakeRepo.recordImportedMistakes([...toInsert.map((q) => q.id), ...overwrittenIds, ...skippedDuplicateIds], now: now)` and show an informative SnackBar summary.

- [ ] **Step 4: Run tests and analyzer**

Run: `flutter analyze && flutter test test/ui/import_mistakes_test.dart test/ui/bank_import_edit_test.dart`
Expected: `No issues found!` and all tests PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/ui/widgets/import_file_launcher.dart lib/ui/screens/bank_screen.dart lib/ui/screens/import_flow_screen.dart test/ui/import_mistakes_test.dart
git commit -m "feat(import): extract shared file launcher and add mistake-book mode to ImportFlowScreen"
```

---

### Task 3: `MistakesScreen` Import Entries, Source-Aware Badges, & `MistakeDetailScreen` Edit Action

**Files:**
- Modify: `lib/ui/screens/mistakes_screen.dart:1-60,390-465,945-965,1120-1136`
- Modify: `lib/ui/screens/mistake_detail_screen.dart:1-20,255-285,420-505`
- Modify: `lib/ui/screens/exam_result_screen.dart:955-970`
- Test: `test/ui/import_mistakes_test.dart`

**Interfaces:**
- Consumes (from Task 2):
  - `pickAndLaunchFileImport(context, controller: ..., targetMistakeBook: true, onMessage: ...)`
  - `ImportFlowScreen(controller: ..., initialPasteMode: true, targetMistakeBook: true)`

- [ ] **Step 1: Add failing widget tests to `test/ui/import_mistakes_test.dart`**

Append 4 widget tests to `test/ui/import_mistakes_test.dart`:
1. `MistakesScreen paste-import flow creates 仅错题本 badge distinct from AI临时题 and supports detail edit and promote to bank`:
   - Seed 1 `QuestionSource.aiGenerated` (`inBank: false`) mistake so both badges appear side-by-side.
   - Render `MistakesScreen(controller: controller)`. Assert `'导入错题文件'` and `'粘贴错题'` buttons are visible.
   - Tap `'粘贴错题'`, paste a 1-question mistake with missing answer (no `答案：`), tap `'开始整理'`, confirm `'确认导入错题本（1 道）'`.
   - Back on `MistakesScreen`: assert `'AI临时题'` finds 1 widget AND `'仅错题本'` finds 1 widget (no mislabeling).
   - Tap the imported mistake card to open `MistakeDetailScreen`:
     - Assert banner text mentions `'仅保存在错题本'` and badge shows `'仅错题本'` (NOT `'AI临时题'`).
     - Type an unsaved note draft, tap AppBar edit button (`find.byTooltip('编辑题目')`), press Back without saving -> assert unsaved note draft is STILL preserved.
     - Tap AppBar edit button again, edit stem/select answer `'A'`, save -> assert updated stem & `'正确答案：A'` appear in `MistakeDetailScreen`.
     - Tap `'保存到正式题库'` -> assert `'仅错题本'` badge disappears, `countFormalBankQuestions() == 1`, and mistake record remains intact.
2. `MistakeDetailScreen pops cleanly when question is deleted inside QuestionEditScreen`:
   - Open `MistakeDetailScreen` pushed over a parent route for an imported mistake-only question.
   - Tap `find.byTooltip('编辑题目')`, delete the question and confirm dialog.
   - Assert `MistakeDetailScreen` popped cleanly back to parent route (no `'未找到该条错题记录'` error view left on screen).
3. `ExamResultScreen labels mistake-only imported question as 仅错题本 while keeping 未入正式题库 for AI ephemeral`:
   - Seed an `inBank: false`, `source: QuestionSource.imported` question, build a submitted `ExamPaper` containing it, render `ExamResultScreen`.
   - Assert `'仅错题本'` badge and `'保存到正式题库'` button are displayed.
4. `MistakesScreen import buttons render without overflow at 360dp width and 1.2x text scale and hide in multi-select mode`:
   - Set `physicalSize = Size(360, 800)`, `devicePixelRatio = 1.0`, `TextScaler.linear(1.2)`, seed 1 mistake, render `MistakesScreen` in dark mode (`AppTheme.dark()`).
   - Assert zero Flutter errors/overflow, both `'导入错题文件'` and `'粘贴错题'` visible; tap `'多选'` -> assert both import buttons are hidden.

- [ ] **Step 2: Run new tests to verify they fail**

Run: `flutter test test/ui/import_mistakes_test.dart`
Expected: FAIL (`find.text('粘贴错题')` / `find.text('仅错题本')` / `find.byTooltip('编辑题目')` not found).

- [ ] **Step 3: Implement UI updates in `MistakesScreen`, `MistakeDetailScreen`, and `ExamResultScreen`**

1. In `lib/ui/screens/mistakes_screen.dart`:
   - Add `bool _isPickingFile = false;` state plus `_pickAndImportMistakeFile()` (calls `pickAndLaunchFileImport(..., targetMistakeBook: true, onMessage: _showSnack)` and `_refreshAll()`) and `_openPasteMistakeImport()` (pushes `ImportFlowScreen(..., initialPasteMode: true, targetMistakeBook: true)` and `_refreshAll()`).
   - Below `_HeaderStatsCard`, when `!_isMultiSelectMode`, render a 2-column `Row` of equal `Expanded` buttons (`FilledButton.tonalIcon` `'导入错题文件'` + `OutlinedButton.icon` `'粘贴错题'`) using `FittedBox(fit: BoxFit.scaleDown)` + `maxLines: 1, softWrap: false` so 360dp / 1.2x never overflows.
   - In `_MistakeListCard`: change `!q.inBank` badge label to `q.source == QuestionSource.aiGenerated ? 'AI临时题' : '仅错题本'`.
   - In `_EmptyMistakesView`: update empty-state description to mention direct import from the buttons above.
2. In `lib/ui/screens/mistake_detail_screen.dart`:
   - Add `_editQuestion()` pushing `QuestionEditScreen(controller: widget.controller, question: question)`. On return:
     - If `edited != null`: update `_question = edited` and `unawaited(widget.controller.refreshDashboard())` (without overwriting `_noteController.text`).
     - If `edited == null`: check `getQuestionById(widget.questionId)`; if `null` (deleted inside editor), `Navigator.of(context).pop()`.
   - Add AppBar `actions`: when `!_isLoading && question != null && mistake != null`, show `IconButton(tooltip: '编辑题目', icon: const Icon(Icons.edit_outlined), onPressed: _editQuestion)`.
   - In `_buildBody`: compute `final isAiEphemeral = question.source == QuestionSource.aiGenerated;`; update `!question.inBank` banner icon/copy (`'这是一道仅保存在错题本的导入错题，暂未纳入正式题库统计与常规组卷。'`) and badge label (`isAiEphemeral ? 'AI临时题' : '仅错题本'`), keeping one-tap `'保存到正式题库'`.
3. In `lib/ui/screens/exam_result_screen.dart`:
   - In `_ReviewQuestionCard` (`if (isEphemeral)`): use `label: (liveQuestion != null && !liveQuestion!.inBank && liveQuestion!.source != QuestionSource.aiGenerated) ? '仅错题本' : '未入正式题库'`.

- [ ] **Step 4: Run full verification suite**

Run: `flutter analyze && flutter test`
Expected: `No issues found!` and ALL tests (121 existing + all new tests) PASS with 0 failures.

- [ ] **Step 5: Commit**

```bash
git add lib/ui/screens/mistakes_screen.dart lib/ui/screens/mistake_detail_screen.dart lib/ui/screens/exam_result_screen.dart test/ui/import_mistakes_test.dart
git commit -m "feat(mistakes): add direct mistake import entries, source-aware badges, and detail edit action"
```
