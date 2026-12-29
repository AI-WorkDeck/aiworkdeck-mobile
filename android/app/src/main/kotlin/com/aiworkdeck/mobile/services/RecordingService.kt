package com.aiworkdeck.mobile.services

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.aiworkdeck.mobile.MainActivity
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.model.RelayProject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.util.logging.Logger

/**
 * 录音前台服务（dev-board#405）：录音切后台、锁屏都继续，常驻通知里有计时与「停止录音」。
 *
 * 界面只负责发起与停止（[start] / [stop]），MediaRecorder 由服务持有；开录参数（项目、位置快照）
 * 经 [RecordingState.request] 传入。停止时服务**自己落库**——用户很可能是从通知栏按的停，
 * 此时 Activity 未必活着，不能指望界面来收这一段。
 *
 * 位置取**开录时**的快照：取证语义上开录地点更对，服务也拿不到界面里的定位。
 */
class RecordingService : Service() {
    private val logger = Logger.getLogger("RecordingService")
    private var engine: AudioRecorderService? = null
    private var recordingToken: Any? = null
    private var request: RecordingState.StartRequest? = null
    private var startedAt: Long = 0L
    /** Account at the moment recording started (dev-board#2949): a sign-out or switch mid-recording must not re-own it. */
    private var startStamp: CaptureStamp? = null
    private var destroyed = false
    private val drafts by lazy { RecordingDrafts(java.io.File(filesDir, "recording-drafts")) }
    private var draft: RecordingDrafts.Draft? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopAndStore()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_PAUSE) {
            if (engine?.pause() == true) RecordingState.applyPaused(true)
            else if (engine != null) RecordingState.message = tr("rec.pause.failed")
            updateNotification()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_RESUME) {
            if (engine?.resume() == true) { RecordingState.applyPaused(false); RecordingState.message = null }
            else if (engine != null) RecordingState.message = tr("rec.resume.failed")
            updateNotification()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_CONTINUE) {
            engine?.keepRecording()
            updateNotification()
            return START_NOT_STICKY
        }
        if (engine != null || RecordingState.isSaving) return START_NOT_STICKY
        val req = RecordingState.takeRequest()
        val now = System.currentTimeMillis()
        // 先举通知再开录：startForegroundService 起来的服务 5 秒内不 startForeground 会被系统掐掉。
        // 举不起来（API 34+ 没有麦克风权限会抛 SecurityException）就直接退出，状态保持未录。
        try {
            ensureChannel(this)
            ServiceCompat.startForeground(
                this, NOTIFICATION_ID, notification(now), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
            )
        } catch (e: Exception) {
            logger.warning("录音前台服务举通知失败: ${e.message}")
            RecordingState.finish()
            RecordingState.message = tr("rec.startFailed")
            stopSelf()
            return START_NOT_STICKY
        }
        val token = Any()
        recordingToken = token
        val eng = AudioRecorderService(this,
            onInterrupted = { if (recordingToken === token && engine != null) stopAndStore(interrupted = true) },
            onSilence = { needsConfirmation ->
                if (recordingToken === token && engine != null) { RecordingState.silenceConfirmation = needsConfirmation && !RecordingState.isPaused; updateReminder(); updateNotification() }
            },
            onAnalysisUnavailable = {
                if (recordingToken === token && engine != null) { RecordingState.analysisUnavailable = true; updateNotification() }
            },
            onDuration = { duration ->
                if (recordingToken === token && engine != null) { RecordingState.elapsedMs = duration; updateNotification() }
            },
        )
        val stampAtStart = UploadAccounts.stamp(ServiceLocator.backend, ServiceLocator.prefs)
        val current = runCatching { drafts.create(now, req) }.getOrNull()
        if (current == null || !eng.start(drafts.file(current))) {
            if (current != null) drafts.complete(current)
            RecordingState.finish()
            RecordingState.message = tr("rec.startFailed")
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        draft = current
        startStamp = stampAtStart
        engine = eng
        request = req
        startedAt = eng.recordingStartedAt ?: now
        RecordingState.begin(startedAt)
        RecordingState.backgroundAlertsUnavailable = !canSendReminder(this)
        return START_NOT_STICKY
    }

    /**
     * 停录并落库。停表的那一刻就把界面状态翻回去；写盘在进程级作用域里做，服务被销毁也不中断。
     * 顺序与 `AppModel.store` 一致：先进库、再排上传、最后踢一脚队列；录音不存相册，服务里不用管。
     */
    private fun stopAndStore(interrupted: Boolean = false) {
        if (RecordingState.isSaving) return
        val eng = engine
        engine = null
        recordingToken = null
        getSystemService(NotificationManager::class.java)?.cancel(REMINDER_NOTIFICATION_ID)
        val req = request
        val currentDraft = draft
        draft = null
        val at = startedAt
        val stamp = startStamp ?: CaptureStamp(null, null)
        startStamp = null
        RecordingState.finish()
        val file = eng?.stop()
        if (file == null) {
            if (eng != null) RecordingState.message = tr("rec.recovery.noAudio", mapOf("count" to 1))
            if (eng != null && currentDraft != null) RecordingState.canDiscardUnreadable = true
            finishService()
            return
        }
        RecordingState.isSaving = true
        if (interrupted) RecordingState.message = tr("rec.interruption.saving")
        val app = applicationContext
        storeScope.launch {
            try {
                val item = ServiceLocator.store.save(MediaKind.audio, file, Instant.ofEpochMilli(at), req?.loc, req?.project,
                    accountScope = stamp.accountScope, captureSession = stamp.captureSession)
                if (currentDraft != null) drafts.complete(currentDraft)
                withContext(Dispatchers.Main) { RecordingState.message = tr(if (interrupted) "rec.interruption.saved" else "rec.saved.open") }
                UploadWorker.enqueue(app)
                RecordingState.stored.emit(item)
            } catch (e: Exception) {
                logger.warning("录音落库失败: ${e.message}")
                withContext(Dispatchers.Main) { RecordingState.message = tr("rec.saveFailed"); if (currentDraft != null) RecordingState.canRetrySave = true }
            } finally {
                withContext(Dispatchers.Main) { finishService(); RecordingState.isSaving = false }
            }
            // 截图模式下不踢队列：kick() 会把灌进去的「上传中」当尸体复位成「待传」
            if (!ScreenshotMode.enabled) ServiceLocator.queueOrNull()?.kick()
        }
    }

    private fun finishService() {
        if (destroyed) return
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** 系统杀服务的兜底：还在录就停下来落库，已录的内容不能丢。 */
    override fun onDestroy() {
        if (engine != null) stopAndStore(interrupted = true)
        destroyed = true
        super.onDestroy()
    }

    private fun updateReminder() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (!RecordingState.silenceConfirmation) { manager.cancel(REMINDER_NOTIFICATION_ID); return }
        RecordingState.backgroundAlertsUnavailable = !canSendReminder(this)
        if (RecordingState.backgroundAlertsUnavailable) return
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, RecordingService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        val keep = PendingIntent.getService(this, 3, Intent(this, RecordingService::class.java).setAction(ACTION_CONTINUE), PendingIntent.FLAG_IMMUTABLE)
        runCatching { manager.notify(REMINDER_NOTIFICATION_ID, NotificationCompat.Builder(this, REMINDER_CHANNEL_ID)
            .setContentTitle(tr("rec.silence.title")).setContentText(tr("rec.silence.message"))
            .setStyle(NotificationCompat.BigTextStyle().bigText(tr("rec.silence.message")))
            .setSmallIcon(android.R.drawable.ic_btn_speak_now).setContentIntent(open)
            .setPriority(NotificationCompat.PRIORITY_HIGH).setAutoCancel(true)
            .addAction(0, tr("rec.silence.stop"), stop).addAction(0, tr("rec.silence.continue"), keep).build()) }.onFailure { RecordingState.backgroundAlertsUnavailable = true }
    }

    private fun updateNotification() {
        if (engine != null) getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification(startedAt))
    }

    private fun notification(startedAt: Long): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, RecordingService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE,
        )
        val pause = PendingIntent.getService(this, 2,
            Intent(this, RecordingService::class.java).setAction(if (RecordingState.isPaused) ACTION_RESUME else ACTION_PAUSE), PendingIntent.FLAG_IMMUTABLE)
        val keep = PendingIntent.getService(this, 3,
            Intent(this, RecordingService::class.java).setAction(ACTION_CONTINUE), PendingIntent.FLAG_IMMUTABLE)
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(tr(if (RecordingState.isPaused) "rec.pause.status" else "home.recording.audio"))
            .setContentText(tr(when {
                RecordingState.isPaused -> "rec.pause.remember"
                RecordingState.silenceConfirmation -> "rec.silence.message"
                RecordingState.analysisUnavailable -> "rec.silence.unavailable"
                else -> "home.audio.backgroundOk"
            }))
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)
            .setUsesChronometer(!RecordingState.isPaused)
            .setWhen(System.currentTimeMillis() - RecordingState.elapsedMs)
            .setShowWhen(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(open)
            .addAction(0, tr("home.shutter.stopAudio"), stop)
            .addAction(0, tr(if (RecordingState.isPaused) "rec.resume.audio" else "rec.pause.audio"), pause)
        if (RecordingState.silenceConfirmation) builder.addAction(0, tr("rec.silence.continue"), keep)
        // Android 16 起可申请提升为 Live Updates（状态栏常驻小胶囊）
        if (Build.VERSION.SDK_INT >= 36) builder.setRequestPromotedOngoing(true)
        return builder.build()
    }

    companion object {
        private const val CHANNEL_ID = "recording"
        private const val REMINDER_CHANNEL_ID = "recording-reminders"
        private const val REMINDER_NOTIFICATION_ID = 3
        private const val NOTIFICATION_ID = 2
        private const val ACTION_PAUSE = "com.aiworkdeck.mobile.action.PAUSE_RECORDING"
        private const val ACTION_RESUME = "com.aiworkdeck.mobile.action.RESUME_RECORDING"
        private const val ACTION_CONTINUE = "com.aiworkdeck.mobile.action.CONTINUE_RECORDING"
        private const val ACTION_STOP = "com.aiworkdeck.mobile.action.STOP_RECORDING"

        /** 落库作用域是进程级的：服务被销毁时正在写盘的那一件也要写完。 */
        private val storeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        /** 开录。必须在应用前台调用（API 34+ 麦克风类前台服务不许后台启动）。 */
        fun start(context: Context, project: RelayProject?, loc: Loc?) {
            if (RecordingState.isRecording || RecordingState.isSaving) return
            RecordingState.request = RecordingState.StartRequest(project, loc)
            ContextCompat.startForegroundService(context, Intent(context, RecordingService::class.java))
        }

        /** 停录。服务已在前台，普通 startService 就够；万一应用已退到后台被拒，再走前台服务通道。 */
        fun stop(context: Context) {
            val intent = Intent(context, RecordingService::class.java).setAction(ACTION_STOP)
            runCatching { context.startService(intent) }
                .onFailure { ContextCompat.startForegroundService(context, intent) }
        }

        fun pause(context: Context) { context.startService(Intent(context, RecordingService::class.java).setAction(ACTION_PAUSE)) }
        fun resume(context: Context) { context.startService(Intent(context, RecordingService::class.java).setAction(ACTION_RESUME)) }
        fun keepRecording(context: Context) { context.startService(Intent(context, RecordingService::class.java).setAction(ACTION_CONTINUE)) }

        fun canSendReminder(context: Context): Boolean {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            return manager.areNotificationsEnabled() && manager.getNotificationChannel(REMINDER_CHANNEL_ID)?.importance != NotificationManager.IMPORTANCE_NONE
        }

        /** 幂等：渠道已存在时再建一次只会更新名字（界面语言跟着区域换了，系统设置里的渠道名也跟着换）。默认重要度但无声音——录音中不该被自己的通知打断。 */
        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val channel = NotificationChannel(
                CHANNEL_ID, tr("notify.channel.recording"), NotificationManager.IMPORTANCE_DEFAULT,
            ).apply { setSound(null, null) }
            manager.createNotificationChannel(channel)
            manager.createNotificationChannel(NotificationChannel(REMINDER_CHANNEL_ID, tr("notify.channel.recordingReminders"), NotificationManager.IMPORTANCE_HIGH).apply {
                // Heads-up/vibration is noticeable without playing sound into the recording.
                setSound(null, null)
                enableVibration(true)
            })
        }
    }
}
