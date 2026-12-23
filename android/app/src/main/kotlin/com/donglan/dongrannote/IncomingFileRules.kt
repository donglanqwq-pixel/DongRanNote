package com.donglan.dongrannote

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/** Small, framework-free rules shared by the Android URI bridge and JVM tests. */
internal object IncomingFileRules {
    const val MAX_FILE_BYTES = 128L * 1024 * 1024
    const val MAX_QUEUE_BYTES = 256L * 1024 * 1024
    const val MAX_FILES = 32
    const val MAX_CLIPBOARD_BYTES = 32L * 1024 * 1024
    const val MAX_IMAGE_PIXELS = 24_000_000L

    // Platform-channel encoding temporarily holds more than one byte buffer.
    fun transferLimit(heapMiB: Int): Long = minOf(MAX_FILE_BYTES,
        heapMiB.coerceAtLeast(16).toLong() * 1024 * 1024 / 4)

    fun safeName(raw: String?): String {
        val value = (raw ?: "导入文件")
            .substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[\\x00-\\x1f\\x7f]"), "").trim().takeLast(240)
        return value.ifEmpty { "导入文件" }
    }

    fun importName(raw: String?, mime: String?): String {
        val name = safeName(raw)
        val extension = name.substringAfterLast('.', "").lowercase()
        if (extension in setOf("dlnote", "dlbackup", "pdf", "md", "markdown", "png", "jpg", "jpeg", "webp", "gif", "bmp", "heic", "heif")) {
            return name
        }
        val suffix = when (mime?.lowercase()?.substringBefore(';')) {
            "application/pdf" -> "pdf"
            "text/markdown", "text/x-markdown" -> "md"
            "application/x-dlnote" -> "dlnote"
            "application/x-dlbackup" -> "dlbackup"
            "image/png" -> "png"
            "image/jpeg" -> "jpg"
            "image/webp" -> "webp"
            "image/gif" -> "gif"
            "image/bmp" -> "bmp"
            "image/heic" -> "heic"
            "image/heif" -> "heif"
            else -> throw IOException("仅支持 PDF、Markdown、图片、.dlnote 笔记与 .dlbackup 备份")
        }
        return "$name.$suffix"
    }

    fun copyBounded(input: InputStream, output: OutputStream, limit: Long = MAX_FILE_BYTES): Long {
        val buffer = ByteArray(32 * 1024)
        var total = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            if (count == 0) {
                val single = input.read()
                if (single < 0) break
                if (total >= limit) throw IOException("文件超过允许的大小限制")
                output.write(single)
                total++
                continue
            }
            if (count.toLong() > limit - total) throw IOException("文件超过允许的大小限制")
            output.write(buffer, 0, count)
            total += count
        }
        if (total == 0L) throw IOException("文件为空")
        return total
    }

    fun requireImageDimensions(width: Int, height: Int) {
        if (width <= 0 || height <= 0 || width.toLong() * height > MAX_IMAGE_PIXELS) {
            throw IOException("剪贴板图片无效或超过 2400 万像素，请通过文件导入")
        }
    }
}
