package uz.soat.reminder

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.media.AudioAttributes
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

class CallMonitorService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var pollJob: Job? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val alreadyAlerted = mutableSetOf<Int>()
    private var lastStatusText: String? = null

    // Muammo (aloqa yo'q / sessiya rad etilgan) bildirishnomasi holati.
    // Faqat poll sikli o'qiydi va yozadi.
    private var problemShown = false
    private var problemKind: String? = null
    private var lastProblemBuzzAt: Long? = null
    private var networkCallbackRegistered = false

    // Tarmoq qaytishi bilan darhol so'raladi. Busiz Wi-Fi tiklangandan keyin ham
    // sikl xato-kutishining (30 soniyagacha) tugashini kutardi.
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            CallState.wakePoll()
        }
    }

    companion object {
        private const val STATUS_CHANNEL = "monitor_status"
        // "_v2": kanal sozlamalari (DND'dan o'tish) yaratilgandan keyin ilova
        // tomonidan o'zgartirib bo'lmaydi, shuning uchun yangi ID; eskisi o'chiriladi.
        private const val ALERT_CHANNEL = "call_alert_v2"
        private const val LEGACY_ALERT_CHANNEL = "call_alert"
        private const val PROBLEM_CHANNEL = "monitor_problem"
        private const val STATUS_NOTIFICATION_ID = 1
        private const val PROBLEM_NOTIFICATION_ID = 2

        private const val STATUS_OK = "Kuzatilmoqda..."
        private const val STATUS_NO_CONNECTION = "Aloqa yo'q — chaqiruvlar kelmayapti"
        private const val STATUS_SESSION_ENDED = "Qayta kirish kerak"
        private const val STATUS_SIGNED_OUT = "Kirilmagan"

        // Chaqiruv bildirishnomalari uchun ID siljitiladi: call_id == 1 bo'lsa,
        // STATUS_NOTIFICATION_ID (1) bilan to'qnashib, foreground-status
        // bildirishnomasining o'rnini bosib qo'yar edi.
        private const val ALERT_NOTIFICATION_OFFSET = 1000

        // Obuna holati eng ko'pi bilan kunda bir marta o'zgaradi (days_left butun
        // kunlarda), shuning uchun uni har 5 sekundda so'rash ma'nosiz tarmoq/batareya
        // sarfi bo'lardi. 720 * 5s ≈ 1 soat: kun ichida o'zgarish ~1 soat kechikish
        // bilan ko'rinadi, oradagi vaqtda oxirgi ma'lum qiymat ko'rsatilib turadi.
        private const val BILLING_POLL_EVERY_N = 720
    }

    override fun onCreate() {
        super.onCreate()
        createChannels()
        lastStatusText = STATUS_OK
        startForeground(STATUS_NOTIFICATION_ID, buildStatusNotification(STATUS_OK))

        // Foreground service o'z-o'zidan CPU uyqusidan himoya qilmaydi: wake lock
        // bo'lmasa doze rejimida poll sikli to'xtab, chaqiruvlar jim qolib ketadi.
        val pm = getSystemService(PowerManager::class.java)
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "soat:call_monitor").apply {
            setReferenceCounted(false)
            acquire()
        }

        try {
            getSystemService(ConnectivityManager::class.java)?.registerDefaultNetworkCallback(networkCallback)
            networkCallbackRegistered = true
        } catch (_: Exception) {
            // Ro'yxatdan o'tmasa ham poll sikli odatdagi kutish bilan ishlayveradi.
        }

        pollJob = scope.launch { pollLoop() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        // scope.cancel() (not just pollJob.cancel()) so `while (scope.isActive)` in
        // pollLoop is actually meaningful, and any future coroutine launched on `scope`
        // is guaranteed to be torn down here too.
        scope.cancel()
        if (networkCallbackRegistered) {
            try {
                getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(networkCallback)
            } catch (_: Exception) {
            }
            networkCallbackRegistered = false
        }
        // Service to'xtasa "aloqa yo'q" bildirishnomasi yetim bo'lib qolmasin:
        // u ongoing, uni endi hech kim olib tashlamaydi.
        clearProblem()
        wakeLock?.release()
        wakeLock = null
        super.onDestroy()
    }

    /** Tears down the foreground service + wake lock immediately instead of leaving
     * them dangling after the poll loop exits (OUTDATED, or any other early return). */
    private fun shutDown() {
        clearProblem()
        wakeLock?.release()
        wakeLock = null
        stopSelf()
    }

    private suspend fun pollLoop() {
        // Har ishga tushishda bir marta: bu build serverning minimal talabidan
        // eski bo'lsa, poll sikliga umuman kirmay bloklanadi — eski build API'ni
        // buzadigan o'zgarish bilan jim yiqilib qolmasligi uchun. Tekshirib
        // bo'lmasa (masalan tarmoq yo'q) ilova odatdagidek davom etadi.
        try {
            if (BuildConfig.VERSION_CODE < ApiClient.fetchMinWatchVersion(applicationContext)) {
                CallState.status.value = ConnectionStatus.OUTDATED
                shutDown()
                return
            }
        } catch (_: Exception) {
            // e'tiborsiz qoldiriladi — odatdagi poll sikli davom etadi
        }

        // Service qayta ishga tushganda (reboot, crash, START_STICKY restart)
        // allaqachon faol turgan chaqiruvlar uchun bildirishnoma "bo'roni"
        // bo'lmasligi uchun birinchi muvaffaqiyatli poll jim o'tkaziladi —
        // ular baribir ekran ro'yxatida ko'rinadi.
        var firstPollDone = false
        var loopCount = 0L
        var failures = 0
        var successes = 0

        while (scope.isActive) {
            // Birinchi aylanishda va keyin har ~1 soatda. fetchBillingNotice hech qachon
            // tashlamaydi, shuning uchun chaqiruv logikasidan oldin turishi xavfsiz;
            // muvaffaqiyatsiz bo'lsa oxirgi ma'lum qiymat saqlanib qoladi.
            if (loopCount % BILLING_POLL_EVERY_N == 0L) {
                ApiClient.fetchBillingNotice(applicationContext)?.let {
                    CallState.billingNotice.value = it
                }
            }
            loopCount++

            var unauthorized = false
            // Token bor-yo'qligi so'rovdan OLDIN o'qiladi: "token bor edi, server
            // rad etdi" (hamshira bilmaydi — ogohlantirish kerak) bilan "hamshira
            // o'zi chiqdi" (ogohlantirish shart emas) shu bilan ajratiladi.
            val requestToken = AppPrefs.getToken(applicationContext)
            val hadToken = requestToken != null
            try {
                val calls = ApiClient.fetchActiveCalls(applicationContext)
                // If the nurse signed out or swapped accounts via Bluetooth while the
                // HTTP call was in flight, never apply the previous session's response.
                val currentToken = AppPrefs.getToken(applicationContext)
                if (currentToken != requestToken) {
                    cancelAlerts(alreadyAlerted.toSet())
                    alreadyAlerted.clear()
                    if (currentToken == null) {
                        CallState.status.value = ConnectionStatus.UNAUTHORIZED
                        CallState.activeCalls.value = emptyList()
                    } else {
                        firstPollDone = false
                        continue
                    }
                } else {
                    CallState.activeCalls.value = calls
                    CallState.status.value = ConnectionStatus.CONNECTED

                val activeIds = calls.map { it.callId }.toSet()
                if (firstPollDone) {
                    // Mark alerted only AFTER notifyNewCall succeeds: if it throws, the
                    // call ID must stay out of alreadyAlerted so the next poll retries
                    // it, instead of the call being silently dropped for its lifetime.
                    calls.filter { it.callId !in alreadyAlerted }.forEach { call ->
                        try {
                            notifyNewCall(call)
                            alreadyAlerted.add(call.callId)
                        } catch (_: Exception) {
                        }
                    }
                    // Tasdiqlanmagan chaqiruv bo'lsa, har pollda qayta tebranadi —
                    // bitta qisqa buzz hamshira e'tiborsiz qolib ketishi mumkin.
                    if (calls.isNotEmpty()) vibrate()
                } else {
                    alreadyAlerted.addAll(activeIds)
                    firstPollDone = true
                }
                // Boshqa hamshira qabul qilgan chaqiruv bilakda qolib ketmasin:
                // eskirgan bildirishnoma keyingi yangisi bilan adashtiriladi.
                cancelAlerts(PollPolicy.closedCalls(alreadyAlerted, activeIds))
                // Yopilgan chaqiruvlar ID'larini to'plamdan chiqarib turamiz,
                // aks holda to'plam cheksiz o'sib boradi.
                alreadyAlerted.retainAll(activeIds)
                failures = 0
                successes++
                // Gisterezis: bitta tasodifiy muvaffaqiyat ogohlantirishni
                // olib tashlamaydi (tebranib turgan Wi-Fi da u yo'qolib-paydo
                // bo'lib turardi). Hech narsa ko'rsatilmagan bo'lsa darhol OK.
                    if (!problemShown || PollPolicy.shouldClearProblem(successes)) {
                        clearProblem()
                        setStatusText(STATUS_OK)
                    }
                }
            } catch (e: UnauthorizedException) {
                unauthorized = true
                failures = 0
                // Gisterezis tarmoq tebranishi uchun. Qayta kirgandan keyingi
                // BIRINCHI muvaffaqiyatli so'rov "sessiya tugadi" ni darhol yopsin.
                successes = PollPolicy.SUCCESSES_TO_CLEAR_PROBLEM - 1
                CallState.status.value = ConnectionStatus.UNAUTHORIZED
                CallState.activeCalls.value = emptyList()
                // Sessiya tugadi: uning chaqiruvlari endi bu soatga tegishli emas.
                cancelAlerts(alreadyAlerted.toSet())
                alreadyAlerted.clear()
                if (hadToken) {
                    // Server tokenni rad etdi (muddati o'tgan, parol almashgan,
                    // hisob o'chirilgan). Bilakdagi soat tashqaridan avvalgidek
                    // ko'rinadi — aytilmasa hamshira o'zini himoyalangan deb
                    // o'ylaydi, chaqiruvlar esa kelmaydi.
                    setStatusText(STATUS_SESSION_ENDED)
                    notifyProblem("Sessiya tugadi", "Qayta kiring — chaqiruvlar kelmayapti")
                } else {
                    // Hamshira o'zi chiqqan: ogohlantirish shart emas.
                    clearProblem()
                    setStatusText(STATUS_SIGNED_OUT)
                }
            } catch (e: Exception) {
                failures++
                successes = 0
                CallState.status.value = ConnectionStatus.DISCONNECTED
                if (PollPolicy.connectionProblem(failures)) {
                    setStatusText(STATUS_NO_CONNECTION)
                    notifyProblem("Aloqa yo'q", "Chaqiruvlar kelmayapti — Wi-Fi ni tekshiring")
                }
            }
            // Oddiy delay emas: token kelsa, tarmoq qaytsa yoki chaqiruv qabul
            // qilinsa (CallState.wakePoll) kutish darhol uziladi.
            withTimeoutOrNull(PollPolicy.nextDelayMs(failures, unauthorized)) {
                CallState.pollWake.receive()
            }
        }
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(STATUS_CHANNEL, "Monitor holati", NotificationManager.IMPORTANCE_LOW)
        )
        // setBypassDnd: "Bezovta qilinmasin" / uyqu rejimida ham o'tsin degan
        // SO'ROV. Tizim buni faqat ilovaga bildirishnoma siyosatiga ruxsat
        // berilgan bo'lsa bajaradi; berilmagan bo'lsa jimgina e'tiborsiz
        // qoldiradi (qulamaydi).
        //
        // enableVibration(false): tebranishni kanal EMAS, vibrate() beradi —
        // alarm sifatida (DND/uyqu rejimidan o'tadi) va bitta joydan. Ikkalasi
        // yoqiq bo'lsa har ogohlantirishda bilak ikki marta, ustma-ust tebranardi.
        manager.createNotificationChannel(
            NotificationChannel(ALERT_CHANNEL, "Yangi chaqiruvlar", NotificationManager.IMPORTANCE_HIGH).apply {
                enableVibration(false)
                setBypassDnd(true)
            }
        )
        manager.createNotificationChannel(
            NotificationChannel(PROBLEM_CHANNEL, "Aloqa muammolari", NotificationManager.IMPORTANCE_HIGH).apply {
                enableVibration(false)
                setBypassDnd(true)
            }
        )
        manager.deleteNotificationChannel(LEGACY_ALERT_CHANNEL)
    }

    /** Doimiy (foreground) bildirishnoma matni — faqat o'zgarganda yangilanadi. */
    private fun setStatusText(text: String) {
        if (text == lastStatusText) return
        lastStatusText = text
        try {
            getSystemService(NotificationManager::class.java)
                .notify(STATUS_NOTIFICATION_ID, buildStatusNotification(text))
        } catch (_: Exception) {
        }
    }

    /**
     * Kuzatuv ishlamay qolganini hamshiraga aytadi: baland muhimlikdagi
     * bildirishnoma + tebranish. Avval bu holat faqat ilova ekranida ko'rinardi,
     * ya'ni ilova ochiq bo'lmasa hech kim bilmasdi.
     *
     * Muammo davom etayotgan har pollda chaqiriladi: bildirishnoma bir marta
     * qo'yiladi, tebranish esa darhol va keyin har PROBLEM_REBUZZ_MS da
     * takrorlanadi (undan tez-tez emas — uzilib-ulanayotgan tarmoqda ham).
     */
    private fun notifyProblem(title: String, text: String) {
        val now = SystemClock.elapsedRealtime()
        val buzz = PollPolicy.shouldBuzzProblem(lastProblemBuzzAt?.let { now - it })
        if (problemShown && !buzz && problemKind == title) return
        try {
            val contentIntent = PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val notification = NotificationCompat.Builder(this, PROBLEM_CHANNEL)
                .setSmallIcon(R.drawable.ic_notify_system)
                .setContentTitle(title)
                .setContentText(text)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_ERROR)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(contentIntent)
                .build()
            getSystemService(NotificationManager::class.java).notify(PROBLEM_NOTIFICATION_ID, notification)
            problemShown = true
            problemKind = title
            if (buzz) {
                lastProblemBuzzAt = now
                vibrate()
            }
        } catch (_: Exception) {
        }
    }

    private fun clearProblem() {
        // lastProblemBuzzAt ataylab saqlanadi: muammo tez qaytsa ham
        // PROBLEM_REBUZZ_MS dan tez-tez tebranmaydi.
        problemShown = false
        problemKind = null
        try {
            getSystemService(NotificationManager::class.java).cancel(PROBLEM_NOTIFICATION_ID)
        } catch (_: Exception) {
        }
    }

    private fun buildStatusNotification(text: String): android.app.Notification {
        return NotificationCompat.Builder(this, STATUS_CHANNEL)
            .setSmallIcon(R.drawable.ic_notify_system)
            .setContentTitle("NurseCall")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .build()
    }

    private fun notifyNewCall(call: Call) {
        val manager = getSystemService(NotificationManager::class.java)

        val contentIntent = PendingIntent.getActivity(
            this,
            call.callId,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification = NotificationCompat.Builder(this, ALERT_CHANNEL)
            .setSmallIcon(R.drawable.ic_notify_call)
            .setContentTitle("Xona ${call.roomNumber} chaqirmoqda")
            .setContentText("${call.floor}-qavat")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setAutoCancel(true)
            .setContentIntent(contentIntent)
            .build()

        manager.notify(ALERT_NOTIFICATION_OFFSET + call.callId, notification)
    }

    private fun cancelAlerts(callIds: Set<Int>) {
        if (callIds.isEmpty()) return
        val manager = getSystemService(NotificationManager::class.java)
        callIds.forEach { manager.cancel(ALERT_NOTIFICATION_OFFSET + it) }
    }

    private fun vibrate() {
        val pattern = longArrayOf(0, 500, 200, 500, 200, 500)
        val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = getSystemService(VibratorManager::class.java)
            vm?.defaultVibrator
        } else {
            getSystemService(VIBRATOR_SERVICE) as? Vibrator
        }
        if (vibrator == null || !vibrator.hasVibrator()) return
        val effect = VibrationEffect.createWaveform(pattern, -1)
        // ALARM sifatida: belgilanmagan (USAGE_UNKNOWN) tebranishni tizim
        // "Bezovta qilinmasin", uyqu va teatr rejimlarida o'chirib qo'yadi —
        // aynan tungi smenada. Alarm tebranishi bu rejimlarda ham o'tadi
        // (foydalanuvchi alarmlarni ham alohida o'chirmagan bo'lsa).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            vibrator.vibrate(
                effect,
                VibrationAttributes.Builder().setUsage(VibrationAttributes.USAGE_ALARM).build()
            )
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(
                effect,
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
        }
    }
}
