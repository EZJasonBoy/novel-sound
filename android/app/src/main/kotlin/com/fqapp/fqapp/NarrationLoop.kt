package com.fqapp.fqapp

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import java.io.File

/** Auxiliary output only. Never request audio focus or publish a media session. */
internal class NarrationLoop(
    private val allowed: Set<String>,
    private val onFailure: () -> Unit,
    private val onCompleted: ((String) -> Unit)? = null,
    private val createPlayer: () -> MediaPlayer = { MediaPlayer() },
) {
    private var player: MediaPlayer? = null
    private var track: String? = null
    private var source: String? = null
    private var gain = 0f
    private var prepared = false
    private var held = false
    var manuallyPaused = false
        private set
    private var selectionRevision = 0L
    private var resumeTrack: String? = null
    private var resumePosition = 0

    fun reset() {
        release()
        resumeTrack = null
        resumePosition = 0
        manuallyPaused = false
    }

    fun setPaused(paused: Boolean, applyNow: Boolean = true) {
        manuallyPaused = paused
        if (applyNow) syncPlayback()
    }

    fun authorize(allowed: Boolean) {
        held = !allowed
        syncPlayback()
    }

    private fun syncPlayback() {
        val current = player ?: return
        if (!prepared) return
        try {
            if (held || manuallyPaused) {
                if (current.isPlaying) current.pause()
            } else if (!current.isPlaying) current.start()
        } catch (_: IllegalStateException) { onFailure() }
    }

    fun hold() {
        held = true
        syncPlayback()
    }

    fun update(context: Context, key: String?, level: Float, resolve: (String) -> String) {
        gain = level.coerceIn(0f, .6f)
        if (key == null || key !in allowed || gain == 0f) {
            release()
            return
        }
        if (track == key && player != null) {
            if (prepared) {
                player?.setVolume(gain, gain)
                if (held && !manuallyPaused) player?.start()
            }
            held = false
            return
        }
        release()
        val next = createPlayer()
        selectionRevision++
        player = next
        track = key
        try {
            next.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            context.assets.openFd(resolve("assets/narration/$key.m4a")).use {
                next.setDataSource(it.fileDescriptor, it.startOffset, it.length)
            }
            next.isLooping = true
            next.setOnErrorListener { failed, _, _ ->
                if (player === failed) onFailure()
                true
            }
            next.setOnPreparedListener {
                if (player === it) {
                    prepared = true
                    try {
                        it.setVolume(gain, gain)
                        if (!held && !manuallyPaused) it.start()
                    } catch (_: IllegalStateException) {
                        onFailure()
                    }
                }
            }
            next.prepareAsync()
        } catch (error: Exception) {
            release()
            throw error
        }
    }

    /** A local layer uses an owned copy or an authorized SAF reference. */
    fun updateLocal(context: Context, path: String, id: String, level: Float, loop: Boolean,
                    allowedToPlay: Boolean = true, referenceRoot: String? = null) {
        gain = level.coerceIn(0f, .6f)
        val reference = path.startsWith("content:")
        val file = if (reference) null else File(path).canonicalFile
        if (reference) require(ReadAloudMusicLibraryBridge.isRegistered(context, id, path) ||
            referenceRoot != null && ReadAloudMusicLibraryBridge.canRead(context, referenceRoot, path)) { "音频引用失效，请重新定位或授权" }
        else {
            val owned = File(context.filesDir, "read-aloud-music").canonicalFile
            require(file != null && file.parentFile == owned && file.isFile) { "Local background track is unavailable" }
        }
        val key = "local:$id"
        if (track == key && source == path && player != null) {
            player?.isLooping = loop
            if (prepared) {
                player?.setVolume(gain, gain)
            }
            held = !allowedToPlay
            syncPlayback()
            return
        }
        release()
        val next = createPlayer()
        selectionRevision++
        player = next
        track = key
        source = path
        held = !allowedToPlay
        try {
            next.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            if (reference) next.setDataSource(context, Uri.parse(path)) else next.setDataSource(file!!.absolutePath)
            next.isLooping = loop
            next.setOnErrorListener { failed, _, _ ->
                if (player === failed) { release(); onFailure() }
                true
            }
            next.setOnCompletionListener { finished ->
                if (player === finished && !held && !manuallyPaused) {
                    held = true
                    onCompleted?.invoke(id)
                }
            }
            next.setOnPreparedListener {
                if (player === it) {
                    prepared = true
                    try {
                        it.setVolume(gain, gain)
                        if (resumeTrack == key && resumePosition > 0) {
                            it.seekTo(resumePosition.coerceAtMost(it.duration.coerceAtLeast(0)))
                        }
                        if (!held && !manuallyPaused) it.start()
                    } catch (_: IllegalStateException) { onFailure() }
                }
            }
            next.prepareAsync()
        } catch (error: Exception) { release(); throw error }
    }

    fun release() {
        val previous = player
        if (prepared && track.orEmpty().startsWith("local:")) {
            try {
                resumeTrack = track
                resumePosition = previous?.currentPosition ?: 0
            } catch (_: IllegalStateException) { }
        }
        if (previous != null || track != null) selectionRevision++
        player = null
        track = null
        source = null
        prepared = false
        held = false
        previous?.release()
    }

    fun snapshot(): Map<String, Any?> {
        val identity = mapOf("trackId" to track?.removePrefix("local:"),
            "revision" to selectionRevision, "manualPaused" to manuallyPaused,
            "loading" to (player != null && !prepared), "seekable" to prepared)
        return try { identity + mapOf(
            "position" to if (prepared) player?.currentPosition ?: 0 else 0,
            "duration" to if (prepared) player?.duration ?: 0 else 0,
            "playing" to (prepared && player?.isPlaying == true)) }
        catch (_: IllegalStateException) { identity }
    }

    fun seek(id: String, milliseconds: Int, revision: Long? = null) {
        if (!prepared || track != "local:$id") return
        if (revision != null && revision != selectionRevision) return
        val current = player ?: return
        current.seekTo(milliseconds.coerceIn(0, current.duration.coerceAtLeast(0)))
    }
}
