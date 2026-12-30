package dev.sparkcloud.spark2

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import java.time.ZonedDateTime
import dev.sparkcloud.spark2.core.afterQuiet

/** A private, local prompt to open Spark. Never opens the library or schedules a network check. */
class TrackingAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> schedule(context, reset = true)
            ACTION -> deliver(context, intent.getLongExtra(NEXT, 0), ZonedDateTime.now())
        }
    }

    internal fun deliver(context: Context, expected: Long, now: ZonedDateTime) {
        val prefs = context.getSharedPreferences(STORE, Context.MODE_PRIVATE)
        val due = prefs.getLong(NEXT, 0)
        if (due <= 0 || expected != due || now.toEpochSecond() < due) return
        val tracking = Tracking(prefs)
        if (!tracking.flag(ENABLED) || tracking.plan.frequency == "手动" || !allowed(context)) {
            schedule(context, now)
            return
        }
        if (tracking.quiet(now.toLocalTime())) {
            schedule(context, now, afterQuiet(now, tracking.start, tracking.end))
            return
        }
        schedule(context, now)
        if (now.toEpochSecond() - due >= 12 * 3600) return
        val manager = context.getSystemService(NotificationManager::class.java)
        val open = PendingIntent.getActivity(context, ID, Intent(context, SparkActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE)
        val notice = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.spark_mark).setContentTitle("Spark · 关注提醒")
            .setContentText("打开今天，查看关注事项。").setContentIntent(open)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setAutoCancel(true).build()
        try { manager.notify(ID, notice) } catch (_: SecurityException) { manager.cancel(ID) }
    }

    companion object {
        const val ENABLED = "systemReminders"
        const val STORE = "brain.follow"
        private const val NEXT = "nextReminder"
        private const val ID = 4217
        private const val ACTION = "dev.sparkcloud.spark2.FOLLOW_REMINDER"
        private const val CHANNEL = "spark_follow"

        fun allowed(context: Context): Boolean {
            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED) return false
            val notifications = context.getSystemService(NotificationManager::class.java)
            return notifications.areNotificationsEnabled() &&
                notifications.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
        }

        fun schedule(context: Context, now: ZonedDateTime = ZonedDateTime.now(), deferred: ZonedDateTime? = null, reset: Boolean = false): Boolean {
            val prefs = context.getSharedPreferences(STORE, Context.MODE_PRIVATE)
            val tracking = Tracking(prefs)
            val enabled = tracking.flag(ENABLED)
            if (!enabled && !prefs.contains(NEXT)) return true
            val manager = context.getSystemService(NotificationManager::class.java)
            val alarms = context.getSystemService(AlarmManager::class.java)
            val next = if (enabled && allowed(context)) {
                val later = deferred?.toEpochSecond() ?: if (reset) 0L else prefs.getLong("deferredUntil", 0)
                val scheduled = tracking.nextReminder(now)?.toEpochSecond()
                if (scheduled != null && later > now.toEpochSecond()) minOf(scheduled, later) else scheduled
            } else null
            val alarm = PendingIntent.getBroadcast(context, ID,
                Intent(context, TrackingAlarm::class.java).setAction(ACTION).putExtra(NEXT, next ?: 0L),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            if (next == null) {
                alarms.cancel(alarm)
                manager.cancel(ID)
                prefs.edit().remove(NEXT).remove("deferredUntil").apply()
                return !enabled || tracking.plan.frequency == "手动"
            }
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "关注提醒", NotificationManager.IMPORTANCE_DEFAULT))
            return try {
                alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next * 1000, alarm)
                prefs.edit().putLong(NEXT, next).apply {
                    if (deferred != null) putLong("deferredUntil", next)
                    else if (reset || prefs.getLong("deferredUntil", 0) <= now.toEpochSecond()) remove("deferredUntil")
                }.apply()
                true
            } catch (_: SecurityException) {
                prefs.edit().remove(NEXT).remove("deferredUntil").apply()
                false
            }
        }
    }
}
