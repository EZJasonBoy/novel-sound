package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import com.fqapp.fqapp.readaloud.TtsLoudnessAnalyzer
import java.io.File
import java.net.InetAddress
import java.net.Proxy
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Call
import okhttp3.Dns
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/** Audio producers belong to the service, not to a Flutter plugin. */
internal class NativeNarrationAudio(context: Context, private val handler: Handler,
    private var cacheBytes: Long = NativeNarrationOptions.DEFAULT_CACHE_BYTES,
    bookId: String = "", concurrency: Int = 2) : NativeNarrationQueue.Audio {
    private val root = File(context.cacheDir, "native-narration/audio").apply { mkdirs() }
    private val scope = NativeNarrationCache.scope(bookId)
    private val leaseOwner = UUID.randomUUID().toString()
    private val dartCache = File(context.cacheDir, "fq-http-tts-cache-v1")
    private val cache = File(root, scope).apply {
        mkdirs()
        require(canonicalFile.parentFile == root.canonicalFile)
        listFiles()?.filter { it.name.endsWith(".part") }?.forEach { it.delete() }
    }
    private val synth = TtsFileSynthesizer.android(context, handler, "native-narration/staging")
    private val workers = java.util.concurrent.ThreadPoolExecutor(
        concurrency.coerceIn(1, 16), concurrency.coerceIn(1, 16), 30, TimeUnit.SECONDS,
        java.util.concurrent.LinkedBlockingQueue<Runnable>())
    private val jobs = mutableSetOf<NativeNarrationQueue.Cancel>()
    private var pins = emptySet<String>()
    private val speechMarks = mutableMapOf<String, IntArray>()
    private val speechWindows = mutableMapOf<String, NativeNarrationSpeechWindow>()
    private val loudness = mutableMapOf<String, Double>()
    private var closed = false

    override fun obtain(clip: NativeNarrationQueue.Clip, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        require(clip.key.matches(Regex("[a-f0-9]{64}")))
        val destination = File(cache, clip.key)
        val recipe: JSONObject
        val system: Boolean
        try {
            recipe = JSONObject(clip.recipe)
            system = recipe.getString("kind") == "system"
        } catch (_: org.json.JSONException) {
            done(null, "原生音源计划无效")
            return NativeNarrationQueue.Cancel {}
        }
        check(!closed)
        val cancelled = AtomicBoolean(false)
        val id = UUID.randomUUID().toString()
        val call = java.util.concurrent.atomic.AtomicReference<Call?>()
        val socketCancel = java.util.concurrent.atomic.AtomicReference<(() -> Unit)?>()
        var staged: File? = null
        var measuredSpeech: NativeNarrationSpeechWindow? = null
        var measuredLufs: Double? = null
        fun measure(file: File) {
            val analysis = TtsLoudnessAnalyzer.analyze(file) { cancelled.get() || closed || Thread.currentThread().isInterrupted }
            measuredSpeech = analysis?.speech
            measuredLufs = analysis?.lufs
        }
        fun keepAnalysis() {
            if (measuredSpeech == null) speechWindows.remove(clip.key) else speechWindows[clip.key] = measuredSpeech!!
            if (measuredLufs == null) loudness.remove(clip.key) else loudness[clip.key] = measuredLufs!!
        }
        lateinit var cancel: NativeNarrationQueue.Cancel
        cancel = NativeNarrationQueue.Cancel {
            if (cancelled.compareAndSet(false, true)) {
                call.get()?.cancel()
                socketCancel.get()?.invoke()
                synth.cancel(id)
                staged?.delete()
                staged?.let { NativeNarrationSpeechMarks.sidecar(it).delete() }
                jobs.remove(cancel)
            }
        }
        jobs.add(cancel)
        fun finish(file: File?, message: String?) {
            jobs.remove(cancel)
            if (cancelled.get() || closed) { file?.delete(); file?.let { NativeNarrationSpeechMarks.sidecar(it).delete() }; return }
            if (file == null) { done(null, message); return }
            if (file.length() <= 0 || file.length() > LIMIT || !file.renameTo(destination)) {
                file.delete(); NativeNarrationSpeechMarks.sidecar(file).delete(); done(null, "无法保存朗读音频"); return
            }
            NativeNarrationSpeechMarks.sidecar(destination).delete()
            NativeNarrationSpeechMarks.sidecar(file).renameTo(NativeNarrationSpeechMarks.sidecar(destination))
            if (system) speechMarks.remove(clip.key)
            keepAnalysis()
            destination.setLastModified(System.currentTimeMillis())
            done(destination, null)
            prune()
        }
        try {
            if (system) {
                val spec = TtsFileSynthesizer.Spec(id, recipe.getString("text"),
                    recipe.optionalString("engine"), recipe.optionalString("voice"),
                    recipe.getDouble("rate").toFloat(), recipe.getDouble("pitch").toFloat())
                fun synthesize() {
                    synth.synthesize(spec) { file, failure ->
                        if (file == null || cancelled.get() || closed) {
                            finish(file, failure?.message)
                        } else {
                            staged = file
                            workers.execute {
                                val valid = validNarrationWav(file)
                                if (valid) measure(file)
                                handler.post {
                                    staged = null
                                    if (valid) finish(file, null)
                                    else {
                                        file.delete()
                                        finish(null, "系统语音音频不完整或无声")
                                    }
                                }
                            }
                        }
                    }
                }
                if (!destination.isFile) synthesize()
                else workers.execute {
                    val valid = validNarrationWav(destination)
                    if (valid) measure(destination)
                    handler.post {
                        if (!cancelled.get() && !closed) {
                            if (valid && destination.isFile) {
                                jobs.remove(cancel)
                                keepAnalysis()
                                destination.setLastModified(System.currentTimeMillis())
                                done(destination, null)
                            } else {
                                // Replace atomically on success. A decoder may still hold this path.
                                synthesize()
                            }
                        }
                    }
                }
            } else {
                workers.execute {
                    var file: File? = null
                    try {
                        if (destination.isFile && destination.length() > 0) {
                            val marks = NativeNarrationSpeechMarks.read(destination)
                            measure(destination)
                            handler.post {
                                jobs.remove(cancel)
                                if (!cancelled.get() && !closed) {
                                    if (marks == null) speechMarks.remove(clip.key) else speechMarks[clip.key] = marks
                                    keepAnalysis()
                                    destination.setLastModified(System.currentTimeMillis())
                                    done(destination, null)
                                }
                            }
                            return@execute
                        }
                        val marks = NativeNarrationSpeechMarks(recipe.optString("text"))
                        val bytes = NativeNarrationHttp.fetch(recipe, marks, trackCancel = { action ->
                            socketCancel.set(action)
                            if (cancelled.get()) action()
                        }, beforeRequest = {
                            NativeNarrationRequestBudget.shared.await(recipe.optString("budgetSource"),
                                recipe.optInt("budgetCount"), recipe.optInt("budgetMilliseconds")) { cancelled.get() || closed }
                        }) { next ->
                            call.set(next)
                            if (cancelled.get()) next.cancel()
                        }
                        if (!cancelled.get()) {
                            file = File.createTempFile("$id-", ".part", cache)
                            file!!.writeBytes(bytes)
                            NativeNarrationSpeechMarks.publish(file!!, marks.complete())
                            measure(file!!)
                        }
                        val ready = file
                        val timing = marks.complete()
                        handler.post {
                            if (!cancelled.get() && !closed) {
                                if (timing == null) speechMarks.remove(clip.key) else speechMarks[clip.key] = timing
                            }
                            finish(ready, "朗读请求已取消")
                        }
                    } catch (_: Exception) {
                        file?.delete()
                        file?.let { NativeNarrationSpeechMarks.sidecar(it).delete() }
                        handler.post { finish(null, "在线朗读失败，请检查服务或网络") }
                    }
                }
            }
        } catch (_: Exception) { finish(null, "原生音源计划无效") }
        return cancel
    }

    override fun cached(clip: NativeNarrationQueue.Clip): Boolean {
        if (!clip.key.matches(Regex("[a-f0-9]{64}"))) return false
        val file = File(cache, clip.key)
        if (!file.isFile || file.length() <= 0) return false
        val kind = try { JSONObject(clip.recipe).getString("kind") } catch (_: org.json.JSONException) { return false }
        return kind != "system" || validNarrationWav(file)
    }
    override fun timing(clip: NativeNarrationQueue.Clip, text: String, durationMs: Long): NativeNarrationSpeechTiming? =
        NativeNarrationSpeechTiming.create(text, speechMarks[clip.key], durationMs, speechWindows[clip.key])
    fun sourceLufs(clip: NativeNarrationQueue.Clip?) = clip?.let { loudness[it.key] }
    override fun invalidate(key: String) { if (key.matches(Regex("[a-f0-9]{64}"))) {
        val file = File(cache, key); file.delete(); NativeNarrationSpeechMarks.sidecar(file).delete(); speechMarks.remove(key); speechWindows.remove(key); loudness.remove(key)
    } }
    override fun retain(keys: Set<String>) {
        pins = keys
        NativeNarrationCache.retain(root, leaseOwner, scope, keys)
        speechMarks.keys.retainAll(keys); speechWindows.keys.retainAll(keys); loudness.keys.retainAll(keys); prune()
    }
    fun updateBudget(bytes: Long) { cacheBytes = bytes; prune() }
    fun updateConcurrency(value: Int) {
        val limit = value.coerceIn(1, 16)
        if (limit > workers.maximumPoolSize) workers.maximumPoolSize = limit
        workers.corePoolSize = limit
        workers.maximumPoolSize = limit
    }
    private fun prune() {
        val available = (cacheBytes - NativeNarrationCache.dartBytes(dartCache)).coerceAtLeast(0)
        NativeNarrationCache.prune(root, available).forEach { entry ->
            if (entry.substringBeforeLast('/', "") != scope) return@forEach
            val key = entry.substringAfterLast('/')
            speechMarks.remove(key); speechWindows.remove(key); loudness.remove(key)
        }
    }
    override fun close() {
        if (closed) return
        closed = true
        jobs.toList().forEach { it.cancel() }
        synth.close()
        workers.shutdownNow()
        pins = emptySet()
        NativeNarrationCache.retain(root, leaseOwner, scope, emptySet())
        prune()
    }
    companion object { const val LIMIT = 20L * 1024 * 1024 }
}

