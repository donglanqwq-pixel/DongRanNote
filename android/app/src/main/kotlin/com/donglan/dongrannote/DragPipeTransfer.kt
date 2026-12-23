package com.donglan.dongrannote

import java.io.IOException
import java.net.SocketTimeoutException

/** Copies to a non-blocking pipe. Only successful writes extend the idle budget. */
internal fun writeDragChunks(
    bytes: ByteArray,
    idleLimitMs: Int,
    now: () -> Long,
    write: (ByteArray, Int, Int) -> Int,
    waitWritable: (Int) -> Boolean,
) {
    var offset = 0
    var lastProgress = now()
    while (offset < bytes.size) {
        val count = minOf(64 * 1024, bytes.size - offset)
        val written = write(bytes, offset, count)
        if (written !in 0..count) throw IOException("拖出文件写入异常")
        if (written > 0) {
            offset += written
            lastProgress = now()
        } else {
            val remaining = idleLimitMs - (now() - lastProgress)
            if (remaining <= 0 || !waitWritable(remaining.toInt())) {
                throw SocketTimeoutException("接收应用未继续读取拖出文件")
            }
        }
    }
}
