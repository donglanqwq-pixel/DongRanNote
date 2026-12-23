package com.donglan.dongrannote

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream

class IncomingFileRulesTest {
    @Test fun fileNamesDropPathsAndControlCharactersButKeepUnicode() {
        assertEquals("讲义.pdf", IncomingFileRules.safeName("../../\\讲义\u0000.pdf\n"))
        assertEquals("导入文件", IncomingFileRules.safeName("/\u0000\n"))
        assertTrue(IncomingFileRules.safeName("x".repeat(500) + ".dlnote").endsWith(".dlnote"))
        assertEquals(240, IncomingFileRules.safeName("x".repeat(500)).length)
    }

    @Test fun nativeExtensionsSurviveGenericMimeTypes() {
        assertEquals("课程.dlnote", IncomingFileRules.importName("课程.dlnote", "application/octet-stream"))
        assertEquals("完整备份.dlbackup", IncomingFileRules.importName("完整备份.dlbackup", "application/zip"))
        assertEquals("document.pdf", IncomingFileRules.importName("document", "application/pdf"))
        assertEquals("image.png", IncomingFileRules.importName("image", "image/png"))
    }

    @Test(expected = IOException::class) fun unrelatedBinaryIsRejected() {
        IncomingFileRules.importName("install.apk", "application/octet-stream")
    }

    @Test fun markdownExtensionsAndExplicitMimeTypesAreAccepted() {
        assertEquals("课程.MD", IncomingFileRules.importName("课程.MD", "application/octet-stream"))
        assertEquals("课程.markdown", IncomingFileRules.importName("课程.markdown", "text/plain"))
        assertEquals("课程.md", IncomingFileRules.importName("课程", "text/markdown; charset=utf-8"))
        assertEquals("课程.md", IncomingFileRules.importName("课程", "text/x-markdown"))
        assertEquals("导入文件.md", IncomingFileRules.importName(null, "text/markdown"))
    }

    @Test fun ordinaryTextDoesNotBecomeMarkdown() {
        assertThrows(IOException::class.java) { IncomingFileRules.importName("课程.txt", "text/plain") }
        assertThrows(IOException::class.java) { IncomingFileRules.importName("课程", "text/plain") }
    }

    @Test fun unknownSizeStreamsAreCopiedExactlyWithinLimit() {
        val bytes = ByteArray(65537) { (it % 251).toByte() }
        val output = ByteArrayOutputStream()
        assertEquals(bytes.size.toLong(), IncomingFileRules.copyBounded(ByteArrayInputStream(bytes), output, bytes.size.toLong()))
        assertArrayEquals(bytes, output.toByteArray())
    }

    @Test(expected = IOException::class) fun lyingOrMissingSizeCannotExceedLimit() {
        IncomingFileRules.copyBounded(ByteArrayInputStream(ByteArray(65537)), ByteArrayOutputStream(), 65536)
    }

    @Test(expected = IOException::class) fun emptyResourceIsRejected() {
        IncomingFileRules.copyBounded(ByteArrayInputStream(byteArrayOf()), ByteArrayOutputStream())
    }

    @Test fun zeroLengthChunkCannotSpinForever() {
        val source = ByteArrayInputStream(byteArrayOf(1, 2, 3))
        val oddStream = object : InputStream() {
            override fun read() = source.read()
            override fun read(buffer: ByteArray, offset: Int, length: Int) = if (source.available() > 0) 0 else -1
        }
        val output = ByteArrayOutputStream()
        assertEquals(3, IncomingFileRules.copyBounded(oddStream, output, 3))
        assertArrayEquals(byteArrayOf(1, 2, 3), output.toByteArray())
    }

    @Test fun clipboardPixelLimitsUseLongArithmetic() {
        IncomingFileRules.requireImageDimensions(6000, 4000)
        for ((width, height) in listOf(0 to 100, -1 to 100, 100000 to 100000)) {
            assertThrows(IOException::class.java) { IncomingFileRules.requireImageDimensions(width, height) }
        }
    }

    @Test fun platformMessageBudgetAdaptsToDeviceHeapWithoutExceedingArchiveLimit() {
        assertEquals(16L * 1024 * 1024, IncomingFileRules.transferLimit(64))
        assertEquals(64L * 1024 * 1024, IncomingFileRules.transferLimit(256))
        assertEquals(128L * 1024 * 1024, IncomingFileRules.transferLimit(2048))
    }
}
