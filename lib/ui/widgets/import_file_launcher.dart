import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/import_job.dart';
import '../../services/text_extractor.dart';
import '../../state/app_controller.dart';
import '../screens/import_flow_screen.dart';

/// Opens the system file picker, validates and extracts text (or structured
/// CSV/JSON candidates), and pushes [ImportFlowScreen].
///
/// Handles `.doc` rejection, Android `content://` or extensionless PDF
/// temporary-file copying with cleanup, and scanned-PDF error dialogs. Returns
/// `true` if the user committed an import.
Future<bool> pickAndLaunchFileImport(
  BuildContext context, {
  required AppController controller,
  bool targetMistakeBook = false,
  required void Function(String message) onMessage,
}) async {
  File? tempPdfFile;
  try {
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['txt', 'md', 'docx', 'pdf', 'csv', 'json'],
      dialogTitle: targetMistakeBook ? '选择错题文件' : '选择题库文件',
    );
    if (picked == null || !context.mounted) return false;

    final fileName = picked.name;
    final ext = (picked.extension ?? p.extension(fileName).replaceFirst('.', ''))
        .toLowerCase();

    if (ext == 'doc') {
      onMessage('暂不支持旧版 .doc 格式，请先另存为 .docx、.pdf 或 .txt 后再导入。');
      return false;
    }

    String rawText = '';
    List<ParsedCandidateQuestion>? structured;

    if (ext == 'pdf') {
      String? pdfPath = picked.path;
      final needsTempPdfCopy = pdfPath == null ||
          pdfPath.isEmpty ||
          pdfPath.toLowerCase().startsWith('content://') ||
          p.extension(pdfPath).toLowerCase() != '.pdf';
      if (needsTempPdfCopy) {
        final bytes = await picked.readAsBytes();
        final tempDir = await getTemporaryDirectory();
        tempPdfFile = File(
          p.join(
            tempDir.path,
            'import_${DateTime.now().microsecondsSinceEpoch}.pdf',
          ),
        );
        await tempPdfFile.writeAsBytes(bytes, flush: true);
        pdfPath = tempPdfFile.path;
      }
      rawText = await controller.textExtractor.extractFromFilePath(pdfPath);
    } else {
      final bytes = await picked.readAsBytes();
      if (ext == 'csv' || ext == 'json') {
        structured = controller.textExtractor.tryExtractStructuredRows(
          fileName: fileName,
          bytes: bytes,
        );
      }
      rawText = await controller.textExtractor.extractFromBytes(
        fileName: fileName,
        bytes: bytes,
      );
    }

    if (!context.mounted) return false;
    if ((structured == null || structured.isEmpty) && rawText.trim().isEmpty) {
      onMessage('文件内容为空，未提取到可导入文本。');
      return false;
    }

    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ImportFlowScreen(
          controller: controller,
          targetMistakeBook: targetMistakeBook,
          initialSourceName: fileName,
          initialRawText: rawText,
          initialStructuredCandidates:
              (structured != null && structured.isNotEmpty)
                  ? structured
                  : null,
        ),
      ),
    );
    return result == true;
  } on ScannedPdfNotSupportedException catch (e) {
    if (!context.mounted) return false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('暂不支持扫描版 PDF'),
        content: Text(e.message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
    return false;
  } on UnsupportedError catch (e) {
    if (context.mounted) {
      onMessage(e.message ?? '不支持该文件格式');
    }
    return false;
  } on FormatException catch (e) {
    if (context.mounted) {
      onMessage(e.message);
    }
    return false;
  } on PlatformException catch (e) {
    if (context.mounted) {
      onMessage(e.message ?? '文件读取失败，请重试');
    }
    return false;
  } on MissingPluginException {
    if (context.mounted) {
      onMessage('当前环境不支持读取该文件类型，请使用粘贴文字或文本文件导入。');
    }
    return false;
  } catch (e) {
    if (context.mounted) {
      onMessage('文件导入失败：$e');
    }
    return false;
  } finally {
    if (tempPdfFile != null) {
      try {
        if (await tempPdfFile.exists()) {
          await tempPdfFile.delete();
        }
      } catch (_) {
        // Ignore temp cleanup failures.
      }
    }
  }
}
