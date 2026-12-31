package com.aiworkdeck.mobile.features.home

import com.aiworkdeck.mobile.relativeShortKey

import com.aiworkdeck.mobile.services.ServiceLocator
import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.view.PreviewView
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Icon
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import com.aiworkdeck.mobile.R
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil3.compose.AsyncImage
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.Overlay
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.SecondaryButton
import com.aiworkdeck.mobile.design.Hairline
import com.aiworkdeck.mobile.design.LocalNightPaper
import com.aiworkdeck.mobile.design.StatusDot
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.services.CameraService
import com.aiworkdeck.mobile.services.Loc
import com.aiworkdeck.mobile.services.LocationStamper
import com.aiworkdeck.mobile.services.RecordingService
import com.aiworkdeck.mobile.services.RecordingState
import com.aiworkdeck.mobile.services.userFacingMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch
import java.time.Instant

/** 三档采集模式。录音走前台服务 [RecordingService]，不经过相机会话——麦克风不需要点亮摄像头。 */
private enum class CapMode { photo, video, audio }

/**
 * 首页 = 取景器。现场是单手、光线差、要快，所以进来就是镜头，不再隔一层「按转盘进取景页」。
 * 信息各归其位：业务归属在顶部，画面在中间（淡水印叠加），快门与模式在拇指够得到的下方。
 * 镜像 iOS `HomeView`。
 *
 * 水印只叠加在取景与展示层，**不烧录进照片字节**（决策 D3，见 [Watermark]）。
 */
@Composable
/**
 * [active]：采集页当前可见（采集栏选中且没有浮层盖着）。不可见时放掉相机、停定位轮询，
 * 但这一屏留在组合里——模式、录制计时等状态切回来还在。
 * [onBusy]：正在录像或拍照时为 true，外壳据此锁住底部栏，免得切走把录像切断。
 */
