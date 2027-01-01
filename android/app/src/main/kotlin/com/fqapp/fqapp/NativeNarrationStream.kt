package com.fqapp.fqapp

// Adapted from Legado NG 18f1160b TtsWebSocketProtocol/TtsStreamingAudio.
// SPDX-License-Identifier: GPL-3.0-or-later
import java.io.ByteArrayOutputStream
import java.io.FilterInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

internal class NativeNarrationStreamProtocol(
    val config: JSONObject,
    private val marks: NativeNarrationSpeechMarks? = null,
) {
    private val audio = ByteArrayOutputStream()
    var finished = false
        private set
    val size get() = audio.size()
    private val limit = config.optInt("maxAudioBytes", MAX_AUDIO).takeIf { it > 0 }?.coerceAtMost(MAX_AUDIO) ?: MAX_AUDIO
    val openMessages get() = messages(config.optJSONArray("openMessages"))
    fun append(data: ByteArray) {
        require(size.toLong() + data.size <= limit) { "流式朗读音频超过大小限制" }
        audio.write(data)
    }
    fun binary(data: ByteArray) { if (config.optBoolean("binaryAudio", true)) append(data) }
    fun text(message: String): List<String> {
        require(message.length <= MAX_MESSAGE && message.toByteArray(Charsets.UTF_8).size <= MAX_MESSAGE)
        val root = try { JSONTokener(message).nextValue() } catch (_: org.json.JSONException) { return emptyList() }
        marks?.accept(root)
        val rules = config.optJSONArray("textRules")
        val outgoing = ArrayList<String>()
        if (rules != null && rules.length() > 0) {
            require(rules.length() <= 128)
            for (i in 0 until rules.length()) {
                val rule = rules.getJSONObject(i)
                val value = primitive(atPath(root, rule.getString("matchPath")))
                val matches = when {
                    rule.has("equals") -> value == primitive(rule.opt("equals"))
                    rule.has("notEquals") -> value != null && value != primitive(rule.opt("notEquals"))
                    else -> value != null
                }
                if (!matches) continue
                require(!rule.has("errorPath")) { "流式朗读服务返回错误" }
                outgoing.addAll(messages(rule.optJSONArray("sendMessages")))
                rule.optString("audioPath").takeIf { it.isNotEmpty() }?.let { path ->
                    primitive(atPath(root, path))?.let { decode(it, rule.optString("audioEncoding", "base64")) }
                }
                finished = finished || rule.optBoolean("finish")
            }
        } else if (root is JSONObject) {
            val data = listOf("audioBase64", "audio_base64", "audio", "audioContent", "audio_content")
                .firstNotNullOfOrNull { root.opt(it)?.takeUnless { value -> value == JSONObject.NULL } }
            if (data is String) decode(data, "base64")
            else if (data is JSONArray && data.length() > 0) {
                require((0 until data.length()).all { data.opt(it) is Int && data.getInt(it) in 0..255 })
                append(ByteArray(data.length()) { data.getInt(it).toByte() })
            }
            require(root.isNull("error") || root.opt("error") == false) { "流式朗读服务返回错误" }
            finished = finished || root.optBoolean("done") || root.optBoolean("isFinal") || root.optString("type") == "done"
        }
        return outgoing
    }
    private fun decode(value: String, encoding: String) {
        when (encoding.lowercase()) {
            "", "base64" -> append(Base64.getDecoder().decode(value.substringAfter(";base64,", value).replace(Regex("\\s"), "")))
            "text", "utf8", "utf-8" -> append(value.toByteArray(Charsets.UTF_8))
            else -> error("不支持的流式朗读音频编码")
        }
    }
    fun finishAudio(): ByteArray {
        require(size > 0) { "流式朗读服务没有返回音频" }
        val pcm = config.optJSONObject("pcm") ?: return audio.toByteArray()
        val rate = pcm.optInt("sampleRate", pcm.optInt("sample_rate"))
        val channels = pcm.optInt("channels", 1)
        val bits = pcm.optInt("bitsPerSample", pcm.optInt("bits_per_sample", 16))
        require(rate in 8000..384000 && channels in 1..8 && bits in setOf(8, 16, 24, 32))
        val alignment = channels * bits / 8
        require(size % alignment == 0) { "PCM 音频不完整" }
        val buffer = ByteBuffer.allocate(44 + size).order(ByteOrder.LITTLE_ENDIAN)
        buffer.put("RIFF".toByteArray()).putInt(size + 36).put("WAVEfmt ".toByteArray()).putInt(16)
            .putShort(1.toShort()).putShort(channels.toShort()).putInt(rate).putInt(rate * alignment)
            .putShort(alignment.toShort()).putShort(bits.toShort()).put("data".toByteArray()).putInt(size)
            .put(audio.toByteArray())
        return buffer.array()
    }
    companion object {
        const val MAX_AUDIO = 20 * 1024 * 1024
        const val MAX_MESSAGE = 1024 * 1024
        fun primitive(value: Any?): String? = if (value is String || value is Number || value is Boolean) value.toString() else null
        fun messages(value: JSONArray?): List<String> {
            if (value == null) return emptyList()
            require(value.length() <= 128)
            return (0 until value.length()).mapNotNull { value.opt(it).takeUnless { item -> item == JSONObject.NULL }?.toString() }
        }
        fun atPath(value: Any?, path: String): Any? {
            var current = value
            val normalized = path.trim().removePrefix("$").removePrefix(".")
            if (normalized.isEmpty()) return current
            for (part in normalized.split('.').filter { it.isNotEmpty() }) {
                val name = part.substringBefore('[')
                if (name.isNotEmpty()) current = (current as? JSONObject)?.opt(name) ?: return null
                val brackets = part.substring(name.length)
                if (brackets.isNotEmpty() && !Regex("(\\[\\d+\\])+").matches(brackets)) return null
                for (match in Regex("\\[(\\d+)]").findAll(brackets)) {
                    val index = match.groupValues[1].toIntOrNull() ?: return null
                    current = (current as? JSONArray)?.opt(index) ?: return null
                }
            }
            return current.takeUnless { it == JSONObject.NULL }
        }
    }
}

