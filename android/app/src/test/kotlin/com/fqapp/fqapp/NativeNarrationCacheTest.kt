package com.fqapp.fqapp

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationCacheTest {
    @Test fun aRealDeletionFailureIsReportedAndNeverPretendsTheBookWasCleared() = withCache { root ->
        val scope = NativeNarrationCache.scope("blocked")
        val directory = File(root, scope).apply { mkdirs() }
        val blocked = audio(directory, 'a', 10, 1000)
        assertThrows(java.io.IOException::class.java) { NativeNarrationCache.clearBook(root, scope) { false } }
        assertTrue(blocked.isFile)
        assertEquals(10L, NativeNarrationCache.usage(root, scope).bookBytes)
    }

    @Test fun timingDeletionFailureAlsoReachesTheCaller() = withCache { root ->
        val scope = NativeNarrationCache.scope("timing")
        val directory = File(root, scope).apply { mkdirs() }
        val file = audio(directory, 'b', 10, 1000)
        val timing = File(directory, "${file.name}.timing").apply { writeText("timing") }
        assertThrows(java.io.IOException::class.java) {
            NativeNarrationCache.clearBook(root, scope) { if (it == timing) false else it.delete() }
        }
        assertTrue(timing.exists())
        assertFalse(file.exists())
    }
    @Test fun bookUsageAndClearKeepTheOtherBookAndDeferActiveAudio() = withCache { root ->
        val scopeA = NativeNarrationCache.scope("book-a")
        val scopeB = NativeNarrationCache.scope("book-b")
        val a = File(root, scopeA).apply { mkdirs() }
        val b = File(root, scopeB).apply { mkdirs() }
        val active = audio(a, 'a', 10, 1000)
        val unused = audio(a, 'b', 20, 2000)
        val other = audio(b, 'c', 30, 3000)
        NativeNarrationCache.retain(root, "test-owner", scopeA, setOf(active.name))
        try {
            val usage = NativeNarrationCache.usage(root, scopeA)
            assertEquals(60L, usage.totalBytes)
            assertEquals(30L, usage.bookBytes)
            assertEquals(10L, usage.pinnedBytes)
            val clear = NativeNarrationCache.clearBook(root, scopeA)
            assertEquals(1, clear.removedFiles)
            assertEquals(20L, clear.removedBytes)
            assertEquals(1, clear.deferredFiles)
            assertTrue(active.exists()); assertFalse(unused.exists()); assertTrue(other.exists())
        } finally { NativeNarrationCache.retain(root, "test-owner", scopeA, emptySet()) }
        assertFalse(active.exists())
        assertTrue(other.exists())
    }

    @Test fun legacyCurrentAudioIsClaimedBeforeTheBudgetCanEvictIt() = withCache { root ->
        val legacy = audio(root, 'a', 10, 1000)
        val scope = NativeNarrationCache.scope("book")
        NativeNarrationCache.retain(root, "legacy-owner", scope, setOf(legacy.name))
        try {
            assertFalse(legacy.exists())
            assertTrue(File(root, "$scope/${legacy.name}").exists())
            assertTrue(NativeNarrationCache.prune(root, 0).isEmpty())
        } finally { NativeNarrationCache.retain(root, "legacy-owner", scope, emptySet()) }
    }

    @Test fun theOtherCacheIsOnlyCountedAndIncludesItsTimingBytes() = withCache { root ->
        val book = File(root, NativeNarrationCache.scope("dart")).apply { mkdirs() }
        val file = File(book, "${"a".repeat(64)}.wav").apply { writeBytes(ByteArray(10)) }
        val timing = File(book, "${file.name}.timing").apply { writeBytes(ByteArray(5)) }
        val unrelated = File(book, "music.mp3").apply { writeBytes(ByteArray(99)) }
        val nested = File(root, "other").apply { mkdirs() }
        File(nested, "${"b".repeat(64)}.mp3").writeBytes(ByteArray(99))
        assertEquals(15L, NativeNarrationCache.dartBytes(root))
        assertTrue(file.isFile); assertTrue(timing.isFile); assertTrue(unrelated.isFile)
    }
    private fun withCache(action: (File) -> Unit) {
        val root = Files.createTempDirectory("native-cache-").toFile()
        try { action(root) } finally { root.deleteRecursively() }
    }

    private fun audio(root: File, name: Char, bytes: Int, time: Long) =
        File(root, name.toString().repeat(64)).apply { writeBytes(ByteArray(bytes)); setLastModified(time) }

    @Test fun timingBytesCountAndPinnedAudioSurvivesOverBudget() = withCache { root ->
        val oldest = audio(root, 'a', 10, 1000)
        File(root, "${oldest.name}.timing").writeBytes(ByteArray(10))
        val pinned = audio(root, 'b', 30, 2000)
        val recent = audio(root, 'c', 5, 3000)
        assertEquals(setOf(oldest.name, recent.name), NativeNarrationCache.prune(root, 20, setOf(pinned.name)))
        assertTrue(pinned.isFile)
        assertFalse(File(root, "${oldest.name}.timing").exists())
        assertEquals(setOf(pinned.name), NativeNarrationCache.prune(root, 20, emptySet()))
    }

    @Test fun budgetUsesTheConfiguredSizeInsteadOfAFixedFortyMiB() = withCache { root ->
        val file = audio(root, 'a', 30, 1000)
        assertTrue(NativeNarrationCache.prune(root, 30, emptySet()).isEmpty())
        assertTrue(file.exists())
        assertEquals(setOf(file.name), NativeNarrationCache.prune(root, 29, emptySet()))
    }

    @Test fun unrelatedFilesDirectoriesAndTemporaryFilesRemainUntouched() = withCache { root ->
        val unrelated = File(root, "music.mp3").apply { writeBytes(ByteArray(100)) }
        val timing = File(root, "music.mp3.timing").apply { writeText("keep") }
        val staged = File(root, "session.part").apply { writeBytes(ByteArray(100)) }
        val directory = File(root, "d".repeat(64)).apply { mkdirs() }
        val nested = File(directory, "a".repeat(64)).apply { writeText("keep") }
        val controlled = audio(root, 'e', 1, 1000)
        val orphan = File(root, "${"f".repeat(64)}.timing").apply { writeText("orphan") }
        assertEquals(setOf(controlled.name), NativeNarrationCache.prune(root, 0, emptySet()))
        for (file in listOf(unrelated, timing, staged, nested)) assertTrue(file.isFile)
        assertFalse(orphan.exists())
    }
}
