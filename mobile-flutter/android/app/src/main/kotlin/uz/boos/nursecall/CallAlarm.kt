package uz.boos.nursecall

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log

/**
 * The call channel, created natively so it exists -- with its sound -- before
 * Flutter, Firebase or the nurse's first push ever touch it.
 *
 * Its sound is the one sound setting in the app. The nurse changes it where
 * Android keeps it (Settings > Apps > NurseCall > Notifications > Bemor
 * chaqiruvlari > Sound), and both the push notifications and the alarm that
 * keeps ringing while a call waits play whatever is chosen there. A second,
 * in-app picker would only be a way for the two to disagree.
 */
object CallChannel {
    /**
     * v2 because channel settings are frozen at creation: the original
     * "nursecall_calls" channel was made with the system default sound, and the
     * only way to give existing installs the new default is a new id.
     * Must match callsChannelId in lib/push/push_service.dart.
     */
    const val ID = "nursecall_calls_v2"
    private const val LEGACY_ID = "nursecall_calls"

    fun defaultSound(context: Context): Uri =
        Uri.parse(
            "${ContentResolver.SCHEME_ANDROID_RESOURCE}://${context.packageName}/${R.raw.nursecall_chime}"
        )

    private val alarmAttributes: AudioAttributes =
        AudioAttributes.Builder()
            // The alarm stream is the one Android still plays on silent and
            // vibrate, which is where a ward phone spends its shift.
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()

    fun ensure(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(ID) == null) {
            val channel = NotificationChannel(ID, "Bemor chaqiruvlari", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Palatadan kelgan chaqiruvlar"
                setSound(defaultSound(context), alarmAttributes)
                enableVibration(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            manager.createNotificationChannel(channel)
        }
        manager.deleteNotificationChannel(LEGACY_ID)
    }

    /** What the nurse picked in system settings; the bundled chime until then. */
    fun sound(context: Context): Uri? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return defaultSound(context)
        val channel = context.getSystemService(NotificationManager::class.java).getNotificationChannel(ID)
            ?: return defaultSound(context)
        // null here means the nurse chose "None": respect it and only vibrate.
        return channel.sound
    }

    fun audioAttributes(): AudioAttributes = alarmAttributes
}

/**
 * Keeps ringing while a call waits, whether or not the app is on screen.
 *
 * It used to be a MediaPlayer owned by the activity, so leaving the app
 * silenced it the moment a nurse switched to anything else. A foreground
 * service outlives the activity and keeps the process -- and with it the
 * Dart feed that decides when the alarm should stop -- running.
 *
 * Started for a set of call ids. "Ovozni o'chirish" on its notification mutes
 * those ids; a call id that was not muted starts it again.
 */
