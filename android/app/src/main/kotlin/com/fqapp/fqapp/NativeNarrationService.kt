package com.fqapp.fqapp

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.media.app.NotificationCompat.MediaStyle
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import java.io.File
import org.json.JSONObject

/** The only owners here are Android service, queue and files. No FlutterEngine lease. */
class NativeNarrationService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var plan: NativeNarrationPlan? = null
    private var queue: NativeNarrationQueue? = null
    private var player: ExoPlayer? = null
    private var owner = ""
    private var interrupted = false
    private var persistenceEpoch = 0L
    private var startRequest = 0L
    private var startEpoch = 0
    private val storage = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val sleep = NativeNarrationSleep(SystemClock::elapsedRealtime)
    private lateinit var session: MediaSessionCompat
    private lateinit var focus: AndroidNarrationFocus
    private lateinit var lock: PowerManager.WakeLock
    private lateinit var wake: ListenWakeLease
    private var wifiLock: android.net.wifi.WifiManager.WifiLock? = null
    private var receiverRegistered = false
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) command("pause")
        }
    }
    private val tick = object : Runnable {
        override fun run() {
            if (sleep.consumeIfDue()) command("pause")
            queue?.state()?.let { publish(it) }
            handler.postDelayed(this, 1000)
        }
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onCreate() {
        super.onCreate()
        instance = this
        val notifications = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, "后台朗读", NotificationManager.IMPORTANCE_LOW))
        lock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:native-narration").apply { setReferenceCounted(false) }
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? android.net.wifi.WifiManager
        @Suppress("DEPRECATION")
        wifiLock = wifi?.createWifiLock(android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "$packageName:native-narration")
            ?.apply { setReferenceCounted(false) }
        wake = ListenWakeLease({
            lock.acquire(it)
            try { wifiLock?.let { if (!it.isHeld) it.acquire() } } catch (_: RuntimeException) { /* CPU protection remains active. */ }
        }, {
            if (lock.isHeld) lock.release()
            wifiLock?.let { if (it.isHeld) it.release() }
        },
            { task, delay -> handler.postDelayed(task, delay) }, { handler.removeCallbacks(it) })
        focus = AndroidNarrationFocus(this, handler) { _, action ->
            when (action) {
                "interruptionPause" -> { interrupted = queue?.state()?.wantPlay == true; queue?.pause() }
                "interruptionResume" -> if (interrupted) { interrupted = false; queue?.resume() }
                "interruptionStop" -> command("pause")
            }
        }
        session = MediaSessionCompat(this, "native-narration").apply {
            setCallback(object : MediaSessionCompat.Callback() {
                override fun onPlay() { command("play") }
                override fun onPause() { command("pause") }
                override fun onStop() { command("stop") }
                override fun onSkipToNext() { command("next") }
                override fun onSkipToPrevious() { command("prev") }
                override fun onSeekTo(pos: Long) { queue?.seek(pos) }
            })
            isActive = true
        }
        registerReceiver(noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        receiverRegistered = true
        handler.post(tick)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val path = intent?.getStringExtra("plan")
        if (path == null) {
            if (intent?.getStringExtra("owner") == owner) command(intent.action.orEmpty())
            if (queue == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        val request = intent.getLongExtra("request", -1)
        if (request != pendingRequest || startCallback == null) {
            if (queue == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        startRequest = request
        val epoch = ++startEpoch
        try {
            foreground("正在接管朗读", false)
            wake.update(true)
            storage.execute {
                try {
                    val next = NativeNarrationPlan(root(this), path)
                    for (i in 0 until next.count) next.chapter(i)
                    handler.post { if (epoch == startEpoch) install(next, intent!!, startId) }
                } catch (_: Exception) {
                    handler.post { if (epoch == startEpoch) {
                        completeStart(startRequest, "原生朗读计划不完整，请重新准备")
                        stopSelf(startId)
                    } }
                }
            }
        } catch (_: Exception) {
            completeStart(startRequest, "系统拒绝启动原生朗读服务")
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun install(next: NativeNarrationPlan, intent: Intent, startId: Int) {
        try {
            queue?.close(); focus.session.clear()
            plan = next; owner = next.manifest.getString("owner")
            persistenceEpoch = persistenceGeneration.incrementAndGet()
            getSharedPreferences("native-narration", MODE_PRIVATE).edit().putString("plan", next.directory.path).apply()
            sleep.restore(intent.getLongExtra("sleepDeadlineMs", -1).takeIf { it >= 0 },
                intent.getIntExtra("sleepChapter", -1))
            interrupted = false
            val decoder = ExoPlayer.Builder(this).build()
            player = decoder
            val adapter = object : NativeNarrationQueue.Player {
                private var listener: Player.Listener? = null
                override val positionMs get() = decoder.currentPosition
                override val durationMs get() = decoder.duration.coerceAtLeast(0)
                override fun play(file: File, positionMs: Long, ready: () -> Unit, ended: () -> Unit, failed: (String) -> Unit) {
                    stop()
                    var notified = false
                    listener = object : Player.Listener {
                        override fun onPlaybackStateChanged(state: Int) {
                            if (state == Player.STATE_READY && !notified) { notified = true; ready() }
                            if (state == Player.STATE_ENDED) ended()
                        }
                        override fun onPlayerError(error: PlaybackException) { failed("原生音频播放失败") }
                    }.also { decoder.addListener(it) }
                    val recipe = queue?.currentClip()?.recipe?.let(::JSONObject)
                    val captured = listener
                    val rate = recipe?.optDouble("playbackRate", 1.0)?.toFloat() ?: 1f
                    val volume = recipe?.optDouble("volume", 1.0)?.toFloat()?.coerceIn(0f, 1f) ?: 1f
                    fun begin(gain: Float) {
                        if (listener !== captured) return
                        decoder.setPlaybackSpeed(rate)
                        decoder.volume = volume * gain
                        decoder.setMediaItem(MediaItem.fromUri(Uri.fromFile(file)), positionMs)
                        decoder.prepare(); decoder.playWhenReady = true
                    }
                    if (recipe?.optBoolean("balance") == true) {
                        storage.execute {
                            val gain = try { nativeNarrationGain(file) } catch (_: Exception) { 1f }
                            handler.post { begin(gain) }
                        }
                    } else begin(1f)
                }
                override fun stop() { listener?.let { decoder.removeListener(it) }; listener = null; decoder.stop() }
                override fun close() { stop(); decoder.release() }
            }
            queue = NativeNarrationQueue(next.count, next::chapter, NativeNarrationAudio(this, handler), adapter,
                { delay, task ->
                    val runnable = Runnable(task); handler.postDelayed(runnable, delay)
                    NativeNarrationQueue.Cancel { handler.removeCallbacks(runnable) }
                }, ::publish)
            val expired = sleep.consumeIfDue(intent.getIntExtra("chapter", 0))
            val autoplay = intent.getBooleanExtra("autoplay", true) && !expired
            val granted = !autoplay || focus.session.acquire(owner)
            queue!!.open(intent.getIntExtra("chapter", 0), intent.getIntExtra("clip", 0),
                intent.getLongExtra("positionMs", 0), autoplay && granted)
            if (!granted) throw IllegalStateException("无法获取音频焦点")
            completeStart(startRequest, null)
        } catch (_: Exception) {
            completeStart(startRequest, "原生朗读接管失败，请重新准备章节")
            stopSelf(startId)
        }
    }

    internal fun command(action: String, chapter: Int? = null, clip: Int = 0, positionMs: Long = 0) {
        val active = queue ?: return
        when (action) {
            "play" -> {
                interrupted = false
                if (focus.session.acquire(owner)) {
                    if (active.state().ended) active.open(active.state().chapter) else active.resume()
                }
            }
            "pause" -> { interrupted = false; active.pause(); focus.session.release(owner) }
            "stop" -> { command("pause"); stopSelf() }
            "next", "prev", "chapter" -> {
                interrupted = false
                val index = chapter ?: (active.state().chapter + if (action == "next") 1 else -1)
                if (index in 0 until (plan?.count ?: 0)) {
                    val play = active.state().wantPlay
                    active.open(index, clip, positionMs, play)
                }
            }
            "seek" -> active.seek(positionMs)
            "textSeek" -> {
                val index = chapter ?: active.state().chapter
                if (index in 0 until (plan?.count ?: 0) &&
                    !(index == active.state().chapter && clip == active.state().clip && active.seekText(positionMs.toInt()))) {
                    active.open(index, clip, 0, active.state().wantPlay)
                }
            }
            "sleep" -> {
                sleep.set(positionMs, chapter ?: -1)
                if (sleep.consumeIfDue(active.state().chapter)) command("pause")
            }
        }
    }

    private fun foreground(subtitle: String, playing: Boolean) {
        fun action(label: String, command: String, icon: Int): NotificationCompat.Action {
            val intent = Intent(this, NativeNarrationService::class.java).setAction(command)
                .setData(Uri.fromParts("native-narration", "$owner:$command", null)).putExtra("owner", owner)
            return NotificationCompat.Action(icon, label, PendingIntent.getService(this, 0, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(plan?.manifest?.optString("title") ?: "后台朗读")
            .setContentText(subtitle).setOnlyAlertOnce(true).setOngoing(playing)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setStyle(MediaStyle().setMediaSession(session.sessionToken).setShowActionsInCompactView(0, 1, 2))
            .addAction(action("上一章", "prev", android.R.drawable.ic_media_previous))
            .addAction(action(if (playing) "暂停" else "继续", if (playing) "pause" else "play",
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play))
            .addAction(action("下一章", "next", android.R.drawable.ic_media_next))
            .addAction(action("停止", "stop", android.R.drawable.ic_menu_close_clear_cancel))
        if (launch != null) notification.setContentIntent(PendingIntent.getActivity(this, 0, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        ServiceCompat.startForeground(this, NOTIFICATION, notification.build(),
            if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0)
    }

    private fun publish(state: NativeNarrationQueue.State) {
        if (state.wantPlay && sleep.consumeIfDue(state.chapter)) {
            command("pause"); return
        }
        if (state.ended) sleep.completed()
        try {
            wake.update(state.wantPlay)
            foreground(state.error ?: queue?.currentChapter()?.title ?: "正在准备", state.wantPlay)
            session.setMetadata(MediaMetadataCompat.Builder()
                .putString(MediaMetadataCompat.METADATA_KEY_TITLE, plan?.manifest?.optString("title"))
                .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, queue?.currentChapter()?.title)
                .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, state.durationMs).build())
            session.setPlaybackState(PlaybackStateCompat.Builder()
                .setActions(PlaybackStateCompat.ACTION_PLAY or PlaybackStateCompat.ACTION_PAUSE or
                    PlaybackStateCompat.ACTION_STOP or PlaybackStateCompat.ACTION_SKIP_TO_NEXT or
                    PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS or PlaybackStateCompat.ACTION_SEEK_TO)
                .setState(if (state.loading) PlaybackStateCompat.STATE_BUFFERING else if (state.playing)
                    PlaybackStateCompat.STATE_PLAYING else PlaybackStateCompat.STATE_PAUSED,
                    state.positionMs, 1f, SystemClock.elapsedRealtime()).build())
            if (!state.wantPlay && !interrupted) focus.session.release(owner)
            val directory = plan?.directory ?: return
            val saved = JSONObject(mapOf("chapter" to state.chapter, "clip" to state.clip,
                "positionMs" to state.positionMs, "offset" to queue?.currentTextOffset())).toString()
            val epoch = persistenceEpoch
            storage.execute {
                try {
                    if (persistenceGeneration.get() != epoch) return@execute
                    val temporary = File(directory, "position-$epoch.tmp")
                    temporary.writeText(saved)
                    if (persistenceGeneration.get() == epoch) temporary.renameTo(File(directory, "position.json"))
                    else temporary.delete()
                } catch (_: Exception) { /* A disk error must not strand a decoder or wake lease. */ }
            }
        } catch (_: Exception) {
            // Fail closed if foreground publication/wake ownership fails.
            wake.clear()
            if (state.wantPlay) queue?.pause()
        }
    }

    // Read on the platform thread. Never forward snapshot() to diagnostics:
    // its chapter text, plan path and owner belong only to the playback UI.
    internal fun playbackStatus(): Map<String, Boolean>? {
        val state = queue?.state() ?: return null
        return mapOf(
            "nativeNarrationActive" to true,
            "nativeNarrationLoading" to state.loading,
            "nativeNarrationFailed" to (state.error != null),
            "listenServiceRunning" to true,
            "listenPlayWhenReady" to state.wantPlay,
            "listenPlaying" to state.playing,
            "listenCpuLockHeld" to lock.isHeld,
            "listenWifiLockHeld" to (runCatching { wifiLock?.isHeld }.getOrNull() == true),
            "narrationSessionFocusHeld" to focus.session.canPlay(owner)
        )
    }

    internal fun snapshot(): Map<String, Any?>? {
        val state = queue?.state() ?: return null
        val chapter = queue?.currentChapter()
        val clip = queue?.currentClip()
        return mapOf("owner" to owner, "plan" to plan?.directory?.path, "bookId" to plan?.manifest?.getString("bookId"),
            "chapter" to state.chapter, "chapterId" to chapter?.id, "title" to chapter?.title,
            "text" to chapter?.text, "clip" to state.clip, "start" to (clip?.start ?: chapter?.text?.length ?: 0), "end" to (clip?.end ?: chapter?.text?.length ?: 0),
            "offset" to queue?.currentTextOffset(),
            "positionMs" to state.positionMs, "durationMs" to state.durationMs, "wantPlay" to state.wantPlay,
            "playing" to state.playing, "loading" to state.loading, "ended" to state.ended, "error" to state.error,
            "sleepRemainingMs" to sleep.remainingMs, "sleepChapter" to sleep.chapter)
    }

    override fun onTaskRemoved(rootIntent: Intent?) { command("stop"); super.onTaskRemoved(rootIntent) }
    override fun onDestroy() {
        ++startEpoch
        try { queue?.close() } finally {
            queue = null; player = null
            try { focus.session.clear() } finally { wake.clear() }
            handler.removeCallbacksAndMessages(null)
            if (receiverRegistered) unregisterReceiver(noisy)
            session.isActive = false; session.release()
            @Suppress("DEPRECATION")
            stopForeground(true)
            if (instance === this) instance = null
            completeStart(startRequest, "原生朗读服务已停止")
            storage.shutdown()
            super.onDestroy()
        }
    }
    companion object {
        private const val CHANNEL = "listen_playback"
        private const val NOTIFICATION = 4268
        internal var instance: NativeNarrationService? = null
            private set
        private val persistenceGeneration = java.util.concurrent.atomic.AtomicLong()
        private val startHandler by lazy { Handler(Looper.getMainLooper()) }
        private var startTimeout: Runnable? = null
        private var pendingRequest = 0L
        private var pendingOwner = ""
        private var startCallback: ((String?) -> Unit)? = null
        internal fun saved(context: Context): String? = try {
            val path = context.getSharedPreferences("native-narration", MODE_PRIVATE).getString("plan", null)
            if (path == null) null else {
                val plan = NativeNarrationPlan(root(context), path)
                val positionFile = File(plan.directory, "position.json")
                val live = instance?.takeIf { it.owner == plan.manifest.getString("owner") }?.queue?.state()
                val position = if (live != null) JSONObject(mapOf("chapter" to live.chapter, "clip" to live.clip,
                    "positionMs" to live.positionMs, "offset" to instance?.queue?.currentTextOffset())) else JSONObject(positionFile.readText())
                val chapterIndex = position.getInt("chapter")
                val chapter = plan.chapter(chapterIndex)
                val clipIndex = position.getInt("clip")
                val offset = position.optInt("offset", chapter.clips.getOrNull(clipIndex)?.start ?: chapter.text.length)
                    .coerceIn(0, chapter.text.length)
                val content = JSONObject(File(plan.directory, "$chapterIndex.json").readText()).optString("sourceContent", chapter.text)
                JSONObject().put("version", 1).put("bookId", plan.manifest.getString("bookId"))
                    .put("title", plan.manifest.getString("title")).put("cover", plan.manifest.optString("cover"))
                    .put("chapterId", chapter.id).put("chapters", plan.manifest.getJSONArray("chapters"))
                    .put("content", content).put("offset", offset).put("time", positionFile.lastModified())
                    .put("preferences", plan.manifest.optJSONObject("preferences"))
                    .put("httpRuleId", plan.manifest.opt("httpRuleId"))
                    .put("nativePlan", path).put("nativeOwner", plan.manifest.getString("owner"))
                    .put("nativeChapter", chapterIndex).put("nativeClip", clipIndex)
                    .put("nativeText", chapter.text).put("nativePositionMs", position.getLong("positionMs"))
                    .put("nativeActive", instance?.owner == plan.manifest.getString("owner"))
                    .put("localOnly", true).toString()
            }
        } catch (_: Exception) { null }
        internal fun root(context: Context) = File(context.filesDir, "native-narration/plans").apply { mkdirs() }
        internal fun start(context: Context, path: String, chapter: Int, clip: Int, positionMs: Long, autoplay: Boolean,
            sleepRemainingMs: Long = -1, sleepChapter: Int = -1,
            done: (String?) -> Unit) {
            if (startCallback != null) { done("原生朗读正在接管"); return }
            startCallback = done
            pendingOwner = File(path).name
            val request = ++pendingRequest
            val timeout = Runnable { if (startCallback === done) {
                completeStart(request, "原生朗读服务启动超时")
                context.stopService(Intent(context, NativeNarrationService::class.java))
            } }
            startTimeout = timeout
            startHandler.postDelayed(timeout, 30_000)
            try {
                val intent = Intent(context, NativeNarrationService::class.java).putExtra("plan", path).putExtra("request", request)
                    .putExtra("chapter", chapter).putExtra("clip", clip).putExtra("positionMs", positionMs)
                    .putExtra("autoplay", autoplay)
                    .putExtra("sleepDeadlineMs", if (sleepRemainingMs < 0) -1 else SystemClock.elapsedRealtime() + sleepRemainingMs)
                    .putExtra("sleepChapter", sleepChapter)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
            } catch (_: Exception) { completeStart(request, "系统拒绝启动原生朗读服务") }
        }
        internal fun cancelStart(context: Context, owner: String) {
            if (startCallback == null || pendingOwner != owner) return
            completeStart(pendingRequest, "原生朗读接管已取消")
            ++pendingRequest
            instance?.let { it.startEpoch++ }
            if (instance?.queue == null || instance?.owner == owner) {
                context.stopService(Intent(context, NativeNarrationService::class.java))
            }
        }
        private fun completeStart(request: Long, error: String?) {
            if (request != pendingRequest) return
            startTimeout?.let { startHandler.removeCallbacks(it) }; startTimeout = null
            val callback = startCallback; startCallback = null
            // A detached UI messenger is not the playback owner.
            try { callback?.invoke(error) } catch (_: RuntimeException) {}
        }
    }
}
