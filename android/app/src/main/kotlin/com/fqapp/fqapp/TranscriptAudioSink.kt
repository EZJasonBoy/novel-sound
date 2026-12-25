package com.fqapp.fqapp

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.exoplayer.audio.AudioSink
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ArrayBlockingQueue

internal data class SpeechFrame(val startUs: Long, val rate: Int, val samples: ShortArray)

/** One opt-in listener. No network, file I/O, model work or waiting on the
 * renderer thread. A slow recognizer falls forward to the current position. */
internal class LiveSpeech(val playerId: Int) {
    val frames = ArrayBlockingQueue<SpeechFrame>(96)
    fun offer(frame: SpeechFrame) {
        if (!frames.offer(frame)) {
            frames.clear()
            frames.offer(frame)
        }
    }
    companion object {
        @Volatile var current: LiveSpeech? = null
    }
}

/** Installed only on clear, audio-only players, before tempo processing. */
@androidx.media3.common.util.UnstableApi
internal class TranscriptAudioSink(private val sink: AudioSink, private val playerId: Int) : AudioSink by sink {
    private var rate = 0
    private var channels = 0
    override fun configure(inputFormat: Format, specifiedBufferSize: Int, outputChannels: IntArray?) {
        sink.configure(inputFormat, specifiedBufferSize, outputChannels)
        channels = inputFormat.channelCount
        rate = if (inputFormat.pcmEncoding == C.ENCODING_PCM_16BIT &&
            inputFormat.drmInitData == null && channels in 1..8) inputFormat.sampleRate else 0
    }

    override fun handleBuffer(buffer: ByteBuffer, presentationTimeUs: Long, encodedAccessUnitCount: Int): Boolean {
        val target = LiveSpeech.current
        if (target?.playerId != playerId || rate !in 16000..192000 || presentationTimeUs < 0) {
            return sink.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount)
        }
        val position = buffer.position()
        val copy = buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        val consumed = sink.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount)
        // Media3 may retry the same buffer. Forward only newly consumed frames.
        val count = (buffer.position() - position) / (2 * channels)
        if (count in 1..65536 && LiveSpeech.current === target) {
            val mono = ShortArray(count) {
                var sum = 0
                repeat(channels) { sum += copy.short.toInt() }
                (sum / channels).toShort()
            }
            target.offer(SpeechFrame(presentationTimeUs + position * 500000L / channels / rate, rate, mono))
        }
        return consumed
    }
}
