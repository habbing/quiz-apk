package com.politicsquiz.app

import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val PDF_CHANNEL = "politics_quiz/pdf"
    }

    private val pdfExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PDFBoxResourceLoader.init(applicationContext)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PDF_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "extractText" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("INVALID_PATH", "PDF 文件路径不能为空", null)
                            return@setMethodCallHandler
                        }
                        pdfExecutor.execute {
                            var doc: PDDocument? = null
                            try {
                                val file = File(path)
                                if (!file.exists() || !file.isFile) {
                                    runOnUiThread {
                                        result.error("FILE_NOT_FOUND", "找不到指定的 PDF 文件: $path", null)
                                    }
                                    return@execute
                                }
                                doc = PDDocument.load(file)
                                val stripper = PDFTextStripper()
                                val text = stripper.getText(doc) ?: ""
                                val pageCount = doc.numberOfPages
                                runOnUiThread {
                                    result.success(
                                        mapOf(
                                            "text" to text,
                                            "pageCount" to pageCount
                                        )
                                    )
                                }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "PDF_EXTRACT_ERROR",
                                        e.message ?: "PDF 文本提取失败",
                                        null
                                    )
                                }
                            } finally {
                                try {
                                    doc?.close()
                                } catch (_: Exception) {
                                    // Ignore close failure after extraction attempt.
                                }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        pdfExecutor.shutdown()
        super.onDestroy()
    }
}
