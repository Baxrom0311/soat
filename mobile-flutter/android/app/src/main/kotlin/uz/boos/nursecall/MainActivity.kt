package uz.boos.nursecall

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * A door to the settings Android will not let an app change for itself.
 *
 * Notification channel properties -- importance, sound, whether it overrides Do Not
 * Disturb -- are fixed when the channel is created and are the user's from then on.
 * An in-app toggle for them would be a lie: it would move and change nothing. So the
 * app reports what the system actually says and offers a route to where the controls
 * really live.
 */
class MainActivity : FlutterActivity() {
    private val channel = "uz.boos.nursecall/settings"
    private val wearChannel = "uz.boos.nursecall/wear"
    private val alarmChannel = "uz.boos.nursecall/alarm"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CallAlarmService.onRingingChanged = { syncLockScreen() }
        syncLockScreen()
    }

    override fun onResume() {
        super.onResume()
        syncLockScreen()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        syncLockScreen()
    }

    override fun onDestroy() {
        CallAlarmService.onRingingChanged = null
        super.onDestroy()
    }

    /**
     * Shows over the lock screen, and wakes it, only while a call is ringing.
     *
     * These used to be manifest attributes, which made them permanent: the whole
     * app -- history, clinic settings, sign-out -- was usable on a locked phone by
     * whoever picked it up. Answering a ringing call without unlocking is the one
     * thing that is worth that, so it is the only time it is allowed, and it is
     * taken away again as soon as nothing rings.
     *
     * "Ringing" is the alarm service sounding or about to, or an insistent call
     * notification on screen. The second is the push that arrived while the app
     * was closed: it is what launches this activity through its full-screen
     * intent, before the service has been started at all.
     */
    private fun syncLockScreen() {
        val on = CallAlarmService.isRinging || CallAlarmService.startPending || callAlertRinging()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (on) window.addFlags(flags) else window.clearFlags(flags)
        }
    }

    /** An insistent (sounding) notification on the call channel is showing. */
    private fun callAlertRinging(): Boolean = try {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            false
        } else {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.activeNotifications.any {
                it.notification.channelId == CallChannel.ID &&
                    (it.notification.flags and Notification.FLAG_INSISTENT) != 0
            }
        }
    } catch (_: Exception) {
        false
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CallChannel.ensure(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openChannelSettings" -> {
                        val id = call.argument<String>("channelId")
                        openNotificationSettings(id)
                        result.success(true)
                    }
                    "notificationState" -> result.success(notificationState())
                    "openSoundSettings" -> {
                        startActivity(Intent(Settings.ACTION_SOUND_SETTINGS))
                        result.success(true)
                    }
                    "openAppSettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.fromParts("package", packageName, null))
                        )
                        result.success(true)
                    }
                    // Who this build is and where it came from, for the update
                    // check. Read from the package manager rather than baked in
                    // at build time, so it cannot drift from what is installed.
                    "appInfo" -> {
                        val info = packageManager.getPackageInfo(packageName, 0)
                        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            info.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            info.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "versionCode" to code.toInt(),
                                "versionName" to (info.versionName ?: ""),
                            )
                        )
                    }
                    // Play's own in-app update API only works for a Play install,
                    // and a Play-distributed app may not install an APK of its own
                    // from anywhere else. So the update button has to lead to two
                    // different places, and this is how it knows which.
                    "installSource" -> {
                        val installer = try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                packageManager.getInstallSourceInfo(packageName).installingPackageName
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getInstallerPackageName(packageName)
                            }
                        } catch (_: Exception) {
                            null
                        }
                        result.success(if (installer == "com.android.vending") "play" else "other")
                    }
                    // Opening a page, never installing anything: a Play-distributed
                    // app that side-loads its own update is removed from the store.
                    "openUrl" -> {
                        val url = call.argument<String>("url").orEmpty()
                        if (url.isEmpty()) {
                            result.success(false)
                        } else {
                            try {
                                startActivity(
                                    Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                                result.success(true)
                            } catch (_: Exception) {
                                // No browser, or a URL nothing handles. The caller
                                // shows its own message; crashing here would take
                                // down the screen that was trying to help.
                                result.success(false)
                            }
                        }
                    }
                    "openFullScreenSettings" -> {
                        // Its own settings screen exists only from Android 14; on
                        // anything older the permission cannot be withheld, so the
                        // app's notification page is the honest place to land.
                        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                            Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT)
                                .setData(Uri.fromParts("package", packageName, null))
                        } else {
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        }
                        startActivity(intent)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // The alarm that rings while a call waits. Lives in CallAlarmService, not
        // here, so that leaving the app no longer silences it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, alarmChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startAlarm" -> {
                        val ids = call.argument<List<Number>>("callIds")?.map { it.toLong() } ?: emptyList()
                        val started = CallAlarmService.start(applicationContext, ids)
                        syncLockScreen()
                        result.success(started)
                    }
                    "stopAlarm" -> {
                        CallAlarmService.stop(applicationContext)
                        syncLockScreen()
                        result.success(true)
                    }
                    // A start that Android has accepted counts: asked in the gap
                    // before the service rings, "not playing" made the screen stop
                    // the feed just as the alarm it was listening for began.
                    "isAlarmPlaying" ->
                        result.success(CallAlarmService.isRinging || CallAlarmService.startPending)
                    // Called when a call notification has been taken down, so the
                    // activity stops showing over the lock screen at once rather
                    // than at its next resume.
                    "syncLockScreen" -> {
                        syncLockScreen()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // Separate channel from the settings one: this talks to another device
        // over Bluetooth and can block for seconds, while the settings calls are
        // local and instant. Keeping them apart stops a sleeping watch from
        // holding up a screen that is only asking about notifications.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, wearChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "connectedWatches" -> WearBridge.connectedWatches(this, result)
                    "sendToken" -> WearBridge.sendToken(
                        this,
                        call.argument<String>("token") ?: "",
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    /** Deep-links to the channel itself where possible; falls back to the app's
     *  notification screen on older releases and if the channel is not there yet. */
    private fun openNotificationSettings(channelId: String?) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val intent = if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            channelId != null &&
            manager.getNotificationChannel(channelId) != null
        ) {
            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                .putExtra(Settings.EXTRA_CHANNEL_ID, channelId)
        } else {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        }
        startActivity(intent)
    }

    /**
     * What the system will actually do with an alert, not what the app asked for.
     *
     * Three things can each silence a call on their own and none of them is visible
     * from inside the app without asking: notifications switched off for the app,
     * the channel muted or lowered after the fact, and -- the one that bites on a
     * ward phone -- Do Not Disturb, which silences even the alarm channel unless the
     * app has been allowed through.
     */
    private fun notificationState(): Map<String, Any> {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val state = mutableMapOf<String, Any>(
            "appEnabled" to manager.areNotificationsEnabled(),
            "channelExists" to false,
            "channelImportance" to -1,
            "dndActive" to false,
            "canBypassDnd" to true,
            "alarmVolume" to -1,
            "backgroundRestricted" to false,
            // Pre-34 the permission is granted at install and cannot be revoked.
            "fullScreenAllowed" to true,
        )
        // The stream a call actually plays on. At zero every other answer here
        // reads as fine and nothing can be heard.
        try {
            val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audio != null) state["alarmVolume"] = audio.getStreamVolume(AudioManager.STREAM_ALARM)
        } catch (_: Exception) {
        }
        // "Restricted" in the app's battery settings. Android then withholds the
        // high-priority push that is meant to wake the app. What a handset maker's
        // own battery manager does on top of this (autostart on MIUI, protected
        // apps on EMUI) is not readable from here.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                val activity = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                if (activity != null) state["backgroundRestricted"] = activity.isBackgroundRestricted
            } catch (_: Exception) {
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = manager.getNotificationChannel(CallChannel.ID)
            if (ch != null) {
                state["channelExists"] = true
                state["channelImportance"] = ch.importance
                state["canBypassDnd"] = ch.canBypassDnd()
            }
            state["dndActive"] =
                manager.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL
        }
        // The quietest failure of them all. From Android 14 the full-screen intent
        // is granted only to apps Google Play has accepted as alarm or call apps,
        // and the user can revoke it afterwards. When it is gone, nothing errors:
        // the call still makes a sound, but the locked screen no longer lights up
        // with the room number, so a phone in a pocket says nothing until it is
        // picked up and unlocked. Asking the system is the only way to know.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            state["fullScreenAllowed"] = manager.canUseFullScreenIntent()
        }
        return state
    }
}
