import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/sample_pack.dart';
import '../../models/app_settings.dart';
import '../../state/app_controller.dart';
import '../theme.dart';

/// Application settings screen for OpenAI-compatible AI configuration,
/// exam/mistake preferences, JSON backup/restore (with explicit API-key
/// privacy warning), and built-in sample pack re-import.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final TextEditingController _timeoutController = TextEditingController();
  final TextEditingController _singleScoreController = TextEditingController();
  final TextEditingController _multiScoreController = TextEditingController();

  late AiProviderPreset _selectedPreset;
  late bool _autoNextOnSingle;
  late bool _defaultShuffleOptions;
  late int _autoMasterThreshold;

  bool _showApiKey = false;
  bool _isSavingAi = false;
  bool _isTesting = false;
  bool _isSavingPrefs = false;
  bool _isExporting = false;
  bool _isRestoring = false;
  bool _isReimportingSample = false;

  ({bool ok, String message, int latencyMs})? _testResult;
  AppSettings? _lastSyncedSettings;

  @override
  void initState() {
    super.initState();
    _syncFromSettings(widget.controller.settings, forceAll: true);
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _timeoutController.dispose();
    _singleScoreController.dispose();
    _multiScoreController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final current = widget.controller.settings;
    if (current != _lastSyncedSettings) {
      // Only update preference toggles/threshold automatically so typing an
      // unsaved API key is never silently clobbered during background refresh.
      _syncFromSettings(current, forceAll: false);
      setState(() {});
    }
  }

  void _syncFromSettings(AppSettings s, {required bool forceAll}) {
    _lastSyncedSettings = s;
    _autoNextOnSingle = s.autoNextOnSingle;
    _defaultShuffleOptions = s.defaultShuffleOptions;
    _autoMasterThreshold = s.autoMasterThreshold;

    if (forceAll) {
      _selectedPreset = s.providerPreset;
      _baseUrlController.text = s.baseUrl;
      _apiKeyController.text = s.apiKey;
      _modelController.text = s.model;
      _timeoutController.text = s.timeoutSeconds.toString();
      _singleScoreController.text = formatScoreValue(s.defaultSingleScore);
      _multiScoreController.text = formatScoreValue(s.defaultMultiScore);
    }
  }

  void _onSelectPreset(AiProviderPreset preset) {
    setState(() {
      _selectedPreset = preset;
      _testResult = null;
      if (preset != AiProviderPreset.custom) {
        _baseUrlController.text = preset.defaultBaseUrl;
        _modelController.text = preset.defaultModel;
      }
    });
  }

  AppSettings? _buildAiCandidateSettings({required bool requireKey}) {
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _apiKeyController.text.trim();
    final model = _modelController.text.trim();
    final timeoutText = _timeoutController.text.trim();
    final timeout = int.tryParse(timeoutText);

    if (timeout == null || timeout < 5 || timeout > 600) {
      _showSnack('超时时间请输入 5 至 600 之间的整数（秒）');
      return null;
    }
    if (requireKey && apiKey.isEmpty) {
      _showSnack('请先填写 API Key');
      return null;
    }
    if (requireKey && baseUrl.isEmpty) {
      _showSnack('请先填写 Base URL');
      return null;
    }
    if (requireKey && model.isEmpty) {
      _showSnack('请先填写模型名称');
      return null;
    }

    return widget.controller.settings.copyWith(
      providerPreset: _selectedPreset,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      timeoutSeconds: timeout,
    );
  }

  Future<void> _saveAiConfig() async {
    if (_isSavingAi) return;
    final candidate = _buildAiCandidateSettings(requireKey: false);
    if (candidate == null) return;

    setState(() => _isSavingAi = true);
    try {
      await widget.controller.updateSettings(candidate);
      if (!mounted) return;
      _lastSyncedSettings = candidate;
      _showSnack('AI 接口配置已保存');
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存配置失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isSavingAi = false);
      }
    }
  }

  Future<void> _testConnection() async {
    if (_isTesting) return;
    final candidate = _buildAiCandidateSettings(requireKey: true);
    if (candidate == null) return;

    setState(() {
      _isTesting = true;
      _testResult = null;
    });
    try {
      final result = await widget.controller.aiClient.testConnection(candidate);
      if (!mounted) return;
      setState(() => _testResult = result);
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _testResult = (ok: false, message: '测试异常：$e', latencyMs: 0),
      );
    } finally {
      if (mounted) {
        setState(() => _isTesting = false);
      }
    }
  }

  Future<void> _saveScorePrefs() async {
    if (_isSavingPrefs) return;
    final single = double.tryParse(_singleScoreController.text.trim());
    final multi = double.tryParse(_multiScoreController.text.trim());
    if (single == null || single <= 0 || single > 100) {
      _showSnack('默认单选题分值请输入 0 到 100 之间的数字');
      return;
    }
    if (multi == null || multi <= 0 || multi > 100) {
      _showSnack('默认多选题分值请输入 0 到 100 之间的数字');
      return;
    }

    setState(() => _isSavingPrefs = true);
    try {
      final next = widget.controller.settings.copyWith(
        defaultSingleScore: single,
        defaultMultiScore: multi,
      );
      await widget.controller.updateSettings(next);
      if (!mounted) return;
      _lastSyncedSettings = next;
      _showSnack('默认分值已保存');
    } catch (e) {
      if (!mounted) return;
      _showSnack('保存偏好失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isSavingPrefs = false);
      }
    }
  }

  Future<void> _updateInstantPref(AppSettings Function(AppSettings s) fn) async {
    try {
      final next = fn(widget.controller.settings);
      await widget.controller.updateSettings(next);
      if (!mounted) return;
      setState(() => _syncFromSettings(next, forceAll: false));
    } catch (e) {
      if (!mounted) return;
      _showSnack('更新偏好失败：$e');
    }
  }

  Future<void> _exportBackup() async {
    if (_isExporting) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final semantics = QuizSemanticColors.of(dialogContext);
        return AlertDialog(
          title: const Text('导出 JSON 备份提示'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: semantics.warningContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: semantics.warning,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '导出的 JSON 备份文件包含您的明文 API Key 以及全部题库、试卷、错题笔记和设置。',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: semantics.warning,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '请将备份文件妥善保存在私密位置，切勿发送给他人或上传到公开网盘/代码仓库。确定继续导出吗？',
                style: TextStyle(fontSize: 13.5, height: 1.5),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确认导出'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isExporting = true);
    try {
      final jsonStr = await widget.controller.backupService.exportAllToJson();
      final bytes = Uint8List.fromList(utf8.encode(jsonStr));
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}'
          '_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
      final fileName = 'politics_quiz_backup_$stamp.json';

      Uri? savedUri;
      var usedFallback = false;
      String? fallbackPath;
      try {
        savedUri = await FilePicker.saveFile(
          fileName: fileName,
          bytes: bytes,
          mimeType: 'application/json',
          dialogTitle: '导出 JSON 备份',
        );
      } catch (_) {
        usedFallback = true;
        final docsDir = await getApplicationDocumentsDirectory();
        final file = File(p.join(docsDir.path, fileName));
        await file.writeAsBytes(bytes, flush: true);
        fallbackPath = file.path;
      }

      if (!mounted) return;
      if (usedFallback && fallbackPath != null) {
        await _showFallbackPathDialog(fallbackPath);
      } else if (savedUri != null) {
        final display = savedUri.scheme == 'file'
            ? savedUri.toFilePath()
            : savedUri.toString();
        _showSnack('备份已导出：$display');
      } else {
        _showSnack('已取消导出');
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('导出备份失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  Future<void> _showFallbackPathDialog(String path) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('备份已保存'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '系统文件保存弹窗暂不可用，已自动将 JSON 备份写入应用文档目录（注意：文件内含 API Key，请妥善保管）：',
              style: TextStyle(fontSize: 13.5, height: 1.45),
            ),
            const SizedBox(height: 10),
            SelectableText(
              path,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: path));
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
              if (mounted) {
                _showSnack('已复制备份路径');
              }
            },
            icon: const Icon(Icons.copy_outlined, size: 16),
            label: const Text('复制路径'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _restoreBackup() async {
    if (_isRestoring) return;
    setState(() => _isRestoring = true);
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        dialogTitle: '选择备份 JSON 文件',
      );
      if (picked == null || !mounted) return;

      final bytes = await picked.readAsBytes();
      final jsonStr = utf8
          .decode(bytes, allowMalformed: false)
          .replaceFirst(RegExp(r'^\uFEFF'), '');
      if (!mounted) return;

      final mode = await showDialog<_RestoreMode>(
        context: context,
        builder: (dialogContext) {
          final scheme = Theme.of(dialogContext).colorScheme;
          return AlertDialog(
            title: const Text('选择恢复方式'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已选择文件：${picked.name}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  '• 合并导入：仅插入本地缺失的题目、错题和试卷，保留现有数据与设置。\n'
                  '• 清空覆盖：先清空当前全部本地数据，再完全替换为备份内容（包含 API Key 与偏好设置）。',
                  style: TextStyle(fontSize: 13, height: 1.55),
                ),
                const SizedBox(height: 10),
                Text(
                  '注意：清空覆盖无法撤销，建议先导出当前备份。',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              OutlinedButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(_RestoreMode.merge),
                child: const Text('合并导入'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                ),
                onPressed: () =>
                    Navigator.of(dialogContext).pop(_RestoreMode.overwrite),
                child: const Text('清空覆盖'),
              ),
            ],
          );
        },
      );
      if (mode == null || !mounted) return;

      final summary = await widget.controller.backupService.restoreFromJson(
        jsonStr,
        overwrite: mode == _RestoreMode.overwrite,
      );
      await widget.controller.refreshDashboard();
      if (!mounted) return;
      setState(() {
        _syncFromSettings(widget.controller.settings, forceAll: true);
        _testResult = null;
      });
      final modeLabel = mode == _RestoreMode.overwrite ? '覆盖恢复' : '合并导入';
      _showSnack(
        '$modeLabel完成：题目 ${summary.questions} 道，错题 ${summary.mistakes} 条，试卷 ${summary.exams} 份',
      );
    } on FormatException catch (e) {
      if (!mounted) return;
      _showSnack('恢复失败：${e.message}');
    } catch (e) {
      if (!mounted) return;
      _showSnack('恢复失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isRestoring = false);
      }
    }
  }

  Future<void> _reimportSamplePack() async {
    if (_isReimportingSample) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重新导入内置示例题库'),
        content: const Text(
          '将补齐缺失的 12 道内置政治示例题（不会删除或覆盖您已导入的题库、错题与笔记）。确定继续吗？',
          style: TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认导入'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isReimportingSample = true);
    try {
      final modules = await widget.controller.questionRepo.getModules();
      final moduleIdsByName = {for (final m in modules) m.name: m.id};
      final built = SamplePackData.buildPackAndQuestions(moduleIdsByName);

      final existing = await widget.controller.questionRepo
          .getQuestionsByIds(built.questions.map((q) => q.id));
      final existingIds = {for (final q in existing) q.id};
      final missing =
          built.questions.where((q) => !existingIds.contains(q.id)).toList();

      await widget.controller.questionRepo.createPack(built.pack);
      if (missing.isNotEmpty) {
        await widget.controller.questionRepo.insertQuestions(missing);
      }
      await widget.controller.refreshDashboard();
      if (!mounted) return;
      if (missing.isEmpty) {
        _showSnack('内置示例题库已完整存在（12 题），无需重复导入');
      } else {
        _showSnack('已重新导入 ${missing.length} 道内置示例题');
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('重新导入示例题库失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isReimportingSample = false);
      }
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final semantics = QuizSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _buildAiSection(semantics, scheme),
          const SizedBox(height: 14),
          _buildExamPrefsSection(semantics, scheme),
          const SizedBox(height: 14),
          _buildDataSection(semantics, scheme),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '政刷通 · 离线刷题版\n'
              '题库管理、组卷判分与错题复盘均支持 100% 离线使用；仅 AI 相关功能需连接您配置的 OpenAI 兼容接口。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAiSection(QuizSemanticColors semantics, ColorScheme scheme) {
    final testResult = _testResult;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.smart_toy_outlined, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                const Text(
                  'AI 接口配置（OpenAI 兼容）',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '选择服务商预设可自动填充 Base URL 与默认模型，也可自定义任意 OpenAI 兼容端点。',
              style: TextStyle(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final preset in AiProviderPreset.values)
                  ChoiceChip(
                    label: Text(
                      preset.displayName,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    selected: _selectedPreset == preset,
                    onSelected: (_) => _onSelectPreset(preset),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _baseUrlController,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Base URL',
                hintText: 'https://api.deepseek.com/v1',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _apiKeyController,
              obscureText: !_showApiKey,
              decoration: InputDecoration(
                labelText: 'API Key',
                hintText: 'sk-...',
                suffixIcon: IconButton(
                  tooltip: _showApiKey ? '隐藏 API Key' : '显示 API Key',
                  icon: Icon(
                    _showApiKey
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () => setState(() => _showApiKey = !_showApiKey),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _modelController,
                    decoration: const InputDecoration(
                      labelText: '模型名称',
                      hintText: 'deepseek-chat',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _timeoutController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '超时（秒）',
                      hintText: '60',
                    ),
                  ),
                ),
              ],
            ),
            if (testResult != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: testResult.ok
                      ? semantics.correctContainer
                      : semantics.wrongContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      testResult.ok
                          ? Icons.check_circle_outline
                          : Icons.error_outline,
                      size: 18,
                      color:
                          testResult.ok ? semantics.correct : semantics.wrong,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        testResult.message,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: testResult.ok
                              ? semantics.correct
                              : semantics.wrong,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isTesting ? null : _testConnection,
                    icon: _isTesting
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        : const Icon(Icons.network_check_outlined, size: 18),
                    label: Text(_isTesting ? '测试中…' : '测试连接'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _isSavingAi ? null : _saveAiConfig,
                    icon: _isSavingAi
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: Text(_isSavingAi ? '保存中…' : '保存配置'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExamPrefsSection(
    QuizSemanticColors semantics,
    ColorScheme scheme,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.tune_outlined,
                  size: 20,
                  color: semantics.academicNavy,
                ),
                const SizedBox(width: 8),
                const Text(
                  '考试与错题偏好',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _singleScoreController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: '默认单选分值',
                      suffixText: '分',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _multiScoreController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: '默认多选分值',
                      suffixText: '分',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 38),
                ),
                onPressed: _isSavingPrefs ? null : _saveScorePrefs,
                icon: const Icon(Icons.check, size: 16),
                label: Text(_isSavingPrefs ? '保存中…' : '保存分值设置'),
              ),
            ),
            const SizedBox(height: 6),
            const Divider(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '单选作答后自动跳下一题',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text('仅作用于单选题，多选题仍需手动翻页'),
              value: _autoNextOnSingle,
              onChanged: (v) =>
                  _updateInstantPref((s) => s.copyWith(autoNextOnSingle: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '默认打乱选项顺序',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text('新建试卷时默认随机排列选项，避免死记字母'),
              value: _defaultShuffleOptions,
              onChanged: (v) => _updateInstantPref(
                (s) => s.copyWith(defaultShuffleOptions: v),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              '错题自动掌握阈值',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '待攻克错题连续答对达到该次数后自动标记为「已掌握」',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<int>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 1, label: Text('1次')),
                  ButtonSegment(value: 2, label: Text('2次')),
                  ButtonSegment(value: 3, label: Text('3次')),
                  ButtonSegment(value: 0, label: Text('仅手动')),
                ],
                selected: {
                  const {0, 1, 2, 3}.contains(_autoMasterThreshold)
                      ? _autoMasterThreshold
                      : 2,
                },
                onSelectionChanged: (selection) {
                  if (selection.isEmpty) return;
                  final value = selection.first;
                  _updateInstantPref(
                    (s) => s.copyWith(autoMasterThreshold: value),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDataSection(QuizSemanticColors semantics, ColorScheme scheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.storage_outlined,
                  size: 20,
                  color: semantics.academicNavy,
                ),
                const SizedBox(width: 8),
                const Text(
                  '数据管理与备份',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: semantics.warningContainer.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.privacy_tip_outlined,
                    size: 18,
                    color: semantics.warning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '安全提示：导出的 JSON 备份文件包含您的 API Key（明文）及全部学习记录，请私密存放，切勿公开分享。',
                      style: TextStyle(
                        fontSize: 12,
                        color: semantics.warning,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isExporting ? null : _exportBackup,
                icon: _isExporting
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.onSurfaceVariant,
                        ),
                      )
                    : const Icon(Icons.upload_file_outlined, size: 18),
                label: Text(_isExporting ? '正在导出…' : '导出 JSON 备份'),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isRestoring ? null : _restoreBackup,
                icon: _isRestoring
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.onSurfaceVariant,
                        ),
                      )
                    : const Icon(Icons.download_outlined, size: 18),
                label: Text(_isRestoring ? '正在恢复…' : '从 JSON 恢复备份'),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isReimportingSample ? null : _reimportSamplePack,
                icon: _isReimportingSample
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.onSurfaceVariant,
                        ),
                      )
                    : const Icon(Icons.inventory_2_outlined, size: 18),
                label: Text(
                  _isReimportingSample ? '正在导入…' : '重新导入内置示例题库',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _RestoreMode { merge, overwrite }
