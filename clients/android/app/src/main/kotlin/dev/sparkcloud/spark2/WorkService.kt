package dev.sparkcloud.spark2

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.MobileSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Keeps Spark awake while a summary is being written or a question answered, also when the person has turned to another app. The work itself belongs to [Episodes]. */
class WorkService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val episodes get() = (application as SparkApp).session.episodes
    private val lock by lazy { getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "spark:work").apply { setReferenceCounted(false) } }
    private var following = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(CHANNEL, "整理节目和文章", NotificationManager.IMPORTANCE_LOW))
        // The system wants this in every case, also when the work is over by now.
        try {
            ServiceCompat.startForeground(this, 1, notification(episodes?.state?.value), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } catch (_: IllegalStateException) {
            // The time that the system allows for a day is used up. The work goes on while Spark is open.
            stopSelf()
            return START_NOT_STICKY
        }
        if (!following) {
            following = true
            scope.launch {
                episodes?.state?.map { it.copy(offers = emptyMap()) }?.distinctUntilChanged()?.collectLatest { state ->
                    if (!state.isAwaited) {
                        // Often the next one follows at once.
                        delay(1_000)
                        stopSelf()
                    } else {
                        lock.acquire(LONGEST)
                        getSystemService(NotificationManager::class.java).notify(1, notification(state))
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun notification(state: Episodes.State?): Notification = NotificationCompat.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.spark_mark).setContentTitle(state?.running?.words ?: if ((state?.asking ?: 0) > 0) "正在回答你的问题" else "正在整理").setContentText(state?.running?.title).setOngoing(true).setOnlyAlertOnce(true).setSilent(true)
        .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, SparkActivity::class.java), PendingIntent.FLAG_IMMUTABLE)).build()

    /** The system gives such work six hours a day. The rest waits until Spark is opened again. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        episodes?.pause()
        stopSelf()
    }

    override fun onDestroy() {
        scope.cancel()
        if (lock.isHeld) lock.release()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "work"
        /** Milliseconds. No single question or audio file takes that long. */
        private const val LONGEST = 3 * 3600_000L

        /** Also when the person comes back to work that began, or lost its service, in the background. */
        fun start(app: SparkApp) {
            if (app.session.episodes?.state?.value?.isAwaited != true) return
            try { ContextCompat.startForegroundService(app, Intent(app, WorkService::class.java)) } catch (_: IllegalStateException) {}
        }

        /** Starts the service with every piece of work that begins while Spark is in front. */
        fun follow(app: SparkApp, session: MobileSession) {
            val episodes = session.episodes ?: return
            app.scope.launch {
                episodes.state.map { it.isAwaited }.distinctUntilChanged().collect { works ->
                    // Not allowed from the background. What is under way then goes on as long as the system lets it.
                    if (works) start(app)
                }
            }
        }
    }
}
