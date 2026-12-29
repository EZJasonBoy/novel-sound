package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LegadoWebViewMatchTest {
    @Test
    fun cookiesRequireTheSameSchemeHostAndEffectivePort() {
        val start = "https://books.example.test/index"
        assertTrue(sharesWebViewOrigin(start, "https://BOOKS.example.test:443/final"))
        assertFalse(sharesWebViewOrigin(start, "https://books.example.test:444/final"))
        assertFalse(sharesWebViewOrigin(start, "http://books.example.test/final"))
        assertFalse(sharesWebViewOrigin(start, "https://other.example.test/final"))
        assertFalse(sharesWebViewOrigin("", ""))
    }

    @Test
    fun resourceMustMatchEntireUrlAndNeverANavigation() {
        val url = "https://cdn.example.test/book.json"
        val match = LegadoWebViewMatch(Regex(Regex.escape(url)), false, "https://books.example.test/")
        assertFalse(match.accept("$url.backup", navigation = false))
        assertFalse(match.accept(url, navigation = true))
        assertEquals("", match.url)
        assertTrue(match.accept(url, navigation = false))
        assertEquals(url, match.url)
    }

    @Test
    fun navigationIgnoresInitialPageAndFirstSubresource() {
        val start = "https://books.example.test/"
        val match = LegadoWebViewMatch(Regex(".*"), true, start)
        assertFalse(match.accept(start, navigation = true))
        assertFalse(match.accept("file:///ignored", navigation = true))
        assertFalse(match.accept(start + "logo.png", navigation = false))
        assertTrue(match.accept(start + "chapter", navigation = true))
        assertFalse(match.accept(start + "other", navigation = true))
        assertEquals(start + "chapter", match.url)
    }
}