class CallAlarmService : Service() {
    private var player: MediaPlayer? = null
    private var vibrating = false
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                startPendingAt = 0L
                val ids = intent.getLongArrayExtra(EXTRA_CALL_IDS)?.toSet() ?: emptySet()
                // Forget mutes for calls that are no longer waiting.
                muted.retainAll(ids)
                val ringing = ids - muted
                if (cancelledBeforeStart || ringing.isEmpty()) {
                    cancelledBeforeStart = false
                    // Must still enter the foreground once: startForegroundService()
                    // was called, and Android kills an app that never does.
                    startInForeground(0)
                    stopRinging()
                } else {
                    current = ringing
                    startInForeground(ringing.size)
                    startRinging()
                }
            }
            ACTION_MUTE -> {
                startPendingAt = 0L
                cancelledBeforeStart = false
                muted.addAll(current)
                cancelInsistentCallNotifications(applicationContext)
                stopRinging()
            }
            ACTION_STOP -> {
                startPendingAt = 0L
                cancelledBeforeStart = false
                cancelInsistentCallNotifications(applicationContext)
                stopRinging()
            }
            else -> {
                startPendingAt = 0L
                cancelledBeforeStart = false
                stopRinging()
            }
        }
        return START_NOT_STICKY
    }

    private fun startInForeground(count: Int) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            manager.getNotificationChannel(SERVICE_CHANNEL_ID) == null
        ) {
            // Silent on purpose: the sound comes from the player below, and this
            // notification exists only because a foreground service needs one.
            val channel = NotificationChannel(
                SERVICE_CHANNEL_ID, "Signal", NotificationManager.IMPORTANCE_LOW
            ).apply { setSound(null, null); enableVibration(false) }
            manager.createNotificationChannel(channel)
        }

        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val mute = PendingIntent.getService(
            this, 1,
            Intent(this, CallAlarmService::class.java).setAction(ACTION_MUTE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, SERVICE_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(if (count == 1) "Chaqiruv kutmoqda" else "$count ta chaqiruv kutmoqda")
            .setContentText("Qabul qilinmaguncha signal chalinadi")
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(muteAction(mute))
            .build()

        // FOREGROUND_SERVICE_TYPE_SPECIAL_USE only exists from API 34. Below that the
        // two-argument call takes whatever the manifest declares, which is the same
        // thing and cannot drift out of sync with it -- passing a type the manifest
        // does not list throws, and it would throw here on the one path that has to
        // work: a patient waiting for a nurse.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    @Suppress("DEPRECATION") // the Icon overload needs API 23; this one works everywhere
    private fun muteAction(intent: PendingIntent): Notification.Action =
        Notification.Action.Builder(0, "Ovozni o‘chirish", intent).build()

    private fun startRinging() {
        // CallAlarmService is now the single active alarm; clear any background
        // FLAG_INSISTENT call notification so two chimes never overlap and muting
        // this service actually silences the phone.
        cancelInsistentCallNotifications(applicationContext)
        if (player == null) {
            val uri = CallChannel.sound(this)
            if (uri != null) {
                releaseWakeLock()
                player = try {
                    MediaPlayer().apply {
                        setDataSource(applicationContext, uri)
                        setAudioAttributes(CallChannel.audioAttributes())
                        setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
                        isLooping = true
                        prepare()
                        start()
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Tanlangan ovoz ijro etilmadi, standart ovozga o‘tildi", e)
                    fallbackPlayer()
                }
            } else {
                // Vibration-only mode ("None" channel sound): no MediaPlayer holds a
                // wake lock, so keep the CPU awake for the vibration pattern.
                acquireWakeLock()
            }
        }
        if (!vibrating) {
            vibrator()?.let {
                val pattern = longArrayOf(0, 1000, 600, 1000, 600)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    it.vibrate(
                        VibrationEffect.createWaveform(pattern, 0),
                        VibrationAttributes.Builder().setUsage(VibrationAttributes.USAGE_ALARM).build(),
                    )
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    @Suppress("DEPRECATION")
                    it.vibrate(VibrationEffect.createWaveform(pattern, 0), CallChannel.audioAttributes())
                } else {
                    @Suppress("DEPRECATION")
                    it.vibrate(pattern, 0, CallChannel.audioAttributes())
                }
                vibrating = true
            }
        }
        isRinging = true
        onRingingChanged?.invoke()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$TAG:vibrate").apply {
            setReferenceCounted(false)
            acquire(10 * 60 * 1000L)
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    /** A sound picked in settings can be deleted later; the chime always exists. */
    private fun fallbackPlayer(): MediaPlayer? = try {
        MediaPlayer().apply {
            setDataSource(applicationContext, CallChannel.defaultSound(applicationContext))
            setAudioAttributes(CallChannel.audioAttributes())
            setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
            isLooping = true
            prepare()
            start()
        }
    } catch (e: Exception) {
        Log.e(TAG, "Signal ovozi ijro etilmadi", e)
        null
    }

    private fun stopRinging() {
        try {
            player?.let {
                if (it.isPlaying) it.stop()
                it.release()
            }
        } catch (_: Exception) {
        }
        player = null
        if (vibrating) vibrator()?.cancel()
        vibrating = false
        releaseWakeLock()
        isRinging = false
        current = emptySet()
        onRingingChanged?.invoke()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    override fun onDestroy() {
        player?.release()
        player = null
        if (vibrating) vibrator()?.cancel()
        releaseWakeLock()
        isRinging = false
        onRingingChanged?.invoke()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "CallAlarmService"
        private const val ACTION_START = "uz.boos.nursecall.alarm.START"
        private const val ACTION_STOP = "uz.boos.nursecall.alarm.STOP"
        private const val ACTION_MUTE = "uz.boos.nursecall.alarm.MUTE"
        private const val EXTRA_CALL_IDS = "callIds"
        /** Must match alarmServiceChannelId in lib/push/push_service.dart. */
        private const val SERVICE_CHANNEL_ID = "nursecall_alarm_service"
        /**
         * Negative on purpose. Call notifications are posted under the call's own
         * id, which is a positive database key; this one used to be 7301, an id a
         * real call would sooner or later have had, and the two would then have
         * replaced each other.
         */
        private const val NOTIFICATION_ID = -7301

        /** Call ids the nurse muted from the notification. Survives the service. */
        private val muted = mutableSetOf<Long>()
        private var current: Set<Long> = emptySet()

        @Volatile
        var isRinging = false
            private set

        /**
         * A start has been handed to Android and has not reached onStartCommand
         * yet. Without it, a stop arriving in that gap saw "not ringing" and was
         * dropped -- and the service then started ringing with nothing left that
         * believed it should be stopped.
         */
        @Volatile
        private var startPendingAt = 0L

        @Volatile
        private var cancelledBeforeStart = false

        private fun cancelInsistentCallNotifications(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            try {
                val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                for (n in manager.activeNotifications) {
                    if (n.notification.channelId == CallChannel.ID &&
                        (n.notification.flags and Notification.FLAG_INSISTENT) != 0
                    ) {
                        if (n.tag != null) manager.cancel(n.tag, n.id) else manager.cancel(n.id)
                    }
                }
            } catch (_: Exception) {
            }
        }

        /**
         * Bounded on purpose. If Android accepts a start and the service is then
         * never delivered it, "pending" must not stay true for the life of the
         * process: the activity shows over the lock screen for as long as this
         * says a call is about to ring.
         */
        private const val START_PENDING_MS = 10_000L

        val startPending: Boolean
            get() {
                val at = startPendingAt
                return at != 0L && SystemClock.elapsedRealtime() - at < START_PENDING_MS
            }

        /**
         * Told on the main thread whenever ringing starts or stops, including
         * from the notification's own mute button. The activity uses it to stop
         * showing over the lock screen the moment nothing is ringing.
         */
        var onRingingChanged: (() -> Unit)? = null

        /** Returns false when Android refuses (e.g. starting from the background). */
        fun start(context: Context, callIds: List<Long>): Boolean {
            val ids = callIds.toSet()
            muted.retainAll(ids)
            if (!isRinging && (ids - muted).isEmpty()) {
                return false
            }
            val intent = Intent(context, CallAlarmService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_CALL_IDS, callIds.toLongArray())
            return try {
                cancelledBeforeStart = false
                if (isRinging) {
                    // Already in the foreground: a plain start just updates it, and is
                    // allowed even while the app itself is in the background.
                    context.startService(intent)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                startPendingAt = SystemClock.elapsedRealtime()
                true
            } catch (e: Exception) {
                // ForegroundServiceStartNotAllowedException on Android 12+ when the
                // app is in the background. The push notification still rings.
                Log.w(TAG, "Signal xizmati ishga tushmadi", e)
                false
            }
        }

        fun stop(context: Context) {
            cancelInsistentCallNotifications(context)
            if (!isRinging && !startPending) return
            cancelledBeforeStart = true
            try {
                context.startService(Intent(context, CallAlarmService::class.java).setAction(ACTION_STOP))
            } catch (e: Exception) {
                // If startPending is true while backgrounded, Android forbids startService();
                // cancelledBeforeStart ensures onStartCommand(ACTION_START) stops immediately.
                Log.w(TAG, "Signal xizmati to‘xtatilmadi", e)
            }
        }
    }
}
