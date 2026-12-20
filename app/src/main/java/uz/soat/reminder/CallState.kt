package uz.soat.reminder

import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow

enum class ConnectionStatus { CONNECTING, CONNECTED, DISCONNECTED, UNAUTHORIZED, OUTDATED }

object CallState {
    val activeCalls = MutableStateFlow<List<Call>>(emptyList())
    val status = MutableStateFlow(ConnectionStatus.CONNECTING)
    val nurseName = MutableStateFlow<String?>(null)

    // null — ma'lumot hali yo'q yoki olib bo'lmadi; bunda ekranda hech narsa
    // ko'rsatilmaydi.
    val billingNotice = MutableStateFlow<BillingNotice?>(null)

    /**
     * Poll siklini kutishdan darhol uyg'otadi.
     *
     * Sikl xatodan keyin 30 soniyagacha, 401 dan keyin 60 soniya kutadi. Token
     * kelganda (soatda kirish, telefondan, adb), tarmoq qaytganda yoki chaqiruv
     * qabul qilinganda shu kutishning tugashini kutib o'tirish — hamshira
     * kirgan, lekin bir daqiqa hech narsa kuzatilmayapti degani edi.
     *
     * CONFLATED: bir nechta signal bitta uyg'onishga qo'shiladi, yuboruvchi
     * hech qachon bloklanmaydi.
     */
    val pollWake = Channel<Unit>(Channel.CONFLATED)

    fun wakePoll() {
        pollWake.trySend(Unit)
    }
}
