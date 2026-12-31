package dev.pages.abts

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.app.NotificationManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import android.telephony.PhoneStateListener
import android.telephony.TelephonyManager
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {

    companion object {
        private const val CACHE_CHANNEL_ID = "dev.pages.abts.channel.cache"
        private const val CACHE_NOTIFY_ID = 4201
    }

    private var audioManager: AudioManager? = null
    private var focusCallback: EventChannel.EventSink? = null
    private var focusRequest: AudioFocusRequest? = null
    private var cacheNotifyManager: NotificationManager? = null

    /// 来电状态监听（听书模式来电暂停/挂断恢复）
    private var telephonyManager: TelephonyManager? = null
    private var phoneListener: PhoneStateListener? = null
    private var phoneListenerRegistered = false
    private var lastCallState = TelephonyManager.CALL_STATE_IDLE

    /// 全屏模式（由 Dart 侧 `abts/device` 的 setFullscreen 控制）
    private var fullscreen = false

    /// abts/device 通道：既接收 Dart 调用，也向 Dart 推送亮/熄屏事件
    private var deviceChannel: MethodChannel? = null

    /// 音乐流活跃轮询（isMusicActive watch）：
    /// 长安车机语音助手唤醒完全不走 Android 音频焦点通知第三方 App，
    /// 只能在路由层直接切换音频流。播放期间每秒探测 isMusicActive，
    /// true→false 连续 2 次确认即向 Dart 推 musicInactive（听书模式暂停），
    /// false→true 推 musicActive（配合 5s 延迟续播）。
    private val watchHandler = Handler(Looper.getMainLooper())
    private var watchRunning = false
    private var watchLastStable = false
    private var watchPending: Boolean? = null
    private var watchStreak = 0

    /// 麦克风占用检测（听书模式语音助手「监听阶段」的信号）：
    /// 日志实锤助手监听用户说话时音乐流不中断（14 分钟会话仅 TTS 瞬间切流 2s），
    /// isMusicActive 在监听阶段天然失明。助手监听时占用录音会话，轮询
    /// activeRecordingConfigurations（API 24+，无需权限）即可感知「有人开麦」。
    /// 开麦立即上报 micActive，闭麦连续 8 次才上报 micIdle（防抖覆盖助手
    /// 说完话 5-8s 自动退出监听 + TTS 与监听之间的开合麦间隙）。
    private var micLastStable = false
    private var micPending: Boolean? = null
    private var micStreak = 0

    /// 助手 TTS 检测状态（usage=ASSISTANT 播放流探测）
    private var assistantLastStable = false
    private var assistantPending: Boolean? = null
    private var assistantStreak = 0

    private var navLastStable = false
    private var navPending: Boolean? = null
    private var navStreak = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyRendererPreference()
        disableSystemFocusHighlight(window.decorView)
        // 熄屏/亮屏广播：熄屏即车机熄火休眠的前兆，用于暂停播放并禁止自动续播
        try {
            val screenFilter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(screenReceiver, screenFilter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(screenReceiver, screenFilter)
            }
        } catch (_: Exception) {
            // 个别 ROM 限制注册时忽略，不影响正常播放
        }
        // 语音/媒体取证广播：车机语音助手不经过音频焦点，这里拦截系统可能
        // 广播的语音指令与媒体状态变化，第一时间写原生日志（下一轮语音测试
        // 双保险取证），并转发 Dart 侧 LogCollector
        try {
            val probeFilter = IntentFilter().apply {
                addAction(Intent.ACTION_VOICE_COMMAND)
                addAction(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                addAction("com.android.music.playstatechanged")
                addAction("com.android.music.metachanged")
                addAction("com.android.music.playbackcomplete")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(probeReceiver, probeFilter, Context.RECEIVER_EXPORTED)
            } else {
                registerReceiver(probeReceiver, probeFilter)
            }
        } catch (_: Exception) {
            // 注册失败不影响播放
        }
    }


    /// 渲染后端选择：Impeller / Skia。
    ///
    /// Flutter 3.44 在 Android 上默认 Impeller（Vulkan）。部分 Android 9 车机
    /// 的 GPU 驱动（MT8666 这类 Mali/PowerVR 方案）存在 Impeller 兼容性
    /// 问题（首帧黑屏、着色器编译失败、滚动掉帧）。
    ///
    /// 用户可在「屏幕缩放与边距调整」里切换，切换后**重启 App 生效**：
    /// 渲染后端在 FlutterEngine 创建时就固定，运行期无法切换。
    ///
    /// 默认保持 Flutter 默认（Impeller 开），只有用户在车机上实测出问题
    /// 才手动关掉并重启——不做无依据的默认降级。
    private fun applyRendererPreference() {
        try {
            // Flutter 的 SharedPreferences 键在原生侧带 flutter. 前缀
            val prefs = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
            val disabled = prefs.getBoolean("flutter.abts_disable_impeller", false)
            if (disabled) {
                // 官方支持的关闭方式：启动参数 --enable-impeller=false
                intent?.putExtra("enable-impeller", "false")
            }
        } catch (_: Exception) {
            // 读不到偏好就用引擎默认值，不影响启动
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // 车机语音/浮层抢占焦点后系统栏常会回来，焦点回来时再套一次
        if (hasFocus && fullscreen) applyFullscreen(true)
    }

    override fun onPostResume() {
        super.onPostResume()
        disableSystemFocusHighlight(window.decorView)
        // 个别车机在恢复前台时会重置窗口 flag，回到前台重新套一次全屏
        if (fullscreen) {
            applyFullscreen(true)
            startReapplyLoop()
        }
    }

    override fun onPause() {
        super.onPause()
        // 退到后台停止周期重套，避免无谓唤醒
        window?.decorView?.removeCallbacks(fullscreenReapply)
    }

    /// 全屏期间周期性重套：车机语音/系统浮层/休眠唤醒都可能重置系统栏，
    /// 只在生命周期回调里补一次不够（API 29 及以下尤其明显）。
    private val fullscreenReapply = object : Runnable {
        override fun run() {
            if (!fullscreen) return
            applyFullscreen(true)
            window?.decorView?.postDelayed(this, 2000)
        }
    }

    private fun startReapplyLoop() {
        val dv = window?.decorView ?: return
        dv.removeCallbacks(fullscreenReapply)
        dv.postDelayed(fullscreenReapply, 2000)
    }

    /// 全屏：窗口级 FLAG_FULLSCREEN + FLAG_LAYOUT_NO_LIMITS + 沉浸式 flags 全开。
    /// API 30+ 走 WindowInsetsController；24~29 走 systemUiVisibility 全套。
    private fun applyFullscreen(on: Boolean) {
        val w = window ?: return
        if (on) {
            w.addFlags(
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                    WindowManager.LayoutParams.FLAG_FULLSCREEN,
            )
        } else {
            w.clearFlags(
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                    WindowManager.LayoutParams.FLAG_FULLSCREEN,
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val attrs = w.attributes
            attrs.layoutInDisplayCutoutMode = if (on) {
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            } else {
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
            }
            w.attributes = attrs
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            w.setDecorFitsSystemWindows(!on)
            val controller = w.insetsController
            if (on) {
                controller?.hide(
                    WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars(),
                )
                controller?.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            } else {
                controller?.show(
                    WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars(),
                )
            }
        } else {
            @Suppress("DEPRECATION")
            w.decorView.systemUiVisibility = if (on) {
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                    View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                    View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                    View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                    View.SYSTEM_UI_FLAG_FULLSCREEN or
                    View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            } else {
                View.SYSTEM_UI_FLAG_VISIBLE
            }
        }
    }

    /// Flutter 自己绘制焦点态；关掉 Android 给 FlutterView 套的默认焦点框，
    /// 否则电视上用遥控器操作时整个画面四周会出现一圈系统配色的边框。
    private fun disableSystemFocusHighlight(view: View) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        view.defaultFocusHighlightEnabled = false
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                disableSystemFocusHighlight(view.getChildAt(i))
            }
        }
    }

    /// 熄屏 / 亮屏：车机熄火休眠时会熄屏，通知 Dart 侧暂停并禁止后台自动续播；
    /// 亮屏只用于让 Dart 知晓状态，是否允许播放由「应用是否回到前台」决定
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> notifyDart("screenOff")
                Intent.ACTION_SCREEN_ON -> notifyDart("screenOn")
            }
        }
    }

    /// 语音/媒体广播取证：每个到达的广播立刻落原生日志并转发 Dart
    private val probeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            NativeLog.append(this@MainActivity, "Probe", action)
            try {
                focusCallback?.success("broadcast:$action")
            } catch (_: Exception) {
                // Dart 未监听时忽略
            }
        }
    }

    private fun currentMusicActive(): Boolean {
        return try {
            audioManager?.isMusicActive == true
        } catch (_: Exception) {
            false
        }
    }

    /// 助手 TTS 检测（v1.4.56）：12-09 日志实锤——长安助手监听阶段不切音乐流
    /// （musicInactive 零次），录音会话被常驻唤醒服务全天占用（mic 恒 busy，
    /// 开麦检测在本车失效），焦点事件只收到 GAIN 不见 ducked。
    /// 助手交互当前唯一可靠信号 = 助手自身的 TTS 播放流：
    /// 枚举活动播放（API 26+，无需权限），usage=USAGE_ASSISTANT。
    /// 注意：getActivePlaybackConfigurations 只返回正在播放的会话，
    /// 且 AudioPlaybackConfiguration.getState 是 SystemApi（三方不可用），无需判 state。
    private fun assistantPlaybackBusy(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val am = audioManager ?: return false
        return try {
            am.activePlaybackConfigurations.any { cfg ->
                try {
                    cfg.audioAttributes.usage == AudioAttributes.USAGE_ASSISTANT
                } catch (_: Exception) {
                    false
                }
            }
        } catch (_: Exception) {
            false
        }
    }

    /// 导航播报探测（v1.4.57）：usage=USAGE_ASSISTANCE_NAVIGATION_GUIDANCE
    /// 的活动播放流（API 26+，无需权限）。12-10 日志实锤快照 playback=u12
    /// 与播报时段完全吻合。
    private fun navigationPlaybackBusy(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val am = audioManager ?: return false
        return try {
            am.activePlaybackConfigurations.any { cfg ->
                try {
                    cfg.audioAttributes.usage ==
                        AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE
                } catch (_: Exception) {
                    false
                }
            }
        } catch (_: Exception) {
            false
        }
    }

    /// 活动播放的 usage 快照（焦点事件归因：区分助手 TTS / 导航 / 其他媒体）
    private fun usageSnapshot(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return "n/a"
        return try {
            audioManager?.activePlaybackConfigurations
                ?.mapNotNull { cfg ->
                    try {
                        "u${cfg.audioAttributes.usage}"
                    } catch (_: Exception) {
                        null
                    }
                }
                ?.joinToString(",")
                ?.takeIf { it.isNotEmpty() } ?: "none"
        } catch (_: Exception) {
            "err"
        }
    }

    /// 每秒探测：连续 2 次相同读数才确认迁移，过滤单次抖动
    private val musicWatch = object : Runnable {
        override fun run() {
            if (!watchRunning) return
            val active = currentMusicActive()
            if (watchPending == null || watchPending != active) {
                watchPending = active
                watchStreak = 1
            } else {
                watchStreak++
            }
            if (watchStreak >= 2 && watchPending != watchLastStable) {
                watchLastStable = active
                val event = if (active) "musicActive" else "musicInactive"
                NativeLog.append(this@MainActivity, "MusicWatch", event)
                try {
                    focusCallback?.success(event)
                } catch (_: Exception) {
                    // Dart 未监听时忽略
                }
            }
            // 麦克风占用探测：开麦立即报，闭麦连续 8 次才报（防抖）
            val micBusy = try {
                audioManager?.activeRecordingConfigurations?.isNotEmpty() == true
            } catch (_: Exception) {
                false
            }
            if (micPending == null || micPending != micBusy) {
                micPending = micBusy
                micStreak = 1
            } else {
                micStreak++
            }
            val micNeed = if (micBusy) 1 else 8
            if (micStreak >= micNeed && micLastStable != micBusy) {
                micLastStable = micBusy
                val event = if (micBusy) "micActive" else "micIdle"
                NativeLog.append(this@MainActivity, "MusicWatch", event)
                try {
                    focusCallback?.success(event)
                } catch (_: Exception) {
                    // Dart 未监听时忽略
                }
            }

            // 助手 TTS 探测：TTS 出声立即报；静默连续 10 秒才报 idle
            // （覆盖助手逐句 TTS 之间 2~5s 的停顿，避免句间误续播）
            val assistantBusy = try {
                assistantPlaybackBusy()
            } catch (_: Exception) {
                false
            }
            if (assistantPending == null || assistantPending != assistantBusy) {
                assistantPending = assistantBusy
                assistantStreak = 1
            } else {
                assistantStreak++
            }
            val assistantNeed = if (assistantBusy) 1 else 10
            if (assistantStreak >= assistantNeed && assistantLastStable != assistantBusy) {
                assistantLastStable = assistantBusy
                val event = if (assistantBusy) "assistantActive" else "assistantIdle"
                // 附带 usage 快照：下次日志可直接归因 u1=媒体/u12=导航/u16=助手
                NativeLog.append(this@MainActivity, "MusicWatch", "$event, playback=${usageSnapshot()}")
                try {
                    focusCallback?.success(event)
                } catch (_: Exception) {
                    // Dart 未监听时忽略
                }
            }

            // 导航播报探测（v1.4.57）：12-10 日志实锤——长安导航播报以
            // GAIN_TRANSIENT_MAY_DUCK 抢焦点，被 duck 方收不到任何事件，
            // 播报结束后系统才补发 GAIN（焦点全程对播报失明）。
            // 唯一可靠信号 = usage=NAVIGATION_GUIDANCE 的播放流：
            // 出声立即报（压低音量），静默连续 3 秒报 idle（还原音量）。
            val navBusy = try {
                navigationPlaybackBusy()
            } catch (_: Exception) {
                false
            }
            if (navPending == null || navPending != navBusy) {
                navPending = navBusy
                navStreak = 1
            } else {
                navStreak++
            }
            val navNeed = if (navBusy) 1 else 3
            if (navStreak >= navNeed && navLastStable != navBusy) {
                navLastStable = navBusy
                val event = if (navBusy) "navigationActive" else "navigationIdle"
                // 附带 usage 快照：区分导航(u12)/助手(u16)/媒体(u1)同屏混播
                NativeLog.append(this@MainActivity, "MusicWatch", "$event, playback=${usageSnapshot()}")
                try {
                    focusCallback?.success(event)
                } catch (_: Exception) {
                    // Dart 未监听时忽略
                }
            }
            watchHandler.postDelayed(this, 1000)
        }
    }

    private fun setMusicWatch(on: Boolean) {
        if (on == watchRunning) return
        watchRunning = on
        watchHandler.removeCallbacks(musicWatch)
        if (on) {
            // 起始基准取当前真实读数，避免启动瞬间误报迁移
            watchLastStable = currentMusicActive()
            watchPending = null
            watchStreak = 0
            // 麦克风基准同样取当前真实状态，避免 watch 开启瞬间误报
            micLastStable = try {
                audioManager?.activeRecordingConfigurations?.isNotEmpty() == true
            } catch (_: Exception) {
                false
            }
            micPending = null
            micStreak = 0
            assistantLastStable = try {
                assistantPlaybackBusy()
            } catch (_: Exception) {
                false
            }
            assistantPending = null
            assistantStreak = 0
            navLastStable = try {
                navigationPlaybackBusy()
            } catch (_: Exception) {
                false
            }
            navPending = null
            navStreak = 0
            NativeLog.append(
                this,
                "MusicWatch",
                "watch on, start=$watchLastStable mic=$micLastStable assistant=$assistantLastStable nav=$navLastStable",
            )
            watchHandler.post(musicWatch)
        } else {
            NativeLog.append(this, "MusicWatch", "watch off")
        }
    }

    private fun notifyDart(method: String) {
        runOnUiThread {
            try {
                deviceChannel?.invokeMethod(method, null)
            } catch (_: Exception) {
                // 通道未就绪时忽略
            }
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        // 焦点事件全量落日志（v1.4.56 补缺口）：此前 loss 侧零日志，
        // 12-09 出现 40 次 gained 无对应 ducked 的谜团，靠这里揭示真实到达的事件
        when (focusChange) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                NativeLog.append(this, "Focus", "GAIN；playback=${usageSnapshot()}")
                focusCallback?.success("gained")
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                NativeLog.append(this, "Focus", "TRANSIENT loss；playback=${usageSnapshot()}")
                focusCallback?.success("interrupted")
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                NativeLog.append(this, "Focus", "CAN_DUCK loss；playback=${usageSnapshot()}")
                focusCallback?.success("ducked")
            }

            AudioManager.AUDIOFOCUS_LOSS -> {
                NativeLog.append(this, "Focus", "PERMANENT loss；playback=${usageSnapshot()}")
                focusCallback?.success("lost")
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager

        // 音频焦点
        telephonyManager = getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/audio_focus",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "request" -> result.success(requestFocus(call.argument<String>("mode")))
                "abandon" -> {
                    abandonFocus()
                    result.success(true)
                }
                "getCallState" -> result.success(getCallState())
                "registerPhoneListener" -> {
                    registerPhoneListener()
                    result.success(true)
                }
                "setMusicWatch" -> {
                    setMusicWatch(call.argument<Boolean>("on") ?: false)
                    result.success(true)
                }
                "isMusicActive" -> result.success(currentMusicActive())
                else -> result.notImplemented()
            }
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/audio_focus_events",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                focusCallback = events
            }

            override fun onCancel(arguments: Any?) {
                focusCallback = null
            }
        })

        // 保存图片到相册
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/gallery",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "saveImage" -> {
                    val base64 = call.argument<String>("base64")
                    val name = call.argument<String>("name") ?: "image"
                    if (base64 == null) {
                        result.success(null)
                    } else {
                        result.success(saveImageToGallery(base64, name))
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 打开外部链接（浏览器）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/browser",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        result.success(openExternal(url))
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 离线缓存进度通知（后台缓存时显示）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/cache_notify",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val title = call.argument<String>("title") ?: "正在缓存"
                    val text = call.argument<String>("text") ?: ""
                    val progress = call.argument<Int>("progress") ?: -1
                    updateCacheNotification(title, text, progress)
                    result.success(true)
                }

                "cancel" -> {
                    cacheNotifyManager?.cancel(CACHE_NOTIFY_ID)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        // 存储可用空间（缓存前预检，避免下到一半才失败）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/storage",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "freeBytes" -> {
                    try {
                        // 传入路径时按该分区算（缓存切到 SD 卡后要检测对应分区）；
                        // 不传就按应用内部存储算
                        val path = call.argument<String>("path")
                        val stat = if (path.isNullOrBlank()) {
                            StatFs(filesDir.absolutePath)
                        } else {
                            StatFs(path)
                        }
                        result.success(if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN_MR2) {
                            stat.availableBytes
                        } else {
                            @Suppress("DEPRECATION")
                            stat.availableBlocks.toLong() * stat.blockSize.toLong()
                        })
                    } catch (e: Exception) {
                        result.success(-1L)
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 设备形态（宽屏无触摸 / 方向键设备判定：车机中控、遥控盒子）
        val device = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/device",
        )
        deviceChannel = device
        device.setMethodCallHandler { call, result ->
            when (call.method) {
                "isLeanback" -> {
                    try {
                        val pm = packageManager
                        val leanback =
                            pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                                pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK_ONLY)
                        val touch =
                            pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
                        // 部分车机盒子未声明 leanback 特性，但用方向键导航且无触摸屏，同样按宽屏对待
                        val dpad = resources.configuration.navigation ==
                            android.content.res.Configuration.NAVIGATION_DPAD
                        result.success((leanback && !touch) || (!touch && dpad))
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }

                // 重建布局参数后自动重启（切换「使用设备」为车机时使用）
                "restart" -> {
                    result.success(true)
                    try {
                        val intent = packageManager.getLaunchIntentForPackage(packageName)
                        intent?.addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP,
                        )
                        if (intent != null) startActivity(intent)
                    } catch (_: Exception) {
                        // 个别车机限制自启动时忽略，用户手动重开同样生效
                    }
                    android.os.Handler(mainLooper).postDelayed({
                        android.os.Process.killProcess(android.os.Process.myPid())
                    }, 400)
                }

                // 全屏模式：窗口级 + 沉浸式全套，全屏期间周期性重套防止被系统重置
                "setFullscreen" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    fullscreen = on
                    applyFullscreen(on)
                    if (on) {
                        startReapplyLoop()
                    } else {
                        window?.decorView?.removeCallbacks(fullscreenReapply)
                    }
                    result.success(true)
                }

                // 全屏后仍可见的系统状态栏高度（像素）。
                // 部分车机的状态栏由厂商常驻覆盖层绘制，应用无权隐藏，
                // Dart 侧据此把内容下移避让，避免被顶栏压住。
                "statusBarInset" -> {
                    val inset = try {
                        val insets = window.decorView.rootWindowInsets
                        when {
                            insets == null -> 0
                            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ->
                                insets.getInsets(WindowInsets.Type.statusBars()).top
                            else -> {
                                @Suppress("DEPRECATION")
                                insets.systemWindowInsetTop
                            }
                        }
                    } catch (_: Exception) {
                        0
                    }
                    result.success(inset)
                }

                // 开机计时（毫秒，不含深度休眠）：Dart 侧配合墙钟检测熄火休眠
                "elapsedRealtime" -> result.success(
                    android.os.SystemClock.elapsedRealtime(),
                )

                // 完全退出：车机没有后台任务管理，结束前台服务与进程
                "exit" -> {
                    result.success(true)
                    try {
                        stopService(
                            Intent(this, com.ryanheise.audioservice.AudioService::class.java),
                        )
                    } catch (_: Exception) {
                        // 服务未启动时忽略
                    }
                    // 一并移除最近任务里的条目，避免车机点开又回到旧画面
                    try {
                        finishAndRemoveTask()
                    } catch (_: Exception) {
                        // 个别 ROM 不支持时忽略
                    }
                    android.os.Handler(mainLooper).postDelayed({
                        android.os.Process.killProcess(android.os.Process.myPid())
                    }, 300)
                }

                else -> result.notImplemented()
            }
        }

        // 电池优化（后台留存）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "abts/battery",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isIgnoring" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(pm.isIgnoringBatteryOptimizations(packageName))
                }

                "requestIgnore" -> {
                    try {
                        startActivity(
                            Intent(
                                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    } catch (_: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS))
                        } catch (_: Exception) {
                            // 系统无对应设置页时忽略
                        }
                    }
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun requestFocus(mode: String?): Boolean {
        val am = audioManager ?: return false
        // 听书模式：CONTENT_TYPE_SPEECH + Dart 层策略分流——
        //   CAN_DUCK（导航播报）→ duck 压低音量；
        //   LOSS_TRANSIENT（语音助手唤醒）→ 立即暂停，GAIN 后延迟 5s 恢复。
        //   不再 setWillPauseWhenDucked(true)：那会把导航的 MAY_DUCK 请求也升级成
        //   LOSS_TRANSIENT，导航播报会被误暂停（实车验证教训）。
        val listen = mode == "listen"
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(
                            if (listen) AudioAttributes.CONTENT_TYPE_SPEECH
                            else AudioAttributes.CONTENT_TYPE_MUSIC
                        )
                        .build(),
                )
                .setOnAudioFocusChangeListener(focusListener)
                .setAcceptsDelayedFocusGain(true)
                .build()
            focusRequest = request
            val r = am.requestAudioFocus(request)
            r == AudioManager.AUDIOFOCUS_REQUEST_GRANTED || r == AudioManager.AUDIOFOCUS_REQUEST_DELAYED
        } else {
            val r = am.requestAudioFocus(
                focusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            )
            r == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
    }

    /** 当前通话状态：idle / ringing / offhook（需 READ_PHONE_STATE 权限） */
    private fun getCallState(): String {
        val tm = telephonyManager ?: return "idle"
        return when (tm.callState) {
            TelephonyManager.CALL_STATE_RINGING -> "ringing"
            TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
            else -> "idle"
        }
    }

    /** 来电状态监听：转投 Dart（听书模式来电暂停/挂断恢复） */
    private fun registerPhoneListener() {
        if (phoneListenerRegistered) return
        val tm = telephonyManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE)
                != PackageManager.PERMISSION_GRANTED
        ) {
            NativeLog.append(this, "AudioFocus", "无 READ_PHONE_STATE 权限，来电监听未注册")
            return
        }
        phoneListener = object : PhoneStateListener() {
            override fun onCallStateChanged(state: Int, phoneNumber: String?) {
                val event = when (state) {
                    TelephonyManager.CALL_STATE_RINGING -> "callStarted"
                    TelephonyManager.CALL_STATE_OFFHOOK -> "callStarted"
                    TelephonyManager.CALL_STATE_IDLE -> "callEnded"
                    else -> null
                }
                if (event != null && lastCallState != state) {
                    focusCallback?.success(event)
                }
                if (event != null) lastCallState = state
            }
        }
        try {
            tm.listen(phoneListener, PhoneStateListener.LISTEN_CALL_STATE)
            phoneListenerRegistered = true
            lastCallState = tm.callState
            NativeLog.append(this, "AudioFocus", "来电监听已注册，初始状态=$lastCallState")
        } catch (e: Exception) {
            NativeLog.append(this, "AudioFocus", "来电监听注册失败: ${e.message}")
        }
    }

    private fun unregisterPhoneListener() {
        if (!phoneListenerRegistered) return
        try {
            telephonyManager?.listen(phoneListener, PhoneStateListener.LISTEN_NONE)
        } catch (_: Exception) {}
        phoneListenerRegistered = false
    }

    private fun abandonFocus() {
        val am = audioManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // 必须使用同一个 AudioFocusRequest 实例才能真正释放
            val request = focusRequest ?: return
            am.abandonAudioFocusRequest(request)
            focusRequest = null
        } else {
            am.abandonAudioFocus(focusListener)
        }
    }

    /** 用系统浏览器打开链接；没有可用浏览器时返回 false */
    private fun openExternal(url: String): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun updateCacheNotification(title: String, text: String, progress: Int) {
        try {
            val nm = cacheNotifyManager ?: run {
                val n = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                createCacheChannel(n)
                cacheNotifyManager = n
                n
            }
            val b = android.app.Notification.Builder(this, CACHE_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
            if (progress >= 0) {
                b.setProgress(100, progress, false)
            }
            nm.notify(CACHE_NOTIFY_ID, b.build())
        } catch (e: Exception) {
            // 没有通知权限等情况，忽略即可，不影响下载
        }
    }

    private fun createCacheChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = android.app.NotificationChannel(
                CACHE_CHANNEL_ID,
                "离线缓存",
                NotificationManager.IMPORTANCE_LOW,
            )
            ch.setShowBadge(false)
            ch.enableVibration(false)
            ch.setSound(null, null)
            nm.createNotificationChannel(ch)
        }
    }

    /** 保存 PNG 到系统相册，返回保存路径；失败返回 null */
    private fun saveImageToGallery(base64: String, name: String): String? {
        return try {
            val bytes = android.util.Base64.decode(base64, android.util.Base64.DEFAULT)
            val bitmap = android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                ?: return null
            val fileName = if (name.endsWith(".png")) name else "$name.png"

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = android.content.ContentValues().apply {
                    put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, fileName)
                    put(android.provider.MediaStore.Images.Media.MIME_TYPE, "image/png")
                    put(
                        android.provider.MediaStore.Images.Media.RELATIVE_PATH,
                        "Pictures/阿B听书",
                    )
                    put(android.provider.MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(
                    android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    values,
                ) ?: return null
                contentResolver.openOutputStream(uri)?.use { os ->
                    bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, os)
                }
                values.clear()
                values.put(android.provider.MediaStore.Images.Media.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                uri.toString()
            } else {
                @Suppress("DEPRECATION")
                val dir = java.io.File(
                    android.os.Environment.getExternalStoragePublicDirectory(
                        android.os.Environment.DIRECTORY_PICTURES,
                    ),
                    "阿B听书",
                )
                if (!dir.exists() && !dir.mkdirs()) return null
                val file = java.io.File(dir, fileName)
                java.io.FileOutputStream(file).use { os ->
                    bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, os)
                }
                android.media.MediaScannerConnection.scanFile(
                    this,
                    arrayOf(file.absolutePath),
                    arrayOf("image/png"),
                    null,
                )
                file.absolutePath
            }
        } catch (e: Exception) {
            null
        }
    }
}
