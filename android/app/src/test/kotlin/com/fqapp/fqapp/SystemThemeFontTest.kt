package com.fqapp.fqapp

import java.nio.ByteBuffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SystemThemeFontTest {
    @Test fun copyPreservesNativeBufferPosition() {
        val data = ByteArray(16) { it.toByte() }
        val buffer = ByteBuffer.wrap(data).asReadOnlyBuffer()
        buffer.position(5)
        assertArrayEquals(data, copyThemeFont(buffer, 0))
        assertEquals(5, buffer.position())
    }

    @Test fun unsupportedFaceAndInvalidSizesFallBack() {
        assertNull(copyThemeFont(ByteBuffer.allocate(16), 1))
        assertNull(copyThemeFont(ByteBuffer.allocate(11), 0))
        assertNull(copyThemeFont(ByteBuffer.allocate(MAX_THEME_FONT_BYTES + 1), 0))
    }
}
