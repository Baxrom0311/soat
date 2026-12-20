package uz.soat.reminder

import android.Manifest
import android.app.Activity
import android.app.RemoteInput
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.wear.compose.material.Chip
import androidx.wear.compose.material.ChipDefaults
import androidx.wear.compose.material.MaterialTheme
import androidx.wear.compose.material.Scaffold
import androidx.wear.compose.material.Text
import androidx.wear.compose.material.TimeText
import androidx.wear.input.RemoteInputIntentHelper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow

private const val REMOTE_INPUT_KEY = "nc_login_input"

class MainActivity : ComponentActivity() {

    private val requestNotificationPermission =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Token yo'q bo'lsa birinchi poll javobini kutmasdan kirish formasi
        // ko'rsatiladi (aks holda bir lahza bo'sh "Ulanmoqda..." ekrani chiqardi).
        if (AppPrefs.getToken(this) == null) {
            CallState.status.value = ConnectionStatus.UNAUTHORIZED
        }

        ContextCompat.startForegroundService(this, Intent(this, CallMonitorService::class.java))

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                requestNotificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }

        setContent {
            CallMonitorScreen()
        }
    }
}

private fun statusText(status: ConnectionStatus): String = when (status) {
    ConnectionStatus.CONNECTING -> "Ulanmoqda..."
    ConnectionStatus.CONNECTED -> "Ulandi"
    ConnectionStatus.DISCONNECTED -> "Aloqa yo'q"
    ConnectionStatus.UNAUTHORIZED -> "Token sozlanmagan"
    ConnectionStatus.OUTDATED -> "Yangilanish kerak"
}

private fun statusColor(status: ConnectionStatus): Color = when (status) {
    ConnectionStatus.CONNECTED -> NurseCallTokens.ColorDark.ok
    ConnectionStatus.CONNECTING -> NurseCallTokens.ColorDark.attn
    // Aloqa yo'qligi ko'zga tashlanishi kerak: ro'yxat eskirgan bo'lishi mumkin.
    ConnectionStatus.DISCONNECTED -> NurseCallTokens.ColorDark.attn
    else -> NurseCallTokens.ColorDark.borderField
}

private fun getAgeStep(createdAtIso: String, nowMs: Long = System.currentTimeMillis()): Int {
    val ms = nowMs - runCatching {
        java.time.Instant.parse(createdAtIso).toEpochMilli()
    }.getOrDefault(nowMs)
    val s = (ms / 1000).toInt().coerceAtLeast(0)
    return when {
        s < NurseCallTokens.Call.thresholdsSec[1] -> 1
        s < NurseCallTokens.Call.thresholdsSec[2] -> 2
        else -> 3
    }
}

// Xona raqami har doim "101" emas: haqiqiy klinikalarda u "306- xona", "314-xona "
// ko'rinishida yozilgan (to'qqiz belgigacha), va serverda uzunlik cheklovi yo'q.
// 48sp da bunday matn 1.2" ekranga sig'maydi -- ikki-uch qatorga bo'linib, markazga
// tekislangan ustunni cho'zadi va "Tasdiqlash" tugmasini ekrandan tashqariga suradi.
// Ya'ni hamshira chaqiruvni ko'radi, lekin qabul qila olmaydi. Shuning uchun o'lcham
// uzunlikka qarab tanlanadi va matn bir qatorda qoladi.
internal fun roomNumberFontSize(room: String) = when (room.trim().length) {
    in 0..4 -> NurseCallTokens.Size.watchCallRoomNumberMax
    in 5..6 -> 34.sp
    in 7..9 -> 26.sp
    else -> 20.sp
}