internal fun JSONObject.optionalString(key: String): String? = if (isNull(key)) null else getString(key)

/** Same-origin audio hops; the validated DNS list is the one OkHttp connects to. */
internal object NativeNarrationHttp {
    fun allowed(address: InetAddress, local: Boolean): Boolean {
        val bytes = address.address.map { it.toInt() and 255 }
        val metadataV6 = bytes == listOf(0xfd, 0, 0x0e, 0xc2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0x54)
        val reserved = bytes.size == 4 && (bytes[0] == 0 || bytes[0] >= 224 ||
            bytes[0] == 192 && bytes[1] == 0 && bytes[2] in setOf(0, 2) ||
            bytes[0] == 198 && (bytes[1] in 18..19 || bytes[1] == 51 && bytes[2] == 100) ||
            bytes[0] == 203 && bytes[1] == 0 && bytes[2] == 113)
        if (address.hostAddress == "169.254.169.254" || address.hostAddress == "100.100.100.200" ||
            metadataV6 || reserved || address.isAnyLocalAddress || address.isMulticastAddress) return false
        val private = address.isLoopbackAddress || address.isSiteLocalAddress || address.isLinkLocalAddress ||
            (bytes.size == 16 && bytes[0] and 0xfe == 0xfc) ||
            (bytes.size == 4 && bytes[0] == 100 && bytes[1] in 64..127)
        return local || !private
    }

