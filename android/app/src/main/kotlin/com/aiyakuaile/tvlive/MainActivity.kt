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
     * 2. 有触摸屏 —— 手机/平板，判非电视（电视和盒子没有触摸屏）；
     * 3. 无触摸屏且无电话功能 —— 国产电视盒子的典型特征，判电视；
     * 4. 其余判非电视。识别仍不准时用户可在设置里手动切换显示模式。
     */
    private fun isTelevision(): Boolean {
        val pm = packageManager
        if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) return true
        if (pm.hasSystemFeature("android.hardware.type.television")) return true
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        if (uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return true

        if (pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)) return false
        if (!pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)) return true
        return false
    }

}
