package uz.soat.reminder

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // MY_PACKAGE_REPLACED: ilova yangilanganda (adb install -r) tizim
        // jarayonni o'ldiradi va START_STICKY service'ni QAYTA ishga tushirmaydi.
        // Busiz yangilangan soat kimdir ilovani ochmaguncha yoki soat qayta
        // yuklanmaguncha jim turardi — hamshira esa buni bilmasdi.
        if (intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            try {
                ContextCompat.startForegroundService(context, Intent(context, CallMonitorService::class.java))
            } catch (_: Exception) {
                // Tizim fon rejimidan boshlashga ruxsat bermasa (kelajakdagi
                // Android cheklovlari) qulab tushmaymiz — ilova ochilganda
                // MainActivity service'ni baribir ishga tushiradi.
            }
        }
    }
}