fun HomeScreen(model: AppModel, active: Boolean = true, account: com.aiworkdeck.mobile.services.AccountUser? = null, onBusy: (Boolean) -> Unit = {}, onCaptured: () -> Unit = {}, onAudioMode: (Boolean) -> Unit = {}, onOpen: (Overlay) -> Unit) {
    val context = LocalContext.current
    val configuration = androidx.compose.ui.platform.LocalConfiguration.current
    val landscape = configuration.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()

    val project by model.selectedProject.collectAsStateWithLifecycle()
    val items by model.currentItems.collectAsStateWithLifecycle()
    val tally by model.tally.collectAsStateWithLifecycle()
    val desktopOnline by model.desktopOnline.collectAsStateWithLifecycle()
    val desktopLastSeen by model.desktopLastSeen.collectAsStateWithLifecycle()

    val camera = remember { CameraService(context, lifecycleOwner) }
    val stamper = remember { LocationStamper(context) }
    val previewView = remember { PreviewView(context) }

    var mode by remember { mutableStateOf(if (RecordingState.isRecording) CapMode.audio else CapMode.photo) }
    var startingAudio by remember { mutableStateOf(false) }
    var loc by remember { mutableStateOf(if (ScreenshotMode.enabled) ScreenshotMode.loc else null) }
    var now by remember { mutableStateOf(Instant.now()) }
    var flash by remember { mutableStateOf(false) }
    var pauseError by remember { mutableStateOf<String?>(null) }
    var captureError by remember { mutableStateOf<String?>(null) }
    var locUnavailable by remember { mutableStateOf(false) }
    var confirmDiscard by remember { mutableStateOf(false) }
    var cameraError by remember { mutableStateOf(false) }
    var cameraRetry by remember { mutableStateOf(0) }

    var hasCamera by remember { mutableStateOf(granted(context, Manifest.permission.CAMERA)) }
    var hasMic by remember { mutableStateOf(granted(context, Manifest.permission.RECORD_AUDIO)) }
    var hasLocation by remember { mutableStateOf(locationGranted(context)) }

    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        hasCamera = granted(context, Manifest.permission.CAMERA)
        hasMic = granted(context, Manifest.permission.RECORD_AUDIO)
        hasLocation = locationGranted(context)
    }

    // Only request the permission needed by the selected capture mode. Location is opt-in below.
    LaunchedEffect(mode) {
        val permission = if (mode == CapMode.audio) Manifest.permission.RECORD_AUDIO else Manifest.permission.CAMERA
        if (!granted(context, permission)) ask.launch(arrayOf(permission))
    }
    LaunchedEffect(mode, hasCamera) {
        if (mode == CapMode.video && hasCamera && !hasMic) ask.launch(arrayOf(Manifest.permission.RECORD_AUDIO))
    }
    var afterNotificationPermission by remember { mutableStateOf<(() -> Unit)?>(null) }
    val askNotifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        afterNotificationPermission?.invoke()
        afterNotificationPermission = null
    }
    fun requestLocation() {
        ask.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
    }

    // 水印的秒针与录制计时共用这一个心跳
    LaunchedEffect(Unit) {
        while (true) {
            now = Instant.now()
            delay(1_000)
        }
    }

    // 定位每 10 秒续一次，按快门时直接取最近一次的结果：现场按下快门到落库不能等 GPS。
    // 拿不到新定位就留着上一次的，不清空——上一次的坐标仍然说明「在这栋楼」。
    LaunchedEffect(hasLocation, active) {
        if (ScreenshotMode.enabled) return@LaunchedEffect
        if (!hasLocation) loc = null
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (hasLocation && active) {
                // LocationManager 的查询是跨进程 binder 调用，别占主线程
                val fresh = withContext(Dispatchers.IO) { stamper.current() }
                fresh?.let { loc = it }
                locUnavailable = fresh == null
                delay(10_000)
            }
        }
    }

    LaunchedEffect(RecordingState.isRecording) {
        if (RecordingState.isRecording) {
            mode = CapMode.audio
            startingAudio = false
        }
    }
    LaunchedEffect(startingAudio) {
        if (startingAudio) {
            delay(1_500)
            startingAudio = false
        }
    }

    LaunchedEffect(configuration.orientation) {
        androidx.compose.runtime.withFrameNanos { }
        previewView.display?.let { camera.updateRotation(it.rotation) }
    }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                if (RecordingState.isRecording) RecordingState.backgroundAlertsUnavailable = !RecordingService.canSendReminder(context)
                hasCamera = granted(context, Manifest.permission.CAMERA)
                hasMic = granted(context, Manifest.permission.RECORD_AUDIO)
                hasLocation = locationGranted(context)
                cameraRetry++
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(camera.isRecording) { onBusy(camera.isRecording) }
    // A video or an audio recording has ended.
    val recordingNow = camera.isRecording || RecordingState.isRecording
    var wasRecording by remember { mutableStateOf(false) }
    LaunchedEffect(recordingNow) { if (wasRecording && !recordingNow) onCaptured(); wasRecording = recordingNow }
    LaunchedEffect(mode, hasCamera, cameraRetry, active) {
        // 截图模式下取景区贴的是静态照，PreviewView 根本没挂进树，绑相机只会白烧一次会话
        if (ScreenshotMode.stage != null) return@LaunchedEffect
        if (!hasCamera) return@LaunchedEffect
        if (mode == CapMode.audio || !active) camera.unbind()
        else {
            cameraError = false
            try { camera.bind(previewView, if (mode == CapMode.photo) CameraService.Mode.photo else CameraService.Mode.video) }
            catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (_: Exception) { cameraError = true }
        }
    }

    // 落库一律走 ViewModel 的作用域而不是 rememberCoroutineScope：退出登录、切项目会把这一屏
    // 整个换掉，组合作用域随之取消——正在写盘的那一件不能因为界面没了就丢。
    val storeScope = model.viewModelScope

    // 采集时刻取「开始」而不是「按停」：取证语义上什么时候开始录比什么时候按停重要（iOS 同）。
    // 项目也在这里就定死：落库是异步的，中途用户去设置页切了项目，这一件该记的仍是
    // 按下快门时屏幕上显示的那个项目。
    fun stopVideoAndStore() {
        storeScope.launch { runCatching { camera.stopVideo() } }
    }

    /**
     * 在录的录像停下并落库。退后台与这一屏被换掉走的是同一条路。
     * 只管录像：录音由前台服务 [RecordingService] 承担，退后台、换屏都不停（dev-board#405）。
     */
    fun stopRecordingAndStore() {
        if (camera.isRecording) stopVideoAndStore()
    }

    // 录像到一半退到后台：停表并落库，不丢已录的内容——现场不可复现。
    // 相机会话本身跟着 lifecycle 自动解绑，这里要的是把那段已经写好的文件收进库。
    // 录音不在此列：它跟着前台服务走，锁屏、切别的应用都继续录。
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event != Lifecycle.Event.ON_STOP) return@LifecycleEventObserver
            stopRecordingAndStore()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // 这一屏被换掉（退出登录、切项目回到选项目页）时相机不跟着 Activity 生命周期走，
    // 得自己放开，否则镜头一直亮着、别的应用也拿不到相机。先收在录的那一段再解绑。
    DisposableEffect(camera) {
        onDispose {
            stopRecordingAndStore()
            camera.unbind()
        }
    }

    fun shoot() {
        if (RecordingState.isRecording) { RecordingService.stop(context); return }
        when (mode) {
            CapMode.photo -> {
                if (!hasCamera) { ask.launch(arrayOf(Manifest.permission.CAMERA)); return }
                val at = Instant.now()
                val target = project
                flash = true
                storeScope.launch {
                    val photo = try { camera.takePhoto() } catch (e: CancellationException) { throw e } catch (_: Exception) { captureError = tr("capture.photoFailed"); return@launch }
                    try { model.store(MediaKind.photo, photo, at, loc, target); onCaptured() } catch (e: CancellationException) { throw e } catch (e: Exception) { captureError = tr("error.saveFailed", mapOf("reason" to userFacingMessage(e))) }
                }
                scope.launch { delay(120); flash = false }
            }
            CapMode.video -> if (camera.isRecording) stopVideoAndStore() else {
                if (!hasCamera) { ask.launch(arrayOf(Manifest.permission.CAMERA)); return }
                val at = Instant.now(); val target = project; val location = loc
                camera.startVideo { file ->
                    storeScope.launch {
                        RecordingState.videosInProgress++
                        try { model.store(MediaKind.video, file, at, location, target) } catch (e: CancellationException) { throw e } catch (e: Exception) { captureError = tr("error.saveFailed", mapOf("reason" to userFacingMessage(e))) }
                        finally { RecordingState.videosInProgress-- }
                    }
                }
            }
            CapMode.audio -> when {
                RecordingState.isRecording -> RecordingService.stop(context)
                !granted(context, Manifest.permission.RECORD_AUDIO) -> ask.launch(arrayOf(Manifest.permission.RECORD_AUDIO))
                else -> RecordingService.start(context, project, loc)
            }
        }
    }

    val haptics = androidx.compose.ui.platform.LocalHapticFeedback.current
    fun shootWithNotificationPermission() {
        haptics.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
        val needsNotification = !RecordingState.isRecording && !camera.isRecording &&
            (mode == CapMode.audio || project != null)
        if (needsNotification && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !granted(context, Manifest.permission.POST_NOTIFICATIONS) && !ServiceLocator.prefs.notificationPermissionAsked) {
            ServiceLocator.prefs.notificationPermissionAsked = true
            afterNotificationPermission = ::shoot
            askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else shoot()
    }

    captureError?.let { message ->
        com.aiworkdeck.mobile.design.ConfirmDialog(tr("rec.notice.title"), message, confirm = tr("common.ok"), onConfirm = { captureError = null },
            onDismiss = { captureError = null }, dismiss = null)
    }
    // 恢复草稿的结果弹窗说一次，不切到录音档：首页该停在用户上次用的档位
    RecordingState.notice?.let { notice ->
        // The kit's dialog look: follows the phone's light/dark theme even when opened over the dark viewfinder.
        com.aiworkdeck.mobile.design.WorkdeckTheme(dark = false) {
            androidx.compose.material3.AlertDialog(
                onDismissRequest = { RecordingState.notice = null }, containerColor = Tk.L.card,
                shape = RoundedCornerShape(Tk.R.lg), tonalElevation = 0.dp,
                title = { Text(tr("rec.notice.title"), style = Fonts.title(), color = Tk.L.fg) },
                text = { Text(notice, style = Fonts.body(), color = Tk.L.fgMuted) },
                confirmButton = {
                    if (RecordingState.canRetrySave) com.aiworkdeck.mobile.design.TextLinkButton(tr("rec.retrySave"), { model.retryRecordingDrafts() }, enabled = !RecordingState.isSaving)
                    if (RecordingState.canDiscardUnreadable) com.aiworkdeck.mobile.design.TextLinkButton(tr("rec.discardUnreadable"), { model.discardUnreadableRecordings() },
                        enabled = !RecordingState.isSaving, color = Tk.L.danger)
                },
                dismissButton = { com.aiworkdeck.mobile.design.TextLinkButton(tr("common.close"), { RecordingState.notice = null }, color = Tk.L.fgMuted) },
            )
        }
    }
    // 舞台里的「丢弃」是常驻按钮，删文件不可撤销，先确认一次
    if (confirmDiscard) com.aiworkdeck.mobile.design.ConfirmDialog(tr("rec.discardUnreadable"), null, confirm = tr("rec.discardUnreadable"), destructive = true,
        onConfirm = { confirmDiscard = false; model.discardUnreadableRecordings() }, onDismiss = { confirmDiscard = false })

    val recording = camera.isRecording || RecordingState.isRecording || startingAudio
    val paused = if (camera.isRecording) camera.isPaused else RecordingState.isPaused
    val elapsed = (if (camera.isRecording) camera.elapsedMs else RecordingState.elapsedMs) / 1000
    if (RecordingState.silenceConfirmation && RecordingState.isRecording && !RecordingState.isPaused) {
        com.aiworkdeck.mobile.design.ConfirmDialog(tr("rec.silence.title"), tr("rec.silence.message"), confirm = tr("rec.silence.stop"),
            onConfirm = { RecordingService.stop(context) }, onDismiss = {}, dismiss = tr("rec.silence.continue"))
    }

    val capturing = camera.isRecording || RecordingState.isRecording || startingAudio
    // R2 (dev-board#2342): audio mode is a page that follows the system setting; the camera modes stay dark.
    // Animate the surface colour across Motion.baseMs while flipping status bar icons synchronously on tap,
    // so light-mode Camera -> Audio never flashes invisible white-on-white status bar icons.
    val audio = mode == CapMode.audio
    LaunchedEffect(audio) { onAudioMode(audio) }
    com.aiworkdeck.mobile.design.WorkdeckTheme(dark = !audio) {
    // Non-error save confirmation pills auto-clear after 3.5s or when leaving Capture (so returning from Queue never shows a stale banner).
    val isSaveError = RecordingState.canRetrySave || RecordingState.canDiscardUnreadable
    LaunchedEffect(RecordingState.message, isSaveError) {
        if (RecordingState.message != null && !isSaveError) {
            kotlinx.coroutines.delay(3_500)
            RecordingState.message = null
        }
    }
    LaunchedEffect(active) {
        if (!active && !isSaveError && RecordingState.message != null) {
            RecordingState.message = null
        }
    }

    val surfaceBg = Tk.D.bg
    CompositionLocalProvider(LocalAudioPage provides audio) {
    Column(Modifier.fillMaxSize().background(surfaceBg).safeDrawingPadding()) {
        TopBar(
            projectName = com.aiworkdeck.mobile.captureProjectName(project),
            enabled = !camera.isRecording,
            hasProject = project != null,
            queueAttention = tally.uploading > 0 || tally.failed > 0 || tally.held > 0,
            queueFailed = tally.failed > 0,
            account = account,
            onProjects = { onOpen(Overlay.Projects) },
            onFiles = { onOpen(Overlay.Files) },
            onQueue = { onOpen(Overlay.Queue) },
            onSettings = { onOpen(Overlay.Settings) },
        )

        val viewfinder: @Composable (Modifier) -> Unit = { size -> Box(
            size.padding(horizontal = Tk.Sp.s2)
                .then(if (audio) Modifier else Modifier.clip(RoundedCornerShape(2.dp)).background(Color.Black).border(1.dp, Tk.D.rule, RoundedCornerShape(2.dp))),
            contentAlignment = Alignment.Center,
        ) {
            val coordLine = if (!hasLocation) tr("home.location.enable") else if (loc == null && locUnavailable) tr("home.gps.unavailable") else null
            val watermarkModifier = Modifier.align(Alignment.BottomStart)
                .then(if (!hasLocation) Modifier.clickable(onClick = ::requestLocation) else Modifier)
            when {
                mode == CapMode.audio -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    AudioStage(hasMic, RecordingState.isRecording || startingAudio, RecordingState.isPaused, elapsed, com.aiworkdeck.mobile.captureProjectName(project), context)
                    if (RecordingState.isRecording && RecordingState.backgroundAlertsUnavailable) Text(tr("rec.silence.backgroundUnavailable"), color = ink(), modifier = Modifier.padding(Tk.Sp.s3))
                    if (RecordingState.analysisUnavailable) Text(tr("rec.silence.unavailable"), color = ink(), modifier = Modifier.padding(Tk.Sp.s3))
                    // 只有真失败过才给重试；保存成功的提示旁边不该挂着「重试保存」
                    if (RecordingState.canRetrySave && !RecordingState.isRecording) androidx.compose.material3.TextButton(onClick = { model.retryRecordingDrafts() }, enabled = !RecordingState.isSaving) {
                        Text(tr("rec.retrySave"), color = ink())
                    }
                    if (RecordingState.canDiscardUnreadable && !RecordingState.isRecording) androidx.compose.material3.TextButton(onClick = { confirmDiscard = true }, enabled = !RecordingState.isSaving) {
                        Text(tr("rec.discardUnreadable"), color = Tk.S.failedText)
                    }
                }
                !hasCamera -> PermissionStage(tr("home.permission.camera"), tr("home.permission.cameraHint"), context)
                cameraError -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(tr("camera.error.start"), color = Tk.D.fg)
                    androidx.compose.material3.TextButton(onClick = { cameraRetry++ }) { Text(tr("project.retry"), color = Tk.D.fg) }
                }
                // 截图模式：模拟器没有相机，取景区贴一张静态现场照，水印照常叠上去
                ScreenshotMode.stage != null -> {
                    AsyncImage(
                        model = ScreenshotMode.stage,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize(),
                    )
                    Watermark(now = ScreenshotMode.stamp(now), projectName = com.aiworkdeck.mobile.captureProjectName(project), loc = loc, modifier = watermarkModifier, coordOverride = coordLine)
                }
                else -> {
                    CameraPreview(previewView, Modifier.fillMaxSize())
                    Watermark(now = now, projectName = com.aiworkdeck.mobile.captureProjectName(project), loc = loc, modifier = watermarkModifier, coordOverride = coordLine)
                }
            }
            // Floating save confirmation pill inside the viewfinder box: zero layout jump on save, auto-clears after 3.5s or on navigation.
            if (mode == CapMode.audio) {
                RecordingState.message?.let { message ->
                    val isErrorMsg = RecordingState.canRetrySave || RecordingState.canDiscardUnreadable
                    Row(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .padding(bottom = Tk.Sp.s3)
                            .clip(RoundedCornerShape(Tk.R.pill))
                            .background(if (isErrorMsg) Tk.D.surface2 else Tk.D.surface)
                            .border(1.dp, Tk.D.rule, RoundedCornerShape(Tk.R.pill))
                            .clickable {
                                if (!isErrorMsg) RecordingState.message = null
                                onOpen(Overlay.Library)
                            }
                            .padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1),
                    ) {
                        Text(
                            message,
                            style = Fonts.small(),
                            color = if (isErrorMsg) Tk.S.failedOnDark else Tk.D.fg,
                            textAlign = TextAlign.Center,
                        )
                        if (!isErrorMsg) {
                            Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = Tk.D.fgMuted, modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }
            // Paused is said once, in the status line by the controls; no second banner over the viewfinder.
            // 快门白闪：唯一的「拍到了」即时反馈，比任何提示都快
            if (flash) Box(Modifier.fillMaxSize().background(Color.White))
        } }
        val pauseNote: @Composable () -> Unit = {
            pauseError?.let { Text(it, color = Tk.S.failedText, style = Fonts.small(), modifier = Modifier.padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s1)) }
        }
        val controls: @Composable (Boolean) -> Unit = { side -> Controls(
            side = side,
            mode = mode,
            onMode = { mode = it; onAudioMode(it == CapMode.audio) },
            recording = recording,
            paused = paused,
            recordingVideo = camera.isRecording,
            canPause = !camera.transitionPending,
            elapsed = elapsed,
            recent = items.firstOrNull(),
            desktopOnline = desktopOnline,
            desktopLastSeen = desktopLastSeen,
            assigned = project != null,
            onShoot = ::shootWithNotificationPermission,
            onRecordAudio = {
                if (!capturing) {
                    mode = CapMode.audio
                    onAudioMode(true)
                    if (granted(context, Manifest.permission.RECORD_AUDIO)) startingAudio = true
                    shootWithNotificationPermission()
                }
            },
            onTogglePause = {
                pauseError = null
                if (camera.isRecording) {
                    val success = if (paused) camera.resumeVideo() else camera.pauseVideo()
                    if (!success) pauseError = tr(if (paused) "rec.resume.videoFailed" else "rec.pause.failed")
                } else if (paused) RecordingService.resume(context) else RecordingService.pause(context)
            },
            onStop = ::shoot,
            onOpenLibrary = { onOpen(Overlay.Library) },
        ) }

        // Phone landscape (short window): the viewfinder keeps the full height and the controls move to a column at
        // the end edge (POLISH M36). Portrait and tall windows (tablets) keep the stacked layout.
        if (landscape && configuration.screenHeightDp < 480) {
            Row(Modifier.weight(1f).fillMaxWidth()) {
                viewfinder(Modifier.weight(1f).fillMaxHeight())
                Column(Modifier.width(SIDE_CONTROLS_WIDTH).fillMaxHeight()) {
                    pauseNote()
                    controls(true)
                }
            }
        } else {
            viewfinder(Modifier.weight(1f).fillMaxWidth())
            pauseNote()
            controls(false)
            if (!landscape) RecentStrip(items.take(8), onOpenLibrary = { onOpen(Overlay.Library) })
        }
    }
    }
    }
}

