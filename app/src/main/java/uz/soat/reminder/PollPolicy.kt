package uz.soat.reminder

/**
 * Poll siklining Android'ga bog'liq bo'lmagan qarorlari — alohida, shunda
 * JVM testida tekshirsa bo'ladi.
 */
object PollPolicy {
    const val NORMAL_MS = 5_000L
    private const val MAX_FAILURE_MS = 30_000L

    /** Token yaroqsiz bo'lsa qayta urinish o'z-o'zidan tuzalmaydi: yangi token
     * telefondan kelguncha yoki hamshira qayta kirguncha kutiladi. */
    const val UNAUTHORIZED_MS = 60_000L

    /**
     * Keyingi so'rovgacha kutish.
     *
     * Avval har holatda 5 soniya edi: Wi-Fi yo'qolgan soat har 5 soniyada
     * radiosini uyg'otib batareyani yeb turar, 401 olgan soat esa serverga
     * soatiga 720 marta bir xil rad etiladigan so'rov yuborar edi. Ketma-ket
     * xatolarda 5 → 10 → 20 → 30 soniyagacha uzayadi, birinchi muvaffaqiyatda
     * yana 5 soniyaga qaytadi.
     */
    fun nextDelayMs(consecutiveFailures: Int, unauthorized: Boolean): Long {
        if (unauthorized) return UNAUTHORIZED_MS
        if (consecutiveFailures <= 0) return NORMAL_MS
        val shift = (consecutiveFailures).coerceAtMost(3)
        return (NORMAL_MS shl shift).coerceAtMost(MAX_FAILURE_MS)
    }

    /**
     * Ketma-ket shuncha muvaffaqiyatsiz so'rovdan keyin hamshiraga "aloqa
     * yo'q" deb bildiriladi (5 + 10 + 20 soniya — taxminan yarim daqiqa).
     * Bitta-ikkita uzilgan so'rov — oddiy Wi-Fi tebranishi, har biriga
     * bilakni tebratish ogohlantirishni qadrsizlantiradi.
     */
    const val FAILURES_BEFORE_ALERT = 3

    /** Uzilish (yoki rad etilgan sessiya) davom etayotgan bo'lsa, tebranish
     * shuncha vaqtda bir takrorlanadi. Bitta buzz e'tiborsiz qolishi mumkin —
     * hamshira yarim soat himoyasiz yurmasligi kerak. Shu interval tebranib
     * turgan (uzilib-ulanayotgan) Wi-Fi da ham amal qiladi: har qayta uzilishda
     * emas, eng ko'pi shuncha vaqtda bir marta tebranadi. */
    const val PROBLEM_REBUZZ_MS = 5 * 60_000L

    /** Ogohlantirish ketma-ket shuncha muvaffaqiyatli so'rovdan keyingina
     * olib tashlanadi. Bitta tasodifiy muvaffaqiyat — hali "aloqa tiklandi"
     * degani emas; usiz bildirishnoma yo'qolib-paydo bo'lib turardi. */
    const val SUCCESSES_TO_CLEAR_PROBLEM = 2

    /** Aloqa muammosi bildirishnomasi ko'rsatilishi kerakmi. */
    fun connectionProblem(consecutiveFailures: Int): Boolean =
        consecutiveFailures >= FAILURES_BEFORE_ALERT

    /** Muammo holatida hozir tebratish kerakmi. [msSinceLastBuzz] null —
     * hali hech tebratilmagan. */
    fun shouldBuzzProblem(msSinceLastBuzz: Long?): Boolean =
        msSinceLastBuzz == null || msSinceLastBuzz >= PROBLEM_REBUZZ_MS

    /** Ko'rsatilgan muammo bildirishnomasi olib tashlansinmi. */
    fun shouldClearProblem(consecutiveSuccesses: Int): Boolean =
        consecutiveSuccesses >= SUCCESSES_TO_CLEAR_PROBLEM

    /** Ekranda hali ham turgan, lekin endi faol bo'lmagan chaqiruvlar —
     * ularning bildirishnomalari bilakdan olib tashlanadi. */
    fun closedCalls(notified: Set<Int>, active: Set<Int>): Set<Int> = notified - active
}
