package com.fqapp.fqapp

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files

class TranscriptWorkTest {
    @Test fun preferCurrentWindowAndWrapToUnfinishedGaps() {
        val done = mutableSetOf<Int>()
        val order = List(5) {
            val next = requireNotNull(TranscriptWork.next(65000, 5, done))
            done.add(next)
            next
        }
        assertEquals(listOf(3, 4, 0, 1, 2), order)
        assertNull(TranscriptWork.next(65000, 5, done))
        assertEquals(0, TranscriptWork.next(-1, 4, emptySet()))
        assertEquals(3, TranscriptWork.next(99000, 4, emptySet()))
        assertEquals(1, TranscriptWork.next(22000, 4, setOf(0, 3)))
    }

    @Test fun resumeAfterInterruptionAndReplaceOnlyReplayedInterval() {
        val root = Files.createTempDirectory("speech-work").toFile()
        try {
            val file = File(root, "chapter.work")
            val before = TranscriptWork(file)
            before.completed.add(2)
            before.merge(40000, 60000, JSONArray("""[[40500,"乙"]]"""))
            File(file.path + ".tmp").writeText("interrupted")
            val work = TranscriptWork(file)
            assertEquals(setOf(2), work.completed)
            assertEquals(0, TranscriptWork.next(43000, 3, work.completed))
            work.merge(0, 20000, JSONArray("""[[40,"甲"],[20001,"丢弃"]]"""))
            work.merge(40000, 60000, JSONArray("""[[40550,"丙"]]"""))
            assertEquals("""[[40,"甲"],[40550,"丙"]]""", TranscriptWork(file).snapshot())
            assertEquals("[]", TranscriptWork(File(root,"different.live")).snapshot())
            work.clear()
            assertFalse(file.exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun slowRecognizerDropsBacklogInsteadOfBlockingPlayback() {
        val live = LiveSpeech(7)
        repeat(110) { live.offer(SpeechFrame(it.toLong(), 16000, shortArrayOf(1))) }
        assertTrue(live.frames.size <= 96)
        assertTrue(live.frames.first().startUs > 0L)
        assertEquals(109L, live.frames.last().startUs)
    }
}