private val LocalAudioPage = staticCompositionLocalOf { false }

/** Entire Capture tab (photo/video/audio) stays unified dark for zero light/dark strobe across capture modes. */
@Composable @ReadOnlyComposable
private fun ink(alpha: Float = 1f): Color = Color.White.copy(alpha = alpha)

@Composable @ReadOnlyComposable
private fun pageRule(): Color = Tk.D.rule

@Composable @ReadOnlyComposable
private fun onDarkPage(): Boolean = true

/** Width of the end-edge control column in phone landscape (M36): fits the shutter, two mode labels and a 2-line foot. */
private val SIDE_CONTROLS_WIDTH = 232.dp

// MARK: - 顶栏（与 iOS 同：项目下拉 · 项目文件 · 上传队列 · 账号）

@Composable
private fun TopBar(
    projectName: String,
    enabled: Boolean,
    hasProject: Boolean,
    queueAttention: Boolean,
    queueFailed: Boolean,
    account: com.aiworkdeck.mobile.services.AccountUser?,
    onProjects: () -> Unit,
    onFiles: () -> Unit,
    onQueue: () -> Unit,
    onSettings: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.gutter - Tk.Sp.s2, vertical = Tk.Sp.s1),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            Row(
                Modifier.heightIn(min = Tk.touchMin).clip(RoundedCornerShape(8.dp))
                    .clickable(enabled = enabled, role = Role.Button, onClick = onProjects).padding(horizontal = Tk.Sp.s2),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1),
            ) {
                Text(projectName, style = Fonts.body(), color = ink(), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                Icon(painterResource(R.drawable.ic_expand), contentDescription = null, tint = ink(), modifier = Modifier.size(20.dp))
            }
        }
        if (hasProject) IconAction(R.drawable.ic_folder, tr("workspace.files"), enabled, onFiles)
        IconAction(
            icon = R.drawable.ic_queue,
            label = tr("queue.title"),
            enabled = true,
            onClick = onQueue,
            badgeColor = when {
                queueFailed -> if (onDarkPage()) Tk.S.failedOnDark else Tk.S.failed
                queueAttention -> if (onDarkPage()) Tk.S.waitingOnDark else Tk.S.waiting
                else -> null
            },
        )
        com.aiworkdeck.mobile.design.AccountAvatarButton(
            account = account,
            onClick = onSettings,
            borderColor = Color.White.copy(alpha = 0.28f),
        )
    }
}