// Ko'p chaqiruvli ro'yxatda har bir chip "Xona <raqam>" deb yozilardi. Lekin
// ishlab turgan klinikalarda xonaning o'zi "314-xona" deb nomlangan, ya'ni
// hamshira ekranda "Xona 314-xona" degan takrorni ko'rardi (emulyatorda
// tasdiqlangan). Mantiq mobil ilovadagi roomLabel() bilan bir xil: nomda
// "xona" so'zi allaqachon bo'lsa, old qo'shimcha qo'shilmaydi.
internal fun roomChipLabel(roomNumber: String): String {
    val trimmed = roomNumber.trim()
    return if (trimmed.lowercase().contains("xona")) trimmed else "Xona $trimmed"
}

private fun billingText(notice: BillingNotice): String? = when {
    notice.blocked -> "Obuna muddati tugadi — boshqaruv to'xtatilgan. Chaqiruvlar ishlayapti."
    !notice.warn -> null
    notice.daysLeft == null -> "Obuna muddati tugayapti"
    notice.daysLeft <= 0 -> "Obuna muddati tugadi"
    else -> "Obuna ${notice.daysLeft} kundan keyin tugaydi"
}

@Composable
fun CallMonitorScreen() {
    val calls by CallState.activeCalls.collectAsState()
    val status by CallState.status.collectAsState()
    val billing by CallState.billingNotice.collectAsState()
    val context = LocalContext.current
    val flowNurseName by CallState.nurseName.collectAsState()
    val nurseName = flowNurseName ?: AppPrefs.getNurseName(context)
    val scope = rememberCoroutineScope()
    val scrollState = rememberScrollState()
    var ackError by remember { mutableStateOf<String?>(null) }
    var ackBusy by remember { mutableStateOf(false) }
    var nowMs by remember { mutableStateOf(System.currentTimeMillis()) }

    // Re-evaluate call urgency colors every 15s even when the call list hasn't changed.
    LaunchedEffect(calls.isNotEmpty()) {
        if (!calls.isNotEmpty()) return@LaunchedEffect
        nowMs = System.currentTimeMillis()
        while (true) {
            kotlinx.coroutines.delay(15_000L)
            nowMs = System.currentTimeMillis()
        }
    }

    // Ro'yxat o'zgarsa (chaqiruv yopildi yoki yangisi keldi) eski xato matni
    // endi shu ekranga tegishli emas.
    LaunchedEffect(calls) { ackError = null }

    // Qabul qilish. Avval xato jimgina yutilardi: tarmoq uzilgan, qavat
    // biriktirilmagan (403) yoki server xatosi — hammasi "hech narsa bo'lmadi"
    // bo'lib ko'rinardi va hamshira bosganini qabul qilingan deb o'ylashi mumkin edi.
    fun ack(call: Call) {
        if (ackBusy) return
        ackBusy = true
        ackError = null
        scope.launch(Dispatchers.IO) {
            val ex = runCatching { ApiClient.ackCall(context, call.callId) }.exceptionOrNull()
            val msg = when {
                ex == null -> null
                // 409/404: boshqa hamshira allaqachon qabul qilgan yoki chaqiruv
                // yopilgan — bu xato emas, ro'yxat yangilanishi kifoya.
                ex is HttpStatusException && (ex.code == 409 || ex.code == 404) -> null
                ex is HttpStatusException && ex.code == 403 -> "Bu qavat sizga biriktirilmagan"
                ex is UnauthorizedException -> "Qabul qilinmadi — qayta kiring"
                ex is HttpStatusException -> "Qabul qilinmadi (xato ${ex.code})"
                else -> "Qabul qilinmadi — aloqa yo'q"
            }
            // Natijani 5 soniyalik poll'ni kutmasdan ko'rsatish uchun.
            CallState.wakePoll()
            kotlinx.coroutines.withContext(Dispatchers.Main) {
                ackBusy = false
                ackError = msg
            }
        }
    }

    MaterialTheme {
        Scaffold(timeText = { TimeText() }) {
            // Kirish formasi FAQAT sessiya yo'q bo'lganda. Avval CONNECTED'dan
            // boshqa har qanday holat (bitta uzilgan so'rov ham) chaqiruvlar
            // ekranini kirish formasi bilan almashtirardi: xona raqami va
            // "Tasdiqlash" tugmasi yo'qolar, hamshira o'zini chiqarib yuborilgan
            // deb o'ylardi. Endi aloqa uzilganda oxirgi ma'lum chaqiruvlar
            // "Aloqa yo'q" belgisi bilan ekranda qoladi.
            if (status != ConnectionStatus.UNAUTHORIZED && status != ConnectionStatus.OUTDATED) {
                val pagerState = rememberPagerState(pageCount = { 2 })
                HorizontalPager(
                    state = pagerState,
                    modifier = Modifier.fillMaxSize()
                ) { page ->
                    if (page == 1) {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(Color.Black)
                                .padding(16.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text(
                                    text = "Rostdan ham chiqib ketmoqchimisiz?",
                                    style = MaterialTheme.typography.body2,
                                    color = NurseCallTokens.ColorDark.text1,
                                    textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                )
                                Spacer(modifier = Modifier.height(4.dp))
                                Chip(
                                    modifier = Modifier.fillMaxWidth(),
                                    onClick = {
                                        AppPrefs.setToken(context, null)
                                        CallState.status.value = ConnectionStatus.UNAUTHORIZED
                                        CallState.activeCalls.value = emptyList()
                                    },
                                    colors = ChipDefaults.chipColors(backgroundColor = NurseCallTokens.ColorDark.attn),
                                    label = {
                                        Text(
                                            text = "Ha, chiqish",
                                            fontWeight = FontWeight.Bold,
                                            color = Color.White,
                                            modifier = Modifier.fillMaxWidth(),
                                            textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                        )
                                    }
                                )
                                Chip(
                                    modifier = Modifier.fillMaxWidth(),
                                    onClick = {
                                        scope.launch { pagerState.animateScrollToPage(0) }
                                    },
                                    colors = ChipDefaults.chipColors(backgroundColor = NurseCallTokens.ColorDark.surface),
                                    label = {
                                        Text(
                                            text = "Ortga",
                                            color = NurseCallTokens.ColorDark.text1,
                                            modifier = Modifier.fillMaxWidth(),
                                            textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                        )
                                    }
                                )
                            }
                        }
                    } else {
                        if (calls.size == 1) {
                            val call = calls.first()
                            val step = getAgeStep(call.createdAt, nowMs)
                            val fill = NurseCallTokens.Call.fillsDark[step - 1]

                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .background(fill)
                                    .padding(12.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center
                                ) {
                                    if (status != ConnectionStatus.CONNECTED) {
                                        Text(
                                            text = statusText(status),
                                            color = Color.White,
                                            fontSize = 12.sp,
                                            fontWeight = FontWeight.Bold
                                        )
                                    }
                                    Text(
                                        text = "${call.floor}-qavat",
                                        color = Color.White,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Medium
                                    )
                                    Text(
                                        text = call.roomNumber.trim(),
                                        color = Color.White,
                                        fontSize = roomNumberFontSize(call.roomNumber),
                                        fontWeight = FontWeight.Bold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        textAlign = TextAlign.Center
                                    )
                                    Spacer(modifier = Modifier.height(6.dp))
                                    Chip(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .height(NurseCallTokens.Size.watchCallAckHeight),
                                        onClick = { ack(call) },
                                        colors = ChipDefaults.chipColors(
                                            backgroundColor = NurseCallTokens.Call.slabDark,
                                            contentColor = fill
                                        ),
                                        label = {
                                            Text(
                                                text = if (ackBusy) "..." else "Tasdiqlash",
                                                fontWeight = FontWeight.Bold,
                                                fontSize = 16.sp,
                                                color = fill,
                                                modifier = Modifier.fillMaxWidth()
                                            )
                                        }
                                    )
                                    ackError?.let { msg ->
                                        Text(
                                            text = msg,
                                            color = Color.White,
                                            fontSize = 11.sp,
                                            fontWeight = FontWeight.Bold,
                                            maxLines = 2,
                                            textAlign = TextAlign.Center
                                        )
                                    }
                                }
                            }
                        } else {
                            Column(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(scrollState)
                                    .padding(horizontal = 12.dp, vertical = 24.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Text(
                                    text = "NurseCall",
                                    maxLines = 1,
                                    style = MaterialTheme.typography.title3,
                                    color = NurseCallTokens.ColorDark.text1
                                )
                                Text(
                                    text = statusText(status),
                                    maxLines = 1,
                                    style = MaterialTheme.typography.caption2,
                                    color = statusColor(status)
                                )
                                // Kim kirgani. Umumiy palata soati smenadan
                                // smenaga o'tadi va chaqiruvni kim qabul
                                // qilgani shu nom bilan yoziladi — ya'ni "bu
                                // soat hozir kimniki" degan savolning javobi
                                // ekranda turishi kerak, qidirilmasligi emas.
                                nurseName?.let { who ->
                                    Text(
                                        text = who,
                                        maxLines = 1,
                                        style = MaterialTheme.typography.caption2,
                                        color = NurseCallTokens.ColorDark.text3
                                    )
                                }

                                ackError?.let { msg ->
                                    Text(
                                        text = msg,
                                        maxLines = 2,
                                        style = MaterialTheme.typography.caption2,
                                        color = NurseCallTokens.ColorDark.attn,
                                        textAlign = TextAlign.Center
                                    )
                                }

                                if (calls.isEmpty()) {
                                    // "Faol chaqiruvlar yo'q" faqat server buni
                                    // tasdiqlaganda. Ulanmagan/uzilgan holatda
                                    // bo'sh ro'yxat "chaqiruv yo'q" degani EMAS —
                                    // shunchaki bilmaymiz, va ekran aynan shuni aytishi kerak.
                                    if (status == ConnectionStatus.CONNECTED) {
                                        Text(
                                            text = "Faol chaqiruvlar yo'q",
                                            maxLines = 2,
                                            style = MaterialTheme.typography.body2,
                                            color = NurseCallTokens.ColorDark.text3
                                        )
                                    } else {
                                        Text(
                                            text = statusText(status),
                                            maxLines = 2,
                                            style = MaterialTheme.typography.body2,
                                            fontWeight = FontWeight.Bold,
                                            color = NurseCallTokens.ColorDark.attn,
                                            textAlign = TextAlign.Center
                                        )
                                    }
                                    billing?.let { notice ->
                                        billingText(notice)?.let { msg ->
                                            Text(
                                                text = msg,
                                                maxLines = 3,
                                                style = MaterialTheme.typography.caption2,
                                                color = NurseCallTokens.ColorDark.attn
                                            )
                                        }
                                    }
                                } else {
                                    calls.forEach { call ->
                                        val step = getAgeStep(call.createdAt, nowMs)
                                        val fill = NurseCallTokens.Call.fillsDark[step - 1]
                                        Chip(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .height(NurseCallTokens.Size.watchCallAckHeight),
                                            onClick = { ack(call) },
                                            colors = ChipDefaults.chipColors(
                                                backgroundColor = fill,
                                                contentColor = Color.White
                                            ),
                                            label = {
                                                Text(
                                                    text = roomChipLabel(call.roomNumber),
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                    fontWeight = FontWeight.Bold
                                                )
                                            },
                                            secondaryLabel = {
                                                Text(text = "${call.floor}-qavat", maxLines = 1)
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(scrollState)
                        .padding(horizontal = 12.dp, vertical = 24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Text(
                        text = "NurseCall",
                        maxLines = 1,
                        style = MaterialTheme.typography.title3,
                        color = NurseCallTokens.ColorDark.text1
                    )
                    Text(
                        text = statusText(status),
                        maxLines = 1,
                        style = MaterialTheme.typography.caption2,
                        color = statusColor(status)
                    )

                    when {
                        status == ConnectionStatus.OUTDATED -> Text(
                            text = "Ilova eskirgan. Telefondan yangilang.",
                            maxLines = 4,
                            style = MaterialTheme.typography.body2,
                            color = NurseCallTokens.ColorDark.text2
                        )
                        else -> LoginForm()
                    }
                }
            }
        }
    }
}

@Composable
private fun LoginForm() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val savedEmail = remember { AppPrefs.getLastEmail(context).orEmpty() }
    var email by remember { mutableStateOf(savedEmail) }
    var password by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun submit() {
        val cleanEmail = email.trim().lowercase(java.util.Locale.ROOT)
        val cleanPassword = password.trim()
        if (cleanEmail.isBlank() || cleanPassword.isBlank()) {
            error = "Email va parol kiriting"
            return
        }
        error = null
        busy = true
        scope.launch(Dispatchers.IO) {
            val res = runCatching {
                val token = ApiClient.login(context, cleanEmail, cleanPassword)
                AppPrefs.setLastEmail(context, cleanEmail)
                // Holat tokendan OLDIN: setToken poll siklini uyg'otadi va u
                // CONNECTED qo'yadi — keyin yozilgan CONNECTING uni bosib ketmasin.
                // Kirish formasi darhol yopiladi, natija bir zumda ko'rinadi.
                CallState.status.value = ConnectionStatus.CONNECTING
                AppPrefs.setToken(context, token)
            }
            kotlinx.coroutines.withContext(Dispatchers.Main) {
                busy = false
                if (res.isFailure) {
                    val ex = res.exceptionOrNull()
                    error = when (ex) {
                        is InvalidCredentialsException -> "Email yoki parol noto'g'ri"
                        else -> ex?.message ?: "Server bilan aloqa xato"
                    }
                }
            }
        }
    }

    Column(
        modifier = Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (savedEmail.isNotBlank()) {
            Text(
                text = "Oxirgi akkount saqlangan",
                style = MaterialTheme.typography.caption2,
                color = NurseCallTokens.ColorDark.ok
            )
        }

        // Email Field
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(40.dp)
                .background(NurseCallTokens.ColorDark.surface, shape = RoundedCornerShape(20.dp))
                .padding(horizontal = 14.dp, vertical = 10.dp),
            contentAlignment = Alignment.CenterStart
        ) {
            if (email.isEmpty()) {
                Text("Email", color = NurseCallTokens.ColorDark.text3, fontSize = 13.sp)
            }
            BasicTextField(
                value = email,
                onValueChange = { email = it },
                textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email),
                modifier = Modifier.fillMaxWidth()
            )
        }

        // Password Field
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(40.dp)
                .background(NurseCallTokens.ColorDark.surface, shape = RoundedCornerShape(20.dp))
                .padding(horizontal = 14.dp, vertical = 10.dp),
            contentAlignment = Alignment.CenterStart
        ) {
            if (password.isEmpty()) {
                Text("Parol", color = NurseCallTokens.ColorDark.text3, fontSize = 13.sp)
            }
            BasicTextField(
                value = password,
                onValueChange = { password = it },
                textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
                singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                modifier = Modifier.fillMaxWidth()
            )
        }

        Chip(
            modifier = Modifier.fillMaxWidth(),
            onClick = { submit() },
            enabled = !busy,
            colors = ChipDefaults.chipColors(backgroundColor = NurseCallTokens.ColorDark.accent),
            label = {
                Text(
                    text = if (busy) "..." else "Kirish",
                    maxLines = 1,
                    color = NurseCallTokens.ColorDark.accentInk,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.fillMaxWidth(),
                    textAlign = TextAlign.Center
                )
            }
        )
        error?.let {
            Text(text = it, color = NurseCallTokens.ColorDark.attn, style = MaterialTheme.typography.caption2)
        }
    }
}
