package uz.soat.reminder

import android.content.Intent
import androidx.core.content.ContextCompat
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.WearableListenerService
import java.nio.charset.StandardCharsets

private const val TOKEN_PATH = "/soat/auth_token"

// Telefon ilovasida hamshira login qilganda, JWT shu yo'l orqali soatga
// yuboriladi — soatning o'zida parol kiritish kerak bo'lmaydi. Bo'sh
// payload chiqish (logout) belgisi: token tozalanadi, keyingi poll
// UNAUTHORIZED holatiga qaytadi.
class TokenSyncService : WearableListenerService() {
    override fun onMessageReceived(event: MessageEvent) {
        if (event.path != TOKEN_PATH) return
        val token = String(event.data, StandardCharsets.UTF_8)
        AppPrefs.setToken(applicationContext, token.ifEmpty { null })
        if (token.isNotEmpty()) {
            try {
                ContextCompat.startForegroundService(
                    applicationContext,
                    Intent(applicationContext, CallMonitorService::class.java)
                )
            } catch (_: Exception) {
                // Android 12+ background FGS restrictions may refuse start; MainActivity starts it on open.
            }
        }
    }
}