@Composable
private fun IconAction(icon: Int, label: String, enabled: Boolean, onClick: () -> Unit, badgeColor: Color? = null) {
    Box(
        Modifier.size(Tk.touchMin).clip(CircleShape).clickable(enabled = enabled, role = Role.Button, onClickLabel = label, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = if (enabled) ink() else ink(0.55f), modifier = Modifier.size(26.dp))
        if (badgeColor != null) {
            Box(Modifier.align(Alignment.TopEnd).padding(top = 10.dp, end = 10.dp).size(7.dp).clip(CircleShape).background(badgeColor))
        }
    }
}

// MARK: - 舞台

/** 录音模式没有取景画面。R2 (prototype .c-time / .c-to): a large clock, where the recording is saved, then the state line. */
@Composable
private fun AudioStage(hasMic: Boolean, recording: Boolean, paused: Boolean, elapsed: Long, projectName: String, context: Context) {
    if (!hasMic) {
        PermissionStage(tr("home.permission.mic"), tr("home.permission.micHint"), context)
        return
    }
    val still = com.aiworkdeck.mobile.design.reduceMotion()
    val live = recording && !paused && !still
    val transition = if (live) rememberInfiniteTransition(label = "rec-live") else null
    val dotAlpha = transition?.animateFloat(
        initialValue = 1f, targetValue = 0.35f,
        animationSpec = infiniteRepeatable(tween(900, easing = FastOutSlowInEasing), RepeatMode.Reverse),
        label = "rec-dot-alpha",
    )?.value ?: 1f
    val barHeights = if (transition != null) {
        listOf(
            transition.animateFloat(0.28f, 0.85f, infiniteRepeatable(tween(520, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "b0").value,
            transition.animateFloat(0.65f, 0.30f, infiniteRepeatable(tween(430, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "b1").value,
            transition.animateFloat(0.40f, 1.00f, infiniteRepeatable(tween(610, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "b2").value,
            transition.animateFloat(0.80f, 0.25f, infiniteRepeatable(tween(470, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "b3").value,
            transition.animateFloat(0.32f, 0.72f, infiniteRepeatable(tween(560, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "b4").value,
        )
    } else listOf(0.25f, 0.25f, 0.25f, 0.25f, 0.25f)
    Column(Modifier.padding(horizontal = Tk.Sp.gutter), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
        Text(WatermarkFormat.duration(elapsed), style = Fonts.clock(), color = Tk.D.fg, maxLines = 1)
        Text(tr("home.audio.savingTo", mapOf("project" to projectName)), style = Fonts.body(), color = Tk.D.fgMuted, textAlign = TextAlign.Center)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
            if (recording && !paused) Box(Modifier.size(8.dp).clip(CircleShape).background(Tk.S.failed.copy(alpha = dotAlpha)))
            // The one place that says the state (R1): sentence case, body size. Paused keeps "not recording" (it is what the user acts on).
            Text(if (paused) tr("rec.pause.status") else if (recording) tr("home.recording.audio") else tr("home.audio.hint"),
                style = Fonts.body(), color = if (paused) Tk.S.waitingOnDark else Tk.D.fgMuted)
        }
        // Subtle 5-bar live voice indicator while recording; fixed height keeps the clock vertically locked across all states.
        Box(Modifier.height(18.dp), contentAlignment = Alignment.Center) {
            if (recording) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    for (frac in barHeights) {
                        Box(
                            Modifier
                                .width(3.dp)
                                .height((18f * frac).dp)
                                .clip(RoundedCornerShape(2.dp))
                                .background(if (paused) Tk.D.surface2 else Tk.S.arrivedOnDark.copy(alpha = 0.85f)),
                        )
                    }
                }
            }
        }
        // Keep a stable subtitle slot height between recording and paused so the clock never jumps vertically on pause.
        Box(Modifier.height(24.dp), contentAlignment = Alignment.Center) {
            if (recording && !paused) Text(tr("home.audio.backgroundOk"), style = Fonts.small(), color = Tk.D.fgMuted, textAlign = TextAlign.Center)
            else if (recording && paused) Text(tr("rec.pause.remember"), style = Fonts.small(), color = Tk.D.fgMuted, textAlign = TextAlign.Center)
        }
    }
}

/** 权限缺失：说清楚缺什么，给一个能直接去开的入口。不在这里重复系统的措辞。 */
@Composable
private fun PermissionStage(title: String, hint: String, context: Context) {
    Column(
        Modifier.padding(Tk.Sp.s8),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
    ) {
        Text(title, style = Fonts.title(), color = ink(), textAlign = TextAlign.Center)
        Text(hint, style = Fonts.body(), color = ink(0.75f), textAlign = TextAlign.Center)
        // The way out is a real button (X5): the kit's primary, on the dark stage or the audio page alike.
        PrimaryButton(tr("home.permission.open"), onClick = { openAppSettings(context) }, modifier = Modifier.padding(top = Tk.Sp.s2))
    }
}

// MARK: - 底部控制（与 iOS 同：照片/录像切换；资料库 · 快门 · 一键录音；桌面连接与取证要素）

@Composable
private fun Controls(
    /** True: the end-edge column of phone landscape (M36); false: the stacked rows under the viewfinder. */
    side: Boolean,
    mode: CapMode,
    onMode: (CapMode) -> Unit,
    recording: Boolean,
    paused: Boolean,
    recordingVideo: Boolean,
    canPause: Boolean,
    elapsed: Long,
    recent: CaptureItem?,
    desktopOnline: Boolean,
    desktopLastSeen: Long?,
    assigned: Boolean,
    onShoot: () -> Unit,
    onRecordAudio: () -> Unit,
    onTogglePause: () -> Unit,
    onStop: () -> Unit,
    onOpenLibrary: () -> Unit,
) {
    val pauseLabel = tr(if (paused) { if (recordingVideo) "rec.resume.video" else "rec.resume.audio" } else { if (recordingVideo) "rec.pause.video" else "rec.pause.audio" })
    val statusLabel = if (paused) tr("rec.pause.status") else if (recordingVideo) tr("home.recording.video") else tr("home.recording.audio")
    val desktopLine = if (!assigned) tr("project.noneHint") else if (desktopOnline) tr("home.desktop.online")
        // Offline: say how long the desktop has been away; photos waiting on the relay are not hidden.
        else desktopLastSeen?.let { t -> relativeShortKey(t, System.currentTimeMillis()).let { (k, n) ->
            tr("home.desktop.offline") + " · " + tr("home.desktop.waited", mapOf("t" to tr(k, mapOf("n" to n)))) } }
            ?: tr("home.desktop.offline")
    if (side) {
        // Same controls as the rows below, turned into a column: mode or recording state on top, then audio,
        // shutter and library from top to bottom (shutter at the vertical centre), the desktop line at the foot.
        Column(
            Modifier.fillMaxSize().padding(horizontal = Tk.Sp.s3, vertical = Tk.Sp.s2),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            if (recording) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                        if (!paused) Box(Modifier.size(7.dp).clip(CircleShape).background(Tk.S.failed))
                        // Audio shows its time on the large clock (R2, as on iPhone); video keeps it here.
                        if (recordingVideo) Text(WatermarkFormat.duration(elapsed), style = Fonts.mono(Tk.Ty.small), color = ink())
                    }
                    if (recordingVideo) Text(statusLabel, style = Fonts.small(), color = ink(0.7f), textAlign = TextAlign.Center)
                    StopButton(onStop)
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2, Alignment.CenterHorizontally)) {
                    ModeButton(tr("home.mode.photo"), mode == CapMode.photo) { onMode(CapMode.photo) }
                    ModeButton(tr("home.mode.video"), mode == CapMode.video) { onMode(CapMode.video) }
                    ModeButton(tr("home.mode.audio"), mode == CapMode.audio) { onMode(CapMode.audio) }
                }
            }
            Shutter(mode, recording, paused, enabled = !(recording && !canPause), onClick = if (recording) onTogglePause else onShoot)
            LibraryEntry(recent, onOpenLibrary)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                Box(Modifier.size(7.dp).clip(CircleShape).background(if (desktopOnline) (if (onDarkPage()) Tk.S.arrivedOnDark else Tk.S.arrived) else ink(0.3f)))
                Text(desktopLine, style = Fonts.small(), color = ink(0.7f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        return
    }
    Column(
        Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.gutter).padding(top = Tk.Sp.s3, bottom = Tk.Sp.s2),
        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
    ) {
        if (recording) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = Tk.touchMin),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2, Alignment.CenterHorizontally),
            ) {
                // Video shows its time and state here; audio says both on its own page (R1: once, not three times).
                if (recordingVideo) {
                    if (!paused) Box(Modifier.size(8.dp).clip(CircleShape).background(Tk.S.failed))
                    Text(WatermarkFormat.duration(elapsed), style = Fonts.tabular(Fonts.body()), color = ink())
                    Text(statusLabel, style = Fonts.small(), color = ink(0.7f), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                }
            }
        } else {
            // 照片 / 录像 / 录音 固定三档模式条：首次进入即稳定三档，绝不中途突变或出现重复录音按钮。
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s8, Alignment.CenterHorizontally),
            ) {
                ModeButton(tr("home.mode.photo"), mode == CapMode.photo) { onMode(CapMode.photo) }
                ModeButton(tr("home.mode.video"), mode == CapMode.video) { onMode(CapMode.video) }
                ModeButton(tr("home.mode.audio"), mode == CapMode.audio) { onMode(CapMode.audio) }
            }
        }

        // Fixed spatial roles throughout recording: center big button ALWAYS controls start/pause/resume (reversible);
        // right button is ALWAYS Stop-and-save (never swaps roles or teleports between recording and paused).
        // Keeping the 20dp caption slot permanently mounted across Photo/Video/Audio prevents any vertical shift on mode switch.
        val shutterCaption = if (recording) pauseLabel else null
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).padding(end = Tk.Sp.s2), contentAlignment = Alignment.CenterStart) {
                if (!recording) LibraryEntry(recent, onOpenLibrary)
            }
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                Shutter(mode, recording, paused, enabled = !(recording && !canPause), onClick = if (recording) onTogglePause else onShoot)
                Box(Modifier.height(20.dp), contentAlignment = Alignment.Center) {
                    shutterCaption?.let { Text(it, style = Fonts.small(), color = ink(0.75f), maxLines = 1) }
                }
            }
            Box(Modifier.weight(1f).padding(start = Tk.Sp.s2), contentAlignment = Alignment.CenterEnd) {
                if (recording) StopButton(onStop)
            }
        }

        Hairline(color = pageRule())

        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
            Box(
                Modifier.size(7.dp).clip(CircleShape)
                    .background(if (desktopOnline) (if (onDarkPage()) Tk.S.arrivedOnDark else Tk.S.arrived) else ink(0.3f)),
            )
            Text(desktopLine, style = Fonts.small(), color = ink(0.7f), modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** 一键录音：点了就开始录，不用先切档。录制中隐藏（停止在中间的快门上）。 */
@Composable
private fun AudioEntry(onClick: () -> Unit) {
    val label = tr("home.shutter.startAudio")
    Column(
        Modifier.heightIn(min = Tk.touchMin).clickable(role = Role.Button, onClickLabel = label, onClick = onClick).semantics(mergeDescendants = true) {},
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1),
    ) {
        Box(Modifier.size(48.dp).clip(CircleShape).background(ink(0.12f)), contentAlignment = Alignment.Center) {
            Icon(painterResource(R.drawable.ic_mic), contentDescription = null, tint = ink(), modifier = Modifier.size(24.dp))
        }
        Text(label, style = Fonts.small(), color = ink(), textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/** Fixed right-side "Stop and save" throughout the recording session (never teleports or swaps with Pause). */
@Composable
private fun StopButton(onClick: () -> Unit) {
    SecondaryButton(tr("rec.silence.stop"), onClick = onClick, compact = true,
        fill = Tk.D.surface2, content = Tk.S.failedOnDark)
}

/** Pause / resume while recording: one compact capsule (kit secondary), on the viewfinder's dark or the audio page. */
@Composable
private fun PauseButton(label: String, enabled: Boolean, onClick: () -> Unit) {
    // Audio page: the kit's secondary (raised, fg). Over the viewfinder: the dark surface step with dark-mode text.
    val audio = LocalAudioPage.current
    SecondaryButton(label, onClick = onClick, enabled = enabled, compact = true,
        fill = if (audio) Tk.L.raised else Tk.D.surface2, content = if (audio) Tk.L.fg else Tk.D.fg)
}

/** 近期记录：当前项目最近 8 件的缩略图，点开资料库。 */
@Composable
private fun RecentStrip(items: List<CaptureItem>, onOpenLibrary: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.gutter).padding(bottom = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
        Text(tr("home.recent"), style = Fonts.small(), color = ink(0.7f))
        if (items.isEmpty()) Text(tr("home.recent.empty"), style = Fonts.small(), color = ink(0.7f))
        else Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
            for (item in items) androidx.compose.runtime.key(item.id) {
                Box(Modifier.size(56.dp).clip(RoundedCornerShape(Tk.R.md)).border(0.5.dp, pageRule(), RoundedCornerShape(Tk.R.md))
                    .clickable(role = Role.Button, onClickLabel = tr("library.open"), onClick = onOpenLibrary)) {
                    Thumb(item)
                    Box(Modifier.align(Alignment.TopEnd).padding(4.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f)).padding(1.5.dp)) {
                        StatusDot(item, onDark = true, size = 5.dp)
                    }
                }
            }
        }
    }
}

