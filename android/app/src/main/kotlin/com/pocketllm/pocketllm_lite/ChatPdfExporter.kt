package com.pocketllm.pocketllm_lite

import android.graphics.Color
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import java.io.File

/**
 * On-device text PDF. StaticLayout keeps platform script shaping and font
 * fallback (including Devanagari); drawing via PdfDocument is not a screenshot.
 */
internal class ChatPdfExporter(private val cacheDir: File) {
    fun export(text: String): String {
        require(text.isNotBlank() && text.length <= 125_000) {
            "PDF text is empty or exceeds 125,000 characters."
        }
        val dir = File(cacheDir, "chat_exports").apply { mkdirs() }
        // Keep recent shares reachable by the selected share app without
        // retaining older exported messages in storage indefinitely.
        val olderThan = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        dir.listFiles()?.filter { it.lastModified() < olderThan }?.forEach { it.delete() }
        val file = File.createTempFile("blorple-answer-", ".pdf", dir)
        val paint = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply {
            color = Color.BLACK
            textSize = 12f
            typeface = Typeface.create("sans-serif", Typeface.NORMAL)
        }
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, 507)
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .setLineSpacing(4f, 1f)
            .build()
        try {
            val document = PdfDocument()
            try {
                var first = 0
                var pageNumber = 1
                while (first < layout.lineCount) {
                    val offset = layout.getLineTop(first)
                    var end = first + 1
                    while (end < layout.lineCount && layout.getLineBottom(end) - offset <= 736) end++
                    val page = document.startPage(PdfDocument.PageInfo.Builder(595, 842, pageNumber).create())
                    val canvas = page.canvas
                    canvas.save()
                    canvas.translate(44f, 44f)
                    canvas.clipRect(0f, 0f, 507f, (layout.getLineTop(end) - offset).toFloat())
                    canvas.translate(0f, -offset.toFloat())
                    layout.draw(canvas)
                    canvas.restore()
                    canvas.drawText(pageNumber.toString(), 530f, 812f, paint)
                    document.finishPage(page)
                    first = end
                    pageNumber++
                }
                file.outputStream().use { document.writeTo(it) }
            } finally {
                document.close()
            }
        } catch (error: Exception) {
            file.delete()
            throw error
        }
        return file.absolutePath
    }
}
