package com.fqapp.fqapp

import java.io.File

/** Service-owned queue. No Flutter, Activity, Android or network dependency.
 * Every callback, including decoder callbacks, is fenced by a generation.
 * A plan contains text/recipes, never a requirement for pre-rendered audio.
 * Calls and callbacks must run on the same serial executor (Android main).
 */
internal class NativeNarrationQueue(
    private val chapters: Int,
    private val load: (Int) -> Chapter,
    private val audio: Audio,
    private val player: Player,
    private val later: (Long, () -> Unit) -> Cancel,
    private val changed: (State) -> Unit,
) : AutoCloseable {
    fun interface Cancel { fun cancel() }
    data class Clip(val key: String, val start: Int, val end: Int, val recipe: String)
    data class Chapter(val id: String, val title: String, val text: String, val clips: List<Clip>)
    data class State(
        val chapter: Int, val clip: Int, val positionMs: Long,
        val durationMs: Long, val wantPlay: Boolean, val playing: Boolean,
        val loading: Boolean, val ended: Boolean, val error: String?,
    )
    interface Audio : AutoCloseable {
        /** May complete synchronously on a cache hit. */
        fun obtain(clip: Clip, done: (File?, String?) -> Unit): Cancel
        /** Retain current and next files while pruning the bounded cache. */
        fun retain(keys: Set<String>)
        fun invalidate(key: String) {}
        fun cached(clip: Clip): Boolean = false
        fun timing(clip: Clip, text: String, durationMs: Long): NativeNarrationSpeechTiming? = null
    }
    interface Player : AutoCloseable {
        val positionMs: Long
        val durationMs: Long
        fun play(file: File, positionMs: Long, ready: () -> Unit, ended: () -> Unit, failed: (String) -> Unit)
        fun stop()
    }
    private var generation = 0L
    private var job: Cancel? = null
    private var timeout: Cancel? = null
    private var prefetch: Cancel? = null
    private var prefetchGeneration = 0L
    private var closed = false
    private var chapterIndex = 0
    private var clipIndex = 0
    private var chapter: Chapter? = null
    private var offsetMs = 0L
    private var duration = 0L
    private var wantPlay = false
    private var playing = false
    private var loading = false
    private var ended = false
    private var error: String? = null
    private var currentFile: File? = null
    private var nextFile: Pair<String, File>? = null

    fun state(): State = State(chapterIndex, clipIndex,
        if (playing) player.positionMs.coerceAtLeast(0) else offsetMs,
        if (playing) player.durationMs.coerceAtLeast(0) else duration,
        wantPlay, playing, loading, ended, error)
    fun currentChapter(): Chapter? = chapter
    fun currentClip(): Clip? = chapter?.clips?.getOrNull(clipIndex)
    private fun speechTiming(): NativeNarrationSpeechTiming? {
        val clip = currentClip() ?: return null
        val text = chapter?.text ?: return null
        return audio.timing(clip, text.substring(clip.start, clip.end), state().durationMs)
    }
    fun currentTextOffset(): Int {
        val clip = currentClip() ?: return chapter?.text?.length ?: 0
        val offset = speechTiming()?.offset(state().positionMs) ?: -1
        return clip.start + offset.coerceAtLeast(0)
    }
    fun seekText(offset: Int): Boolean {
        val clip = currentClip() ?: return false
        if (offset !in clip.start until clip.end) return false
        val timing = speechTiming() ?: return false
        seek(timing.positionMs(offset - clip.start))
        return true
    }
    private fun publish() { changed(state()) }

    fun open(index: Int, clip: Int = 0, positionMs: Long = 0, autoplay: Boolean = true) {
        if (closed) return
        invalidate()
        currentFile = null
        nextFile = null
        chapter = null
        chapterIndex = index.coerceIn(0, chapters - 1)
        clipIndex = clip.coerceAtLeast(0)
        offsetMs = positionMs.coerceAtLeast(0)
        duration = 0
        error = null
        ended = false
        wantPlay = autoplay
        loading = true
        publish()
        try {
            chapter = load(chapterIndex)
            require(clipIndex <= chapter!!.clips.size) { "保存的段落位置无效" }
            loading = false
            if (wantPlay) pump() else publish()
        } catch (_: Exception) { fail("原生朗读章节计划不可用，请重新准备") }
    }

    fun pause() {
        if (closed) return
        offsetMs = state().positionMs
        duration = state().durationMs
        wantPlay = false
        invalidate()
        loading = false
        publish()
    }

    fun resume() {
        if (closed || wantPlay || ended) return
        wantPlay = true
        error = null
        pump()
    }

    fun seek(positionMs: Long) {
        if (closed || chapter == null) return
        val active = wantPlay
        pause()
        offsetMs = positionMs.coerceAtLeast(0)
        if (active) resume() else publish()
    }

    private fun invalidate() {
        ++generation
        ++prefetchGeneration
        val pending = job; job = null
        val ahead = prefetch; prefetch = null
        timeout?.cancel(); timeout = null
        pending?.cancel()
        ahead?.cancel()
        playing = false
        player.stop()
    }

    private fun pump() {
        if (closed || !wantPlay) return
        // Empty chapters do not recurse through the call stack.
        try {
            while (chapter == null || clipIndex >= chapter!!.clips.size) {
                if (chapterIndex + 1 >= chapters) {
                    wantPlay = false; ended = true; loading = false
                    invalidate(); audio.retain(emptySet()); publish(); return
                }
                chapterIndex++
                clipIndex = 0
                offsetMs = 0
                currentFile = null
                chapter = load(chapterIndex)
            }
        } catch (_: Exception) { fail("原生朗读下一章不可用，请重新准备"); return }
        val clip = currentClip()!!
        audio.retain(setOfNotNull(clip.key, nextFile?.first))
        val epoch = ++generation
        loading = true
        publish()
        if (closed || !wantPlay || generation != epoch) return
        // A stalled synthesis OR decoder prepare must release foreground wake protection.
        timeout?.cancel()
        timeout = later(90_000) {
            if (generation == epoch && wantPlay && !closed) fail("原生朗读起播超时", discardCurrent = currentFile != null)
        }
        fun prepared(file: File?, message: String?) {
            if (generation != epoch || !wantPlay || closed) return
            job = null
            if (file == null) { fail(message ?: "音频合成失败"); return }
            currentFile = file
            try { player.play(file, offsetMs, ready = {
                if (generation == epoch && wantPlay && !closed) {
                    timeout?.cancel(); timeout = null
                    loading = false; playing = true
                    publish(); warmNext()
                }
            }, ended = {
                if (generation == epoch && wantPlay && !closed) {
                    invalidate()
                    clipIndex++; offsetMs = 0; duration = 0; currentFile = null
                    pump()
                }
            }, failed = {
                if (generation == epoch && !closed) fail(it, discardCurrent = true)
            }) } catch (_: Exception) { if (generation == epoch && !closed) fail("音频播放器无法启动", discardCurrent = true) }
        }
        val cached = currentFile ?: nextFile?.takeIf { it.first == clip.key }?.second
        nextFile = null
        if ((cached == null || !cached.isFile) && offsetMs > 0 && !audio.cached(clip)) offsetMs = 0
        if (cached != null && cached.isFile) prepared(cached, null)
        else {
            var completed = false
            val handle = try { audio.obtain(clip) { file, message -> completed = true; prepared(file, message) } }
            catch (_: Exception) { fail("音频合成无法启动"); return }
            if (!completed && generation == epoch) job = handle
            else handle.cancel()
        }
    }

    private fun warmNext() {
        if (prefetch != null || !wantPlay || closed) return
        val next = try {
            chapter!!.clips.getOrNull(clipIndex + 1) ?: run {
                if (chapterIndex + 1 < chapters) load(chapterIndex + 1).clips.firstOrNull() else null
            }
        } catch (_: Exception) { null }
        audio.retain(setOfNotNull(currentClip()?.key, next?.key))
        if (next == null || nextFile?.first == next.key) return
        val epoch = ++prefetchGeneration
        var completed = false
        val handle = try { audio.obtain(next) { file, _ ->
            completed = true
            if (!closed && wantPlay && prefetchGeneration == epoch) {
                prefetch = null
                if (file != null) nextFile = next.key to file
            }
        }
        } catch (_: Exception) { return }
        if (!completed && prefetchGeneration == epoch) prefetch = handle else handle.cancel()
    }

    private fun fail(message: String, discardCurrent: Boolean = false) {
        offsetMs = state().positionMs
        wantPlay = false
        invalidate()
        if (discardCurrent) {
            currentFile = null
            currentClip()?.key?.let { key ->
                if (nextFile?.first == key) nextFile = null
                audio.invalidate(key)
            }
        }
        loading = false
        error = message
        publish()
    }

    override fun close() {
        if (closed) return
        pause()
        closed = true
        try { player.close() } finally { audio.close() }
    }
}