@Composable
private fun ModeButton(label: String, selected: Boolean, onClick: () -> Unit) {
    Column(
        // At least a touch target wide, wider for long labels ("Photo" and longer words wrapped mid-word at a fixed 48dp).
        Modifier.widthIn(min = Tk.touchMin).heightIn(min = Tk.touchMin).clip(RoundedCornerShape(Tk.R.sm))
            .clickable(
                role = Role.Tab,
                interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                indication = null,
                onClick = onClick,
            ),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
    ) {
        Text(
            label, style = Fonts.small(),
            color = if (selected) ink() else ink(0.45f),
        )
        Box(
            Modifier.size(3.dp).clip(CircleShape)
                .background(if (selected) ink() else Color.Transparent),
        )
    }
}

/** 快门。照片单击即拍；录像/录音空闲单击开始，录制中单击暂停/继续（可逆），右侧固定「停止并保存」。 */
@Composable
private fun Shutter(mode: CapMode, recording: Boolean, paused: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    val label = when {
        recording && paused -> tr(if (mode == CapMode.video) "rec.resume.video" else "rec.resume.audio")
        recording -> tr(if (mode == CapMode.video) "rec.pause.video" else "rec.pause.audio")
        mode == CapMode.photo -> tr("home.shutter.photo")
        mode == CapMode.video -> tr("home.shutter.startVideo")
        else -> tr("home.shutter.startAudio")
    }
    if (LocalAudioPage.current) {
        Box(
            Modifier.size(100.dp).border(1.5.dp, Tk.D.rule, CircleShape).padding(8.dp).clip(CircleShape).background(Tk.D.accent)
                .clickable(enabled = enabled, onClick = onClick).semantics { contentDescription = label },
            contentAlignment = Alignment.Center,
        ) {
            if (recording && paused) {
                Icon(painterResource(R.drawable.ic_play_arrow), contentDescription = null, tint = Tk.L.onAccent, modifier = Modifier.size(40.dp))
            } else if (recording) {
                Row(horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(width = 7.dp, height = 26.dp).clip(RoundedCornerShape(2.dp)).background(Tk.L.onAccent))
                    Box(Modifier.size(width = 7.dp, height = 26.dp).clip(RoundedCornerShape(2.dp)).background(Tk.L.onAccent))
                }
            } else {
                Box(Modifier.size(28.dp).clip(CircleShape).background(Tk.L.onAccent))
            }
        }
        return
    }
    // Keep a fixed 100dp slot matching the audio shutter so switching Photo <-> Video <-> Audio causes exact 0px vertical shift.
    Box(Modifier.size(100.dp), contentAlignment = Alignment.Center) {
        Box(
            Modifier.size(74.dp).clip(CircleShape).border(2.dp, Color.White.copy(alpha = 0.9f), CircleShape)
                .clickable(enabled = enabled, onClick = onClick).semantics { contentDescription = label },
            contentAlignment = Alignment.Center,
        ) {
            if (recording && paused) {
                Icon(painterResource(R.drawable.ic_play_arrow), contentDescription = null, tint = Color.White, modifier = Modifier.size(40.dp))
            } else if (recording) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(width = 6.dp, height = 24.dp).clip(RoundedCornerShape(2.dp)).background(Color.White))
                    Box(Modifier.size(width = 6.dp, height = 24.dp).clip(RoundedCornerShape(2.dp)).background(Color.White))
                }
            } else {
                Box(
                    Modifier.size(60.dp).clip(CircleShape)
                        .background(if (mode == CapMode.photo) Color.White else Tk.S.failed),
                )
            }
        }
    }
}

