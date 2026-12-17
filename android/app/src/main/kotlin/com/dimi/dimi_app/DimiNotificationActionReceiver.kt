package com.dimi.dimi_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.UserManager
import androidx.core.app.NotificationManagerCompat
import org.json.JSONObject

/** Schedules Snooze natively, then persists it through Flutter's headless action handler. */
class DimiNotificationActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_SNOOZE) return
        val notificationId = intent.getIntExtra(EXTRA_NOTIFICATION_ID, 0)
        val payload = intent.getStringExtra(EXTRA_PAYLOAD).orEmpty()
        if (notificationId == 0 || payload.isBlank()) return

        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val body = intent.getStringExtra(EXTRA_BODY).orEmpty()
        val type = intent.getStringExtra(EXTRA_TYPE) ?: "reminder"
        val snoozeAt = System.currentTimeMillis() + SNOOZE_MILLIS
        val snoozedPayload = try {
            JSONObject(payload)
                .put("time_millis", snoozeAt)
                .put("snoozed", true)
                .toString()
        } catch (_: Exception) {
            payload
        }

        NotificationManagerCompat.from(context).cancel(notificationId)
        DimiAlarmScheduler.cancel(context, notificationId)
        DimiAlarmScheduler.schedule(
            context = context,
            triggerAtMillis = snoozeAt,
            notifId = notificationId,
            payload = snoozedPayload,
            title = title,
            body = body,
            type = type,
        )

        val unlocked = Build.VERSION.SDK_INT < Build.VERSION_CODES.N ||
            (context.getSystemService(Context.USER_SERVICE) as UserManager).isUserUnlocked
        if (!unlocked) {
            DimiDirectBootActionStore.enqueue(
                context,
                notificationId,
                ACTION_SNOOZE,
                snoozedPayload,
            )
            return
        }

        // This starts only the plugin's headless Flutter engine. It applies
        // the snooze to Drift without bringing DIMI's UI to the foreground.
        val backgroundAction = Intent(
            context,
            com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver::class.java,
        ).apply {
            action = com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver.ACTION_TAPPED
            data = intent.data
            putExtra("notificationId", notificationId)
            putExtra("actionId", ACTION_SNOOZE)
            putExtra("cancelNotification", true)
            putExtra("payload", payload)
        }
        context.sendBroadcast(backgroundAction)
    }

    companion object {
        const val ACTION_SNOOZE = "dimi_snooze"
        private const val EXTRA_NOTIFICATION_ID = "notificationId"
        private const val EXTRA_PAYLOAD = "payload"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_BODY = "body"
        private const val EXTRA_TYPE = "type"
        private const val SNOOZE_MILLIS = 5 * 60 * 1000L
    }
}