    fun fetch(recipe: JSONObject, marks: NativeNarrationSpeechMarks? = null,
        trackCancel: ((() -> Unit) -> Unit)? = null, beforeRequest: () -> Unit = {}, track: (Call) -> Unit): ByteArray {
        val rawUrl = recipe.getString("url")
        val websocket = rawUrl.startsWith("ws://", true) || rawUrl.startsWith("wss://", true)
        val origin = rawUrl.replaceFirst(Regex("^ws:", RegexOption.IGNORE_CASE), "http:")
            .replaceFirst(Regex("^wss:", RegexOption.IGNORE_CASE), "https:").toHttpUrl()
        require(origin.username.isEmpty() && origin.password.isEmpty() && origin.fragment == null)
        val allowLocal = recipe.optBoolean("allowLocalTarget")
        val timeout = recipe.optLong("timeoutMs", 30_000).coerceIn(1000, 90_000)
        val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
            .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
            .callTimeout(timeout, TimeUnit.MILLISECONDS)
            .dns(object : Dns {
                override fun lookup(host: String): List<InetAddress> {
                require(host.trimEnd('.').lowercase() !in setOf("metadata", "metadata.google.internal", "metadata.google"))
                return Dns.SYSTEM.lookup(host).also { addresses ->
                    require(addresses.isNotEmpty() && addresses.all { allowed(it, allowLocal) })
                }
                }
            }).build()
        fun exchange(url: HttpUrl, initial: Boolean): Pair<ByteArray, String> {
            beforeRequest()
            require(url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port &&
                url.username.isEmpty() && url.password.isEmpty() && url.fragment == null)
            val builder = Request.Builder().url(url)
            if (initial) {
                val headers = recipe.getJSONObject("headers")
                headers.keys().forEach { builder.header(it, headers.getString(it)) }
                val raw = recipe.optionalString("body")?.let { java.util.Base64.getDecoder().decode(it) }
                val method = recipe.getString("method")
                val body = if (raw != null || method !in setOf("GET", "HEAD"))
                    (raw ?: ByteArray(0)).toRequestBody(headers.optString("content-type").toMediaTypeOrNull()) else null
                builder.method(method, body)
            }
            val call = client.newCall(builder.build()); track(call)
            val received = try { call.execute() } catch (error: java.io.IOException) {
                if (call.isCanceled()) throw java.util.concurrent.CancellationException()
                throw error
            }
            received.use { response ->
                require(response.isSuccessful)
                val body = response.body ?: error("empty")
                val mediaType = response.header("Content-Type", "").orEmpty().substringBefore(';').trim().lowercase()
                if (initial && (mediaType == "text/event-stream" || recipe.optJSONObject("stream") != null)) {
                    val config = recipe.optJSONObject("stream") ?: JSONObject()
                    val data = NativeNarrationStreams.sse(body.byteStream(), config, marks)
                    return data to if (config.optJSONObject("pcm") != null) "audio/wav"
                        else recipe.optString("audioContentType", "application/octet-stream")
                }
                require(body.contentLength() <= NativeNarrationAudio.LIMIT)
                val data = java.io.ByteArrayOutputStream()
                body.byteStream().use { stream ->
                    val buffer = ByteArray(8192)
                    while (true) {
                        val count = stream.read(buffer); if (count < 0) break
                        require(data.size().toLong() + count <= NativeNarrationAudio.LIMIT)
                        data.write(buffer, 0, count)
                    }
                }
                return data.toByteArray() to response.header("Content-Type", "").orEmpty().substringBefore(';').trim()
            }
        }
        try {
            if (websocket) {
                val builder = Request.Builder().url(origin)
                val headers = recipe.getJSONObject("headers")
                headers.keys().forEach { name ->
                    require(name.lowercase() !in setOf("host", "connection", "upgrade", "content-length", "transfer-encoding") &&
                        !name.startsWith("sec-websocket-", true))
                    builder.header(name, headers.getString(name))
                }
                val config = recipe.optJSONObject("websocket") ?: JSONObject()
                val aborted = AtomicBoolean(false)
                var attempt = 0
                val retry = recipe.optInt("retry", 0).coerceIn(0, 5)
                var data: ByteArray
                while (true) {
                    if (aborted.get()) throw java.util.concurrent.CancellationException()
                    try {
                        beforeRequest()
                        marks?.reset()
                        data = NativeNarrationStreams.websocket(client, builder.build(), config, marks, timeout) { action ->
                            trackCancel?.invoke { aborted.set(true); action() }
                        }
                        break
                    } catch (error: java.io.IOException) {
                        if (aborted.get()) throw java.util.concurrent.CancellationException()
                        if (error is javax.net.ssl.SSLException || attempt >= retry || Thread.currentThread().isInterrupted) throw error
                        Thread.sleep(250L * (++attempt))
                    }
                }
                require(looksLikeAudio(data) || config.optJSONObject("pcm") != null || recipe.optString("audioContentType").startsWith("audio/"))
                validateType(recipe, if (config.optJSONObject("pcm") != null) "audio/wav" else recipe.optString("audioContentType", "application/octet-stream"))
                return data
            }
            var attempt = 0
            val retry = recipe.optInt("retry", 0).coerceIn(0, 5)
            var response: Pair<ByteArray, String>
            while (true) {
                try { marks?.reset(); response = exchange(origin, true); break }
                catch (error: java.io.IOException) {
                    if (error is javax.net.ssl.SSLException || attempt >= retry || Thread.currentThread().isInterrupted) throw error
                    Thread.sleep(250L * (++attempt))
                }
            }
            if (!response.second.startsWith("audio/") && !looksLikeAudio(response.first)) {
                require(response.first.size <= 1024 * 1024)
                val json = JSONTokener(response.first.toString(Charsets.UTF_8)).nextValue()
                marks?.accept(json)
                val extract = recipe.optString("audioExtract").takeIf { it.isNotBlank() }
                val extracted = extract?.let { NativeNarrationStreamProtocol.primitive(NativeNarrationStreamProtocol.atPath(json, it)) }
                val encoding = recipe.optString("audioEncoding").lowercase()
                val inline = if (extracted == null) inlineAudio(json) else if (encoding == "url") null else {
                    val data = if (encoding in setOf("", "base64")) java.util.Base64.getDecoder().decode(extracted.replace(Regex("\\s"), ""))
                        else if (encoding in setOf("text", "utf8", "utf-8")) extracted.toByteArray(Charsets.UTF_8) else error("audio encoding")
                    data to recipe.optString("audioContentType", "application/octet-stream")
                }
                if (inline != null) response = inline
                else {
                    val link = if (encoding == "url" && extracted != null) extracted else findUrl(json) ?: error("no audio")
                    response = exchange(origin.resolve(link) ?: error("url"), false)
                }
            }
            require(response.first.isNotEmpty() && (response.second.startsWith("audio/") || looksLikeAudio(response.first)))
            validateType(recipe, response.second)
            return response.first
        } finally { client.connectionPool.evictAll(); client.dispatcher.executorService.shutdown() }
    }

