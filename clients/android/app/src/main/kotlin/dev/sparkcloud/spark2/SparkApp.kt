package dev.sparkcloud.spark2

import android.app.Application
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import dev.sparkcloud.spark2.core.HttpsTransport
import dev.sparkcloud.spark2.core.MobileSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

class SparkApp : Application() {
    /** Belongs to the process, so that turning the phone or closing the window does not end a pairing. */
    val session by lazy { MobileSession(KeystoreStore(this), HttpsTransport(), CoroutineScope(SupervisorJob() + Dispatchers.Main)) }
}

class MainActivity : ComponentActivity() {
    private val session get() = (application as SparkApp).session

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        session.restore()
        // An activity that comes back still carries the link of its first start.
        if (savedInstanceState == null) read(intent) else forgetLink()
        setContent { SparkTheme { RootScreen(session) } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        read(intent)
    }

    /** The link holds a one-time code. It is read once and never stored. */
    private fun read(intent: Intent) {
        val link = intent.data?.toString()
        if (link != null && intent.action == Intent.ACTION_VIEW && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            session.open(link)
        }
        forgetLink()
    }

    private fun forgetLink() { intent = Intent(this, MainActivity::class.java) }
}
