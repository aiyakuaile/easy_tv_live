package com.aiyakuaile.tvlive

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import kotlin.math.hypot
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "easy_tv_live/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTelevision" -> result.success(isTelevision())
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
     * 3. 有触摸屏 —— 手机/平板，判非电视（电视和盒子没有触摸屏）；
     * 4. 有陀螺仪/距离传感器 —— 手机平板标配，判非电视；
     * 5. 无触摸屏且无电话功能 —— 国产电视盒子的典型特征，判电视；
     * 6. 其余判非电视。识别仍不准时用户可在设置里手动切换显示模式。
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

        if (pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)) return false

        // 传感器信号：陀螺仪/距离传感器是手机平板的标配，
        // 电视和盒子基本没有（少数盒子带加速度计，但不会有陀螺仪+距离）。
        if (pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_GYROSCOPE) ||
            pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_PROXIMITY)
        ) return false

        if (!pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)) return true
        return false
    }

}