/** 最近一件的真缩略图 +「资料库」字样，是影像浏览的入口。 */
@Composable
private fun LibraryEntry(item: CaptureItem?, onClick: () -> Unit) {
    val label = tr("library.open")
    Column(
        Modifier.clickable(role = Role.Button, onClickLabel = label, onClick = onClick).semantics(mergeDescendants = true) {},
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Box(Modifier.size(Tk.touchMin).clip(RoundedCornerShape(Tk.R.md)).border(0.5.dp, pageRule(), RoundedCornerShape(Tk.R.md))) {
            if (item == null) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.ic_photo), contentDescription = null, tint = ink(0.3f), modifier = Modifier.size(16.dp))
            } else {
                Thumb(item)
                Box(Modifier.align(Alignment.TopEnd).padding(3.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f)).padding(1.5.dp)) {
                    StatusDot(item, onDark = true, size = 5.dp)
                }
            }
        }
        Text(label, style = Fonts.small(), color = ink(0.75f))
    }
}

@Composable
private fun Thumb(item: CaptureItem) {
    if (item.kind == MediaKind.audio) Box(Modifier.fillMaxSize().background(Tk.D.surface), contentAlignment = Alignment.Center) {
        Icon(painterResource(R.drawable.ic_graphic_eq), contentDescription = null, tint = ink(0.75f), modifier = Modifier.size(20.dp))
    } else AsyncImage(model = item.localFile, contentDescription = tr("home.thumb"), contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
}

private fun granted(context: Context, permission: String): Boolean =
    context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

private fun openAppSettings(context: Context) {
    val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    runCatching { context.startActivity(intent) }
}

private fun locationGranted(context: Context): Boolean =
    granted(context, Manifest.permission.ACCESS_FINE_LOCATION) || granted(context, Manifest.permission.ACCESS_COARSE_LOCATION)
