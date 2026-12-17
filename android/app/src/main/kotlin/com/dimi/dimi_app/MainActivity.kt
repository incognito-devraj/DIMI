package com.dimi.dimi_app

import android.content.Intent
import android.content.ClipData
import android.net.Uri
import android.os.Bundle
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import java.io.File
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val alarmChannel  = "com.dimi.dimi_app/alarm_scheduler"
    private val updateInstallerChannel = "com.dimi.dimi_app/update_installer"
    private val fallbackNotificationChannel = "com.dimi.dimi_app/fallback_notification"
    private val notificationActionChannel = "com.dimi.dimi_app/notification_action"
    private var fallbackTapChannel: MethodChannel? = null
    private var notificationActionMethodChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Ensure notification channels exist before anything else
        DimiNotificationHelper.ensureChannels(this)

        if (isFullScreenNotificationLaunch(intent)) {
            // Redirect to DimiReminderActivity BEFORE super.onCreate() so
            // Flutter engine never initialises in this process context.
            val redirect = Intent(this, DimiReminderActivity::class.java).apply {
                action = intent.action
                intent.extras?.let { putExtras(it) }
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_NO_ANIMATION
            }
            finish()
            startActivity(redirect)
            overridePendingTransition(0, 0)
            return
        }

        configureNotificationWindow(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        setIntent(intent)
        configureNotificationWindow(intent)
        super.onNewIntent(intent)
        if (intent.action == FALLBACK_NOTIFICATION_TAP_ACTION) {
            fallbackTapChannel?.invokeMethod("fallbackTap", fallbackTapArguments(intent))
        }
        if (intent.getStringExtra("actionId") in setOf(ACTION_MARK_DONE, ACTION_OPEN)) {
            notificationActionMethodChannel?.invokeMethod(
                "notificationAction",
                notificationActionArguments(intent),
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        fallbackTapChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            fallbackNotificationChannel,
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method != "takePendingTap") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (intent.action == FALLBACK_NOTIFICATION_TAP_ACTION) {
                    result.success(fallbackTapArguments(intent))
                    intent.action = null
                    intent.removeExtra("payload")
                    intent.removeExtra("notificationId")
                } else {
                    result.success(null)
                }
            }
        }

        notificationActionMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            notificationActionChannel,
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "hasPendingAction") {
                    result.success(
                        intent.getStringExtra("actionId") in
                            setOf(ACTION_MARK_DONE, ACTION_OPEN),
                    )
                    return@setMethodCallHandler
                }
                if (call.method == "peekPendingAction") {
                    result.success(
                        if (intent.getStringExtra("actionId") in
                            setOf(ACTION_MARK_DONE, ACTION_OPEN)) {
                            notificationActionArguments(intent)
                        } else {
                            null
                        },
                    )
                    return@setMethodCallHandler
                }
                if (call.method != "takePendingAction") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (intent.getStringExtra("actionId") in
                    setOf(ACTION_MARK_DONE, ACTION_OPEN)) {
                    result.success(notificationActionArguments(intent))
                    intent.removeExtra("actionId")
                    intent.removeExtra("payload")
                    intent.removeExtra("notificationId")
                    intent.action = null
                } else {
                    result.success(null)
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updateInstallerChannel)
            .setMethodCallHandler { call, result ->
                if (call.method != "installApk") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                        result.success("permission_required")
                        return@setMethodCallHandler
                    }
                    val path = call.argument<String>("path")
                        ?: throw IllegalArgumentException("Missing downloaded APK path")
                    val file = File(path).canonicalFile
                    val updateRoot = File(cacheDir, "updates").canonicalFile
                    require(file.path.startsWith(updateRoot.path + File.separator)) {
                        "APK must be inside DIMI's update cache"
                    }
                    require(file.isFile && file.extension.equals("apk", ignoreCase = true)) {
                        "Downloaded APK is unavailable"
                    }
                    val apkUri = FileProvider.getUriForFile(
                        this,
                        "$packageName.fileprovider",
                        file,
                    )
                    val installIntent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(apkUri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(installIntent)
                    result.success("opened")
                } catch (error: Exception) {
                    result.error("apk_install_failed", error.message, null)
                }
            }

        // ── Alarm scheduler ───────────────────────────────────────────────
        // Flutter calls this to schedule / cancel full-screen notifications
        // through DimiAlarmScheduler instead of flutter_local_notifications'
        // broken full-screen intent path.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, alarmChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "schedule" -> {
                        val notifId         = call.argument<Int>("notifId") ?: 0
                        val triggerAtMillis = call.argument<Long>("triggerAtMillis") ?: 0L
                        val payload         = call.argument<String>("payload") ?: ""
                        val title           = call.argument<String>("title") ?: ""
                        val body            = call.argument<String>("body") ?: ""
                        val type            = call.argument<String>("type") ?: "reminder"
                        DimiAlarmScheduler.schedule(
                            context         = this,
                            triggerAtMillis = triggerAtMillis,
                            notifId         = notifId,
                            payload         = payload,
                            title           = title,
                            body            = body,
                            type            = type,
                        )
                        result.success(null)
                    }
                    "cancel" -> {
                        val notifId = call.argument<Int>("notifId") ?: 0
                        DimiAlarmScheduler.cancel(this, notifId)
                        result.success(null)
                    }
                    "cancelRetry" -> {
                        val notifId = call.argument<Int>("notifId") ?: 0
                        DimiNotificationHelper.cancelRetry(this, notifId)
                        result.success(null)
                    }
                    "cleanupStaleEntries" -> {
                        DimiAlarmScheduler.cleanupStaleEntries(this)
                        result.success(null)
                    }
                    "consumeDirectBootActions" -> {
                        result.success(DimiDirectBootActionStore.consume(this))
                    }
                    "showImmediate" -> {
                        // For testing or snooze re-fire
                        val notifId = call.argument<Int>("notifId") ?: 0
                        val payload = call.argument<String>("payload") ?: ""
                        val title   = call.argument<String>("title") ?: ""
                        val body    = call.argument<String>("body") ?: ""
                        val type    = call.argument<String>("type") ?: "reminder"
                        DimiNotificationHelper.showFullScreen(
                            context = this,
                            notifId = notifId,
                            payload = payload,
                            title   = title,
                            body    = body,
                            type    = type,
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.dimi.dimi_app/planner_share",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "shareText" -> {
                    val subject = call.argument<String>("subject") ?: "DIMI Planner"
                    val text = call.argument<String>("text") ?: ""
                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_SUBJECT, subject)
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                    startActivity(Intent.createChooser(sendIntent, "Share Planner"))
                    result.success(null)
                }
                "shareImage" -> {
                    try {
                        val path = call.argument<String>("path")
                            ?: throw IllegalArgumentException("Missing Planner image path")
                        val file = File(path).canonicalFile
                        val cacheRoot = cacheDir.canonicalFile
                        require(file.path.startsWith(cacheRoot.path + File.separator)) {
                            "Planner image must be inside the app cache"
                        }
                        require(file.isFile) { "Planner image was not created" }
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            file,
                        )
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "image/png"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            putExtra(
                                Intent.EXTRA_SUBJECT,
                                call.argument<String>("subject") ?: "DIMI Planner",
                            )
                            clipData = ClipData.newUri(contentResolver, "Planner image", uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(Intent.createChooser(sendIntent, "Share Planner"))
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("planner_share_failed", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun configureNotificationWindow(source: Intent?) {
        if (source?.action == NOTIFICATION_SELECT_ACTION) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    private fun isFullScreenNotificationLaunch(source: Intent?): Boolean {
        if (source == null) return false
        val action = source.action ?: return false
        if (action != NOTIFICATION_SELECT_ACTION) return false
        if (source.getStringExtra("actionId") in setOf(ACTION_MARK_DONE, ACTION_OPEN)) return false
        val payload = source.getStringExtra("payload") ?: return false
        val fullScreenTypes = listOf("planner", "reminder", "playlist", "watch")
        return fullScreenTypes.any { type ->
            payload.contains("\"type\":\"$type\"") ||
            payload.contains("\"type\": \"$type\"")
        }
    }

    private fun fallbackTapArguments(source: Intent) = mapOf(
        "payload" to source.getStringExtra("payload"),
        "notificationId" to source.getIntExtra("notificationId", 0),
    )

    private fun notificationActionArguments(source: Intent) = mapOf(
        "payload" to source.getStringExtra("payload"),
        "notificationId" to source.getIntExtra("notificationId", 0),
        "actionId" to source.getStringExtra("actionId"),
    )

    private companion object {
        const val NOTIFICATION_SELECT_ACTION = "SELECT_NOTIFICATION"
        const val FALLBACK_NOTIFICATION_TAP_ACTION = "DIMI_FALLBACK_NOTIFICATION_TAP"
        const val ACTION_MARK_DONE = "dimi_mark_done"
        const val ACTION_OPEN = "dimi_open"
    }
}