internal object NativeNarrationStreams {
    fun sse(input: InputStream, config: JSONObject, marks: NativeNarrationSpeechMarks?): ByteArray {
        val protocol = NativeNarrationStreamProtocol(config, marks)
        val prefix = config.optString("dataPrefix", "data:")
        require(prefix.isNotEmpty() && prefix.length <= 256)
        val done = config.optString("doneData", "[DONE]")
        val data = ArrayList<String>()
        var eventSize = 0
        var finished = false
        fun consume() {
            if (data.isEmpty()) return
            val message = data.joinToString("\n"); data.clear(); eventSize = 0
            if (message.trim() == done) finished = true
            else { protocol.text(message); finished = protocol.finished }
        }
        val bounded = object : FilterInputStream(input) {
            var total = 0L
            override fun read(): Int = super.read().also { if (it >= 0) { total++; require(total <= 40L * 1024 * 1024) } }
            override fun read(bytes: ByteArray, offset: Int, length: Int): Int = `in`.read(bytes, offset, length).also {
                if (it > 0) { total += it; require(total <= 40L * 1024 * 1024) }
            }
        }
        bounded.bufferedReader(Charsets.UTF_8).use { reader ->
            while (!finished) {
                val line = reader.readLine() ?: break
                require(line.length <= NativeNarrationStreamProtocol.MAX_MESSAGE)
                if (line.isEmpty()) consume()
                else if (line.startsWith(prefix)) {
                    val next = line.removePrefix(prefix).removePrefix(" ")
                    eventSize += next.toByteArray(Charsets.UTF_8).size
                    require(eventSize <= NativeNarrationStreamProtocol.MAX_MESSAGE)
                    data.add(next)
                }
            }
            if (!finished) consume()
        }
        require(finished || config.optBoolean("finishOnEof", true)) { "SSE 连接在完成事件前关闭" }
        return protocol.finishAudio()
    }

