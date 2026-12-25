# 直接导入错题本功能 — 简短设计说明

> 日期：2026-12-24  
> 变更体量：小改动（增量功能，复用现有导入与错题本架构）  
> 基线：`habbing/quiz-apk` `main` 分支（v1.0.0）

## 1. 背景与目标（Intent & Why）
用户手头已有整理好的错题文字或文档，希望跳过「先导入题库 → 出卷做错」的绕路，在**错题本**中直接将文字题库导入并记为待攻克错题，立即用于错题重做、薄弱点归集和 AI 整理类似题（用户已定）。

## 2. 目标、非目标与反目标
- **目标**：
  1. 在错题本页面提供「导入文件」与「粘贴文字」两个入口，支持 `.txt`/`.md`（UTF-8/GBK）、`.docx`、文字层 `.pdf`、`.csv`/`.json` 及粘贴文字。
  2. 完整复用现有混合解析与 AI 整理流水线（知识点严格仅从用户导入题目提炼，无外部考纲词库、无联网搜索）。
  3. **默认仅存入错题本（`in_bank = 0`）**，并在导入页提供「同时加入正式题库」开关（默认关闭）（用户已定：选项 1）。
  4. 确认导入后，所有有效题目自动创建或重新激活 `mistake_records`（`status = active`），即使命中已有题库/错题本的重复题并选择「跳过重复」，也会将原题加入/激活至错题本。
  5. 仅存在于错题本的导入错题明确显示「仅错题本」标签（与「AI临时题」区分），在错题详情页支持直接编辑题目和一键「保存到正式题库」。
- **非目标**：不新增图片/OCR 识图；不改变 SQLite 表结构（复用现有 8 张表与 `in_bank` 字段）；不修改普通题库导入的默认行为（仍默认 `in_bank = 1`）。
- **反目标**：
  - 把仅错题本导入的题错误标成「AI临时题」。
  - 在错题本导入模式下，对已存在于正式题库（`in_bank = 1`）的重复题选择「覆盖更新」时，误将其 `in_bank` 降级为 `0` 导致正式题库里消失。
  - 在「同时加入正式题库」关闭时，往题库批次管理里塞入空批次（0 正式题）。
  - 重复导入同一份错题文件时因未扫描 `in_bank = 0` 记录而产生重复错题。

## 3. 约束条件（Constraints）
- 保持纯文字、纯选择题（单选/多选）、简体中文、离线可用（无 API Key 走纯本地规则解析）。
- 知识点严格仅从用户导入题库整理，不额外搜索、不引入外部考纲。
- 兼容现有全部 121 条自动化测试与 `flutter analyze` 零告警。

## 4. 备选方案与选择（Approaches）
- **方案 A（已选）**：抽离共享文件选择与抽取辅助函数（`lib/ui/widgets/import_file_launcher.dart`），在现有 `ImportFlowScreen` 上增加错题本导入模式（`targetMistakeBook: true`），并在 `MistakesScreen` 顶部接入入口。零重复解析代码，直接继承全部格式支持、AI 分批/断点与校验门槛。
- **方案 B（未选）**：在错题本单独写一套简版纯文本粘贴导入页。改动隔离但缺失多格式文件、AI 整理与预览校验，或被迫复制大量逻辑。

## 5. 关键设计决定
- **入口与 UI（开发方默认决定）**：
  - `MistakesScreen` 顶部统计卡下方（或 AppBar/操作区）增加「导入错题文件」和「粘贴错题」两个快捷按钮（非多选模式下显示）；标题/按钮文案在 `ImportFlowScreen(targetMistakeBook: true)` 下清晰体现为「导入错题」「粘贴错题导入」「确认导入错题本」。
  - `ImportFlowScreen` 预览页在错题本模式下展示开关：**「同时加入正式题库」**（默认关闭，副标题说明：关闭时仅保存在错题本，不影响正式题库总数，可在错题详情页随时一键转入正式题库）。
- **去重与入库逻辑（开发方默认决定）**：
  - 错题本模式下调用 `annotateDuplicates(candidates, inBankOnly: false)`，同时检测正式题库与已导入的仅错题本题目，避免重复导入同一份错题产生双份记录。
  - `alsoAddToBank == false` 时，新题使用固定 `packId = 'pack_mistake_import'`（不写 `question_packs` 行，避免污染题库批次列表）且 `inBank = false`；`alsoAddToBank == true` 时正常新建 `QuestionPack`（`sourceType: 'mistake_import'` / `'mistake_paste'`）且 `inBank = true`。
  - 覆盖更新（`upsertByContentHash`）增加保护：`inBank` 取 `existing.inBank || q.inBank`（永不把已入正式题库的题降级隐藏；且已有正式题不丢失其正式状态）。
  - 错题记录写入规则（针对本次所有未排除且非 `<2` 选项阻断的题目——含新增、覆盖更新、以及**选择跳过重复的已有题**）：
    - 无错题记录：新增 `MistakeRecord(wrongCount: 1, correctStreak: 0, lastWrongChoices: [], status: active)`；
    - 已有记录且为 `mastered`：重新激活为 `active`，`wrongCount + 1`，`correctStreak = 0`，更新 `lastWrongAt`，保留原笔记/AI拆解/错选历史；
    - 已有记录且已是 `active`：保持 `active`，更新 `lastWrongAt`，保留原 `wrongCount`/笔记/AI拆解/错选历史（避免重复导入虚增出错次数）。
- **展示与编辑（开发方默认决定）**：
  - `MistakesScreen`、`MistakeDetailScreen`、`ExamResultScreen` 在 `!question.inBank` 时按来源区分徽章：`source == QuestionSource.aiGenerated` 显示 **`AI临时题`**，否则显示 **`仅错题本`**；均支持一键「保存到正式题库」。
  - `MistakeDetailScreen` AppBar 增加「编辑」图标按钮，打开现有 `QuestionEditScreen`，方便修正仅存在于错题本中的导入错题（如补录缺答案或改错字）。

## 6. 留给实现阶段决定的内容
- 具体按钮布局、图标样式与测试文件拆分细节（沿用现有 Material 3 与深浅色语义配色规范）。