    private fun validateType(recipe: JSONObject, type: String) {
            recipe.optionalString("responseContentType")?.takeIf { it.isNotEmpty() }?.let { expected ->
                require(type.isEmpty() || expected.equals(type, true) ||
                    Regex(expected, RegexOption.IGNORE_CASE).containsMatchIn(type))
            }
    }

    internal fun looksLikeAudio(data: ByteArray): Boolean {
        fun at(index: Int, value: String) = data.size >= index + value.length &&
            data.copyOfRange(index, index + value.length).toString(Charsets.US_ASCII) == value
        return at(0, "ID3") || at(0, "RIFF") && at(8, "WAVE") || at(0, "OggS") ||
            at(0, "fLaC") || at(4, "ftyp") ||
            data.size > 1 && data[0].toInt() and 255 == 255 && data[1].toInt() and 0xe0 == 0xe0
    }
    private fun inlineAudio(value: Any?, depth: Int = 0): Pair<ByteArray, String>? {
        if (depth > 6) return null
        if (value is String) {
            val type = if (value.startsWith("data:audio/") && value.contains(";base64,")) value.substring(5).substringBefore(';') else "application/octet-stream"
            val raw = if (type.startsWith("audio/")) value.substringAfter(";base64,") else value
            val bytes = try { java.util.Base64.getDecoder().decode(raw.replace(Regex("\\s"), "")) } catch (_: Exception) { return null }
            return if (looksLikeAudio(bytes)) bytes to type else null
        }
        if (value is JSONArray) {
            if (value.length() > 0 && (0 until value.length()).all { value.opt(it) is Int && value.getInt(it) in 0..255 }) {
                val bytes = ByteArray(value.length()) { value.getInt(it).toByte() }
                if (looksLikeAudio(bytes)) return bytes to "application/octet-stream"
            }
            for (i in 0 until value.length()) inlineAudio(value.opt(i), depth + 1)?.let { return it }
        }
        if (value is JSONObject) for (key in value.keys()) inlineAudio(value.opt(key), depth + 1)?.let { return it }
        return null
    }
    private fun findUrl(value: Any?, depth: Int = 0): String? {
        if (depth > 6 || value !is JSONObject) return null
        for (key in listOf("audioUrl", "audio_url", "audioURL", "url", "src"))
            (value.opt(key) as? String)?.takeIf { it.isNotBlank() }?.let { return it.trim() }
        for (key in listOf("data", "result", "payload")) findUrl(value.opt(key), depth + 1)?.let { return it }
        return null
    }
}
