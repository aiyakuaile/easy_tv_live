package com.aiyakuaile.tvlive

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.Intent
import android.content.res.Configuration
import android.media.AudioAttributes
import android.media.SoundPool
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale
import androidx.core.content.FileProvider
import java.io.File
import kotlin.math.hypot
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // TV 焦点音效：SoundPool 低延迟、可快速连发。同类音效单声道：
    // 播新声前停掉同类旧声，连按时多流叠加相位干涉/削波会滋啦响。
    private var focusSoundPool: SoundPool? = null
    private var focusTickId = 0
    private var focusEdgeId = 0
    private var focusTickStream = 0
    private var focusEdgeStream = 0
    private val focusSoundsReady = mutableSetOf<Int>()

    // AI 播报 TTS：系统 TextToSpeech，speak 的 result 在播完/被停时回。
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsPending: MethodChannel.Result? = null
    private var ttsUtterance = 0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "easy_tv_live/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTelevision" -> result.success(isTelevision())
                    "playFocusSound" -> {
                        playFocusSound(call.argument<String>("kind"), call.argument<Double>("volume") ?: 1.0)
                        result.success(true)
                    }
                    "deviceInfo" -> result.success(deviceInfo())
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("no_path", "path is empty", null)
                        } else {
                            try {
                                installApk(path)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("install_failed", e.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "easy_tv_live/tts")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "speak" -> speakTts(call.argument<String>("text") ?: "", call.argument<String>("lang") ?: "zh-CN", call.argument<String>("voice") ?: "", result)
                    "voices" -> listTtsVoices(result)
                    "stop" -> {
                        tts?.stop()
                        finishTts()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun finishTts() {
        val pending = ttsPending
        ttsPending = null
        runOnUiThread { pending?.success(true) }
    }

    private fun speakTts(text: String, lang: String, voiceId: String, result: MethodChannel.Result) {
        if (text.isEmpty()) {
            result.success(true)
            return
        }
        finishTts()
        ttsPending = result
        val speakNow = {
            val engine = tts
            if (engine == null) {
                finishTts()
            } else {
                val chosen = if (voiceId.isNotEmpty()) engine.voices?.firstOrNull { it.name == voiceId } else null
                if (chosen != null) {
                    engine.voice = chosen
                } else {
                    engine.language = if (lang.startsWith("en")) Locale.US else Locale.SIMPLIFIED_CHINESE
                }
                engine.setSpeechRate(1.05f)
                engine.setPitch(1.05f)
                val id = "ai-${++ttsUtterance}"
                engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) {}
                    override fun onDone(utteranceId: String?) = finishTts()
                    @Deprecated("deprecated")
                    override fun onError(utteranceId: String?) = finishTts()
                    override fun onStop(utteranceId: String?, interrupted: Boolean) = finishTts()
                })
                if (engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) == TextToSpeech.ERROR) finishTts()
            }
        }
        if (tts != null && ttsReady) {
            speakNow()
        } else if (tts == null) {
            tts = TextToSpeech(this) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                if (ttsReady) speakNow() else finishTts()
            }
        } else {
            // 引擎初始化中：等就绪回调里的 speakNow 不会触发本次，
            // 直接放弃本次播报，避免悬挂。
            finishTts()
        }
    }

    /** 枚举系统 TTS 音色（id=Voice.name），引擎未就绪先初始化。 */
    private fun listTtsVoices(result: MethodChannel.Result) {
        val reply = {
            val list = tts?.voices?.map {
                mapOf("id" to it.name, "name" to it.name, "locale" to it.locale.toLanguageTag())
            } ?: emptyList()
            runOnUiThread { result.success(list) }
        }
        if (tts != null && ttsReady) {
            reply()
        } else if (tts == null) {
            tts = TextToSpeech(this) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                reply()
            }
        } else {
            result.success(emptyList<Map<String, String>>())
        }
    }

    /**
     * 焦点音效播放：首次调用时懒加载 Flutter assets 里的 wav，
     * 未加载完的那几声直接丢弃（不排队补响）。音量走媒体音量，
     * 再按设置档位 [volume]（0~1）缩放 tick/edge。
     */
    private fun playFocusSound(kind: String?, volume: Double) {
        try {
            if (focusSoundPool == null) {
                val pool = SoundPool.Builder()
                    .setMaxStreams(2)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    .build()
                pool.setOnLoadCompleteListener { _, sampleId, status ->
                    if (status == 0) focusSoundsReady.add(sampleId)
                }
                // 先解到 cache 再按路径加载：wav 可能被 aapt 压缩，
                // openFd 对压缩资产会抛异常。
                focusTickId = pool.load(extractAsset("focus_tick.wav"), 1)
                focusEdgeId = pool.load(extractAsset("focus_edge.wav"), 1)
                focusSoundPool = pool
            }
            val isEdge = kind == "edge"
            val id = if (isEdge) focusEdgeId else focusTickId
            if (id != 0 && focusSoundsReady.contains(id)) {
                val v = volume.toFloat().coerceIn(0f, 1f)
                if (v > 0f) {
                    val pool = focusSoundPool
                    // 停同类旧声再播新声：旧声此时已衰减到尾部（节流
                    // 保证间隔），截断幅度小，不产生新的点击声。
                    val oldStream = if (isEdge) focusEdgeStream else focusTickStream
                    if (oldStream != 0) pool?.stop(oldStream)
                    val stream = pool?.play(id, v, v, 1, 0, 1f) ?: 0
                    if (isEdge) focusEdgeStream = stream else focusTickStream = stream
                }
            }
        } catch (_: Exception) {
            // 音效失败静默，绝不影响遥控导航。
        }
    }

    private fun extractAsset(name: String): String {
        val file = File(cacheDir, "v3_$name")
        // 每次覆盖：只判存在会一直用旧版缓存音效，换文件不生效。
        run {
            assets.open("flutter_assets/assets/audio/$name").use { input ->
                file.outputStream().use { output -> input.copyTo(output) }
            }
        }
        return file.absolutePath
    }

    override fun onDestroy() {
        tts?.shutdown()
        tts = null
        focusSoundPool?.release()
        focusSoundPool = null
        super.onDestroy()
    }

    /**
     * 应用内更新：拉起系统安装器安装下载好的 APK。
     * 替代已停止维护的 apk_installer 插件（其 compileSdk 33 与新版 AndroidX 不兼容）。
     * Android 8+ 需要用户先授权“安装未知应用”，没授权时先跳设置页。
     */
    private fun installApk(path: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
            )
            return
        }
        val file = File(path)
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }


    /**
     * 单包同时支持手机与电视：运行时判断设备类型。
     * 没有单一信号能 100% 区分（国产盒子多是普通安卓系统），按可信度分层：
     * 1. Leanback / android.hardware.type.television / 电视 UiMode —— 官方电视标志，命中即电视；
     * 2. 屏幕物理对角线 >= 18 英寸且横屏 —— 手机/平板达不到，判电视；
     * 其余判非电视。识别仍不准时用户可在设置里手动切换显示模式。
     */
    /** 屏幕物理对角线（英寸），由像素和 xdpi/ydpi 换算。 */
    private fun diagonalInches(): Double {
        val metrics = resources.displayMetrics
        if (metrics.xdpi <= 0 || metrics.ydpi <= 0) return 0.0
        return hypot(
            (metrics.widthPixels / metrics.xdpi).toDouble(),
            (metrics.heightPixels / metrics.ydpi).toDouble()
        )
    }

    /** 设备识别信息，设置页展示识别依据用。 */
    private fun deviceInfo(): Map<String, Any> {
        val metrics = resources.displayMetrics
        return mapOf(
            "isTelevision" to isTelevision(),
            "widthPixels" to metrics.widthPixels,
            "heightPixels" to metrics.heightPixels,
            "diagonalInches" to diagonalInches()
        )
    }

    private fun isTelevision(): Boolean {
        val pm = packageManager
        if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) return true
        if (pm.hasSystemFeature("android.hardware.type.television")) return true
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        if (uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return true

        // 屏幕尺寸信号：物理对角线 >= 18 英寸且横屏，手机和平板都达不到
        // （平板最大约 13 英寸），可覆盖误报触摸屏的盒子。
        // 注意不能只看像素：手机像素也高，必须换算成物理英寸。
        val metrics = resources.displayMetrics
        if (metrics.widthPixels > metrics.heightPixels && diagonalInches() >= 18.0) return true

        return false
    }

}
