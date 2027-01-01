package com.fqapp.fqapp

import java.io.File
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationQueueTest {
    private class Audio : NativeNarrationQueue.Audio {
        data class Request(val key: String, val done: (File?, String?) -> Unit, var cancelled: Boolean = false)
        val requests = mutableListOf<Request>()
        val file = File.createTempFile("native-queue-", ".wav").apply { deleteOnExit(); writeBytes(ByteArray(64)) }
        var closed = 0
        var cacheAvailable = true
        var speechStarts: IntArray? = null
        var speechWindow: NativeNarrationSpeechWindow? = null
        override fun timing(clip: NativeNarrationQueue.Clip, text: String, durationMs: Long) =
            NativeNarrationSpeechTiming.create(text, speechStarts, durationMs, speechWindow)
        override fun cached(clip: NativeNarrationQueue.Clip) = cacheAvailable
        var retained = emptySet<String>()
        val invalidated = mutableListOf<String>()
        override fun invalidate(key: String) { invalidated.add(key) }
        override fun obtain(clip: NativeNarrationQueue.Clip, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
            val request = Request(clip.key, done); requests.add(request)
            return NativeNarrationQueue.Cancel { request.cancelled = true }
        }
        fun complete(index: Int) { requests[index].done(file, null) }
        override fun retain(keys: Set<String>) { retained = keys }
        override fun close() { closed++ }
    }
    private class Player : NativeNarrationQueue.Player {
        override var positionMs = 0L
        override var durationMs = 9_000L
        var starts = 0
        var closed = 0
        var ready: () -> Unit = {}
        var ended: () -> Unit = {}
        var failed: (String) -> Unit = {}
        override fun play(file: File, positionMs: Long, ready: () -> Unit, ended: () -> Unit, failed: (String) -> Unit) {
            starts++; this.positionMs = positionMs; this.ready = ready; this.ended = ended; this.failed = failed
        }
        override fun stop() {}
        override fun close() { closed++ }
    }
    private class Fixture {
        val audio = Audio()
        val player = Player()
        var observer: ((NativeNarrationQueue.State) -> Unit)? = {}
        val loads = mutableListOf<Int>()
        val deadlines = mutableListOf<() -> Unit>()
        val queue = NativeNarrationQueue(3, { index ->
            loads.add(index)
            NativeNarrationQueue.Chapter("$index", "chapter $index", "hello", listOf(
                NativeNarrationQueue.Clip("clip-$index", 0, 5, "{system:hello}")))
        }, audio, player, { _, task ->
            deadlines.add(task); NativeNarrationQueue.Cancel { deadlines.remove(task) }
        }, { observer?.invoke(it) })
    }
    @Test fun trustedSpeechMarksDriveOffsetsAndTextSeekWithoutSpeedRescaling() {
        val f = Fixture()
        f.audio.speechStarts = intArrayOf(100, 500, 900, 2000, 3000)
        f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 1500
        assertEquals(2, f.queue.currentTextOffset())
        assertTrue(f.queue.seekText(3))
        assertEquals(2000L, f.player.positionMs)
        f.player.ready()
        f.queue.pause()
        assertEquals(3, f.queue.currentTextOffset())
        f.queue.resume(); f.player.ready()
        assertEquals(2000L, f.player.positionMs)
        f.queue.close()
    }
    @Test fun invalidOrUnavailableTimingKeepsTheClipStartFallback() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 1500
        assertEquals(0, f.queue.currentTextOffset())
        assertFalse(f.queue.seekText(3))
        f.audio.speechStarts = intArrayOf(0, 100, 200, 300, 9000)
        assertEquals(0, f.queue.currentTextOffset())
        assertFalse(f.queue.seekText(3))
        f.queue.close()
    }
    @Test fun decodedPcmWindowDrivesProgressWhenProviderMarksAreUnavailable() {
        val f = Fixture()
        f.audio.speechWindow = NativeNarrationSpeechWindow(1000, 100, 900, emptyList())
        f.player.durationMs = 2000
        f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 1000
        assertEquals(2, f.queue.currentTextOffset())
        assertTrue(f.queue.seekText(3))
        assertEquals(1160L, f.player.positionMs)
        f.queue.close()
    }
    @Test fun continuesIntoUnsynthesizedChapterWithoutUiOrEngine() {
        val f = Fixture()
        f.queue.open(0)
        f.audio.complete(0); f.player.ready()
        f.observer = null // The UI bridge has gone away. No callbacks into Dart exist.
        f.player.ended() // Cancel pending prefetch, then synthesize the next chapter natively.
        assertTrue(f.audio.requests[1].cancelled)
        assertEquals("clip-1", f.audio.requests[2].key)
        f.audio.complete(2); f.player.ready()
        assertEquals(1, f.queue.state().chapter)
        assertTrue(f.queue.state().playing)
        f.queue.close()
    }
    @Test fun latePrefetchAfterPauseCannotRestartOrReplaceCurrentClip() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 2345
        f.queue.pause()
        assertTrue(f.audio.requests[1].cancelled)
        f.audio.complete(1)
        assertEquals(1, f.player.starts)
        f.queue.resume()
        assertEquals(2345L, f.player.positionMs)
        assertEquals(2, f.player.starts)
        assertEquals(2, f.audio.requests.size) // Resume reuses current completed file.
        f.queue.close()
    }
    @Test fun pauseDuringSynthesisFencesLateResult() {
        val f = Fixture(); f.queue.open(0); f.queue.pause(); f.audio.complete(0)
        assertEquals(0, f.player.starts)
        assertTrue(f.audio.requests[0].cancelled)
        assertFalse(f.queue.state().loading)
        f.queue.close()
    }
    @Test fun decoderCallbacksFromOldChapterCannotAdvanceReplacement() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0)
        val ready = f.player.ready; val ended = f.player.ended
        f.queue.open(2); ready(); ended()
        assertEquals(2, f.queue.state().chapter)
        assertFalse(f.queue.state().playing)
        f.queue.close()
    }
    @Test fun readyPrefetchIsReusedAcrossChapterBoundary() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.audio.complete(1); f.player.ended()
        assertEquals(2, f.player.starts)
        assertEquals(2, f.audio.requests.size)
        assertEquals(1, f.queue.state().chapter)
        f.queue.close()
    }
    @Test fun decoderTimeoutPausesAndFencesLateReady() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0)
        f.deadlines.single().invoke(); f.player.ready()
        assertFalse(f.queue.state().wantPlay)
        assertFalse(f.queue.state().loading)
        assertNotNull(f.queue.state().error)
        f.queue.close()
    }
    @Test fun closeCancelsAllJobsAndDisposesExactlyOnce() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.queue.close(); f.queue.close(); f.audio.complete(1); f.player.ended()
        assertEquals(1, f.audio.closed); assertEquals(1, f.player.closed)
        assertTrue(f.audio.requests[1].cancelled)
        assertEquals(1, f.player.starts)
        assertTrue(f.deadlines.isEmpty())
    }
    @Test fun decoderFailureDiscardsBadCacheBeforeExplicitRetry() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0)
        f.player.failed("decode failed")
        assertEquals(listOf("clip-0"), f.audio.invalidated)
        assertFalse(f.queue.state().wantPlay)
        f.queue.resume()
        assertEquals(2, f.audio.requests.size)
        assertEquals("clip-0", f.audio.requests.last().key)
        f.queue.close()
    }
    @Test fun pauseFromStateObserverPreventsStartingNextSynthesis() {
        val f = Fixture()
        f.observer = { state -> if (state.loading) f.queue.pause() }
        f.queue.open(0)
        assertTrue(f.audio.requests.isEmpty())
        assertFalse(f.queue.state().wantPlay)
        f.queue.close()
    }
    @Test fun coldResumeWithoutTheSavedFileDoesNotSeekIntoRegeneratedAudio() {
        val f = Fixture(); f.audio.cacheAvailable = false
        f.queue.open(0, positionMs = 2345, autoplay = false)
        f.queue.resume(); f.audio.complete(0)
        assertEquals(0L, f.player.positionMs)
        f.queue.close()
    }
    @Test fun pausedOpenDoesNotSynthesizeOrPlay() {
        val f = Fixture(); f.queue.open(1, positionMs = 1250, autoplay = false)
        assertTrue(f.audio.requests.isEmpty())
        f.queue.resume(); f.audio.complete(0)
        assertEquals(1250L, f.player.positionMs)
        f.queue.close()
    }
}