    private sealed interface Event {
        data object Open : Event
        data class Text(val value: String) : Event
        data class Binary(val value: ByteArray) : Event
        data class Closed(val code: Int) : Event
        data class Failed(val error: Throwable) : Event
    }
    fun websocket(client: OkHttpClient, request: Request, config: JSONObject, marks: NativeNarrationSpeechMarks?,
        timeoutMs: Long, trackCancel: ((() -> Unit) -> Unit)?): ByteArray {
        val protocol = NativeNarrationStreamProtocol(config, marks)
        val events = LinkedBlockingQueue<Event>(64)
        val overflow = java.util.concurrent.atomic.AtomicBoolean(false)
        val wireBytes = java.util.concurrent.atomic.AtomicLong()
        fun offer(event: Event, socket: WebSocket) {
            if (!events.offer(event)) { overflow.set(true); socket.cancel() }
        }
        val listener = object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) { offer(Event.Open, webSocket) }
            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text.length > NativeNarrationStreamProtocol.MAX_MESSAGE ||
                    wireBytes.addAndGet(text.toByteArray(Charsets.UTF_8).size.toLong()) > 40L * 1024 * 1024) { overflow.set(true); webSocket.cancel() }
                else offer(Event.Text(text), webSocket)
            }
            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                if (bytes.size > NativeNarrationStreamProtocol.MAX_AUDIO ||
                    wireBytes.addAndGet(bytes.size.toLong()) > 40L * 1024 * 1024) { overflow.set(true); webSocket.cancel() }
                else offer(Event.Binary(bytes.toByteArray()), webSocket)
            }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(code, null) }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { offer(Event.Closed(code), webSocket) }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { offer(Event.Failed(t), webSocket) }
        }
        val socket = client.newWebSocket(request, listener)
        trackCancel?.invoke { socket.cancel(); events.offer(Event.Failed(java.util.concurrent.CancellationException())) }
        val start = System.nanoTime()
        fun elapsed() = (System.nanoTime() - start) / 1_000_000
        fun seconds(key: String) = config.optInt(key, 15).takeIf { it > 0 }?.coerceAtMost(300) ?: 15
        var opened = false
        var lastAudioAt = 0L
        var receivedAudio = false
        fun send(messages: List<String>) { for (message in messages) {
            require(message.toByteArray(Charsets.UTF_8).size <= NativeNarrationStreamProtocol.MAX_MESSAGE)
            check(socket.send(message)) { "WebSocket 消息发送失败" }
        } }
        fun process(event: Event): Boolean {
            val before = protocol.size
            when (event) {
                Event.Open -> { opened = true; lastAudioAt = elapsed(); send(protocol.openMessages) }
                is Event.Text -> send(protocol.text(event.value))
                is Event.Binary -> protocol.binary(event.value)
                is Event.Closed -> {
                    check(config.optBoolean("finishOnClose") && protocol.size > 0 && event.code == 1000) { "WebSocket 连接在完成事件前关闭" }
                    return true
                }
                is Event.Failed -> throw event.error
            }
            if (protocol.size > before) { receivedAudio = true; lastAudioAt = elapsed() }
            return protocol.finished
        }
        try {
            while (true) {
                check(!overflow.get()) { "WebSocket 消息过多或过大" }
                val phase = if (!opened) seconds("connectTimeout") * 1000L - elapsed()
                    else (if (receivedAudio) seconds("idleTimeout") else seconds("firstAudioTimeout")) * 1000L - (elapsed() - lastAudioAt)
                val remaining = minOf(timeoutMs - elapsed(), phase)
                if (remaining <= 0) throw java.net.SocketTimeoutException("WebSocket 朗读等待超时")
                val event = events.poll(remaining, TimeUnit.MILLISECONDS) ?: throw java.net.SocketTimeoutException("WebSocket 朗读等待超时")
                if (process(event)) break
            }
            val grace = config.optInt("finishGrace").coerceIn(0, 2000)
            val deadline = minOf(timeoutMs, elapsed() + grace)
            while (grace > 0 && elapsed() < deadline) {
                val event = events.poll((deadline - elapsed()).coerceAtLeast(1), TimeUnit.MILLISECONDS) ?: break
                if (event is Event.Closed) break
                process(event)
            }
            return protocol.finishAudio()
        } finally { socket.close(1000, null); socket.cancel(); events.clear() }
    }
}
