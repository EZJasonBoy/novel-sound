package com.fqapp.fqapp

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationReadingTest {
    private class Fixture(val content: List<NativeNarrationQueue.Chapter>) {
        data class Pending(val delay: Long, val run: () -> Unit, var cancelled: Boolean = false)
        val timers = mutableListOf<Pending>()
        val requests = mutableListOf<String>()
        val file = File.createTempFile("native-reading-", ".wav").apply { deleteOnExit(); writeBytes(ByteArray(64)) }
        var ended: () -> Unit = {}
        var position = 0L
        var starts = 0
        var useMarks = true
        val player = object : NativeNarrationQueue.Player {
            override val positionMs get() = position
            override val durationMs = 1000L
            override fun play(file: File, positionMs: Long, ready: () -> Unit,
                ended: () -> Unit, failed: (String) -> Unit) {
                starts++; position = positionMs; this@Fixture.ended = ended; ready()
            }
            override fun stop() {}
            override fun close() {}
        }
        val audio = object : NativeNarrationQueue.Audio {
            override fun obtain(clip: NativeNarrationQueue.Clip, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
                requests.add(clip.key); done(file, null)
                return NativeNarrationQueue.Cancel {}
            }
            override fun retain(keys: Set<String>) {}
            override fun timing(clip: NativeNarrationQueue.Clip, text: String, durationMs: Long) =
                if (useMarks) NativeNarrationSpeechTiming.create(text,
                    IntArray(NativeNarrationSpeechMarks.spokenOffsets(text).size) { it * 100 }, durationMs) else null
            override fun close() {}
        }
        val queue = NativeNarrationQueue(content.size, content::get, audio, player, { delay, run ->
            val pending = Pending(delay, run); timers.add(pending)
            NativeNarrationQueue.Cancel { pending.cancelled = true }
        }, {})
        fun runTimer(delay: Long) {
            val pending = timers.first { !it.cancelled && it.delay == delay }
            pending.cancelled = true; pending.run()
        }
        fun runBoundary() {
            val pending = timers.first { !it.cancelled && it.delay in 1..40 }
            pending.cancelled = true; pending.run()
        }
    }

    private fun chapter(id: String, pages: List<IntRange> = emptyList()) =
        NativeNarrationQueue.Chapter(id, "标题", "标题\n甲乙丙丁戊己庚辛", listOf(
            NativeNarrationQueue.Clip("$id-title", 0, 3, "{}"),
            NativeNarrationQueue.Clip("$id-body", 3, 11, "{}")), titleEnd = 3, pageRanges = pages)

    @Test fun titleSkippingAppliesOnOpenAndEveryAutomaticChapter() {
        val f = Fixture(listOf(chapter("a"), chapter("b")))
        f.queue.updateReadingOptions(readByPage = false, skipChapterTitle = true)
        f.queue.open(0)
        assertEquals(1, f.queue.state().clip)
        assertTrue(f.requests.none { it.endsWith("title") })
        f.ended()
        assertEquals(1, f.queue.state().chapter)
        assertEquals(1, f.queue.state().clip)
        assertTrue(f.requests.none { it.endsWith("title") })
        f.queue.close()
    }

    @Test fun liveTitleToggleSkipsPausedTitleWithoutStartingPlayback() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.open(0, autoplay = false)
        f.queue.updateReadingOptions(readByPage = false, skipChapterTitle = true)
        assertEquals(1, f.queue.state().clip)
        assertFalse(f.queue.state().wantPlay)
        assertEquals(0, f.starts)
        f.queue.resume()
        assertEquals(1, f.starts)
        assertEquals("a-body", f.requests.first())
        f.queue.close()
    }

    @Test fun pageBoundaryBetweenClipsHas180msPauseAndPreservesPlayIntent() {
        val f = Fixture(listOf(chapter("a", listOf(0 until 3, 3 until 11))))
        f.queue.updateReadingOptions(readByPage = true, skipChapterTitle = false)
        f.queue.open(0)
        f.ended()
        assertTrue(f.queue.state().wantPlay)
        assertFalse(f.queue.state().playing)
        assertEquals(1, f.starts)
        f.runTimer(180)
        assertEquals(2, f.starts)
        assertEquals(1, f.queue.state().clip)
        f.queue.close()
    }

    @Test fun titleToggleChoosesTheCorrespondingRealLayoutInFutureChapters() {
        val chapter = chapter("a").copy(pageRangesWithTitle = listOf(0 until 3, 3 until 11),
            pageRangesWithoutTitle = listOf(3 until 7, 7 until 11))
        val f = Fixture(listOf(chapter))
        f.queue.updateReadingOptions(true, false)
        f.queue.open(0, autoplay = false)
        assertEquals(listOf(0 until 3, 3 until 11), f.queue.currentPageRanges())
        f.queue.updateReadingOptions(true, true)
        assertEquals(listOf(3 until 7, 7 until 11), f.queue.currentPageRanges())
        f.queue.close()
    }

    @Test fun liveReflowPausesInsideSameAudioAndContinuesAtTheSameMilliseconds() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.open(0, clip = 1)
        f.position = 100
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.position = 400
        f.runBoundary()
        assertTrue(f.queue.state().wantPlay)
        assertFalse(f.queue.state().playing)
        assertEquals(400L, f.queue.state().positionMs)
        val obtains = f.requests.size
        f.runTimer(180)
        assertEquals(2, f.starts)
        assertEquals(400L, f.position)
        assertEquals(obtains, f.requests.size)
        assertTrue(f.queue.state().playing)
        f.queue.close()
    }

    @Test fun missingMarksUseMeasuredAudioDurationWithoutInventingPageCoordinates() {
        val f = Fixture(listOf(chapter("a")))
        f.useMarks = false
        f.queue.open(0, clip = 1)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.position = 500
        f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(500L, f.queue.state().positionMs)
        f.queue.close()
    }

    @Test fun manualPauseFencesBothPageTimersAndNoPageListeningStaysContinuous() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.updateReadingOptions(true, false)
        f.queue.open(0, clip = 1)
        assertTrue(f.timers.none { !it.cancelled && it.delay < 1000 })
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        val stale = f.timers.first { !it.cancelled && it.delay in 1..40 }
        f.queue.pause()
        f.position = 400; stale.run()
        assertFalse(f.queue.state().wantPlay)
        assertEquals(1, f.starts)
        f.queue.close()
    }

    @Test fun disablingPagesCancelsAWaitingPauseAndContinuesImmediately() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.open(0, clip = 1)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.position = 400; f.runBoundary()
        val stale = f.timers.first { !it.cancelled && it.delay == 180L }
        f.queue.updateReadingOptions(false, false)
        assertTrue(stale.cancelled)
        assertTrue(f.queue.state().playing)
        assertEquals(2, f.starts)
        stale.run()
        assertEquals(2, f.starts)
        f.queue.close()
    }

    @Test fun persistedOptionsKeepRealPagesAndRejectInvalidCoordinates() {
        val options = NativeNarrationOptions(readByPage = true, skipChapterTitle = true,
            pageChapterId = "a", pageRanges = listOf(3 until 7, 7 until 11))
        assertEquals(options, NativeNarrationOptions.fromJson(JSONObject(options.toJson().toString())))
        assertFalse(NativeNarrationOptions.fromJson(null).readByPage)
        val invalid = JSONArray().put(JSONObject().put("start", 7).put("end", 3))
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationOptions.parsePages(invalid, 11) }
    }
}
