package uz.soat.reminder

import java.util.Base64

/**
 * Soatga kelgan JWT ichidan ekranda ko'rsatiladigan ma'lumotni o'qiydi.
 *
 * Imzo bu yerda TEKSHIRILMAYDI va tekshirilishi ham shart emas: soat hech
 * qachon tokenga qarab o'zi qaror qabul qilmaydi. Har bir so'rovni server
 * tokenni tekshirib javob beradi; bu yerdagi yagona ish — "bu soat hozir
 * kimniki" degan savolga ekranda javob yozish.
 *
 * Androidning `Context` idan va `android.util.Base64` dan atayin ajratilgan:
 * shunday qilinganda oddiy JVM testida sinash mumkin, va soatning
 * autentifikatsiyasiga tegadigan yagona mantiq test ostida qoladi.
 */
object WatchToken {

    /**
     * JWT ning o'rta qismidagi `name` da'vosi, yoki topilmasa null.
     *
     * Har qanday buzuq kiritma uchun null qaytaradi — istisno tashlamaydi.
     * Bu muhim: token telefondan Bluetooth orqali ham keladi, ya'ni bu yerga
     * yarim yetib kelgan yoki umuman boshqa narsa tushishi mumkin, va o'shanda
     * soat qulashi emas, shunchaki ism ko'rsatmasligi kerak.
     */
    fun nameOf(token: String?): String? = claim(token, "name")

    /** Xuddi shunday, `role` uchun. */
    fun roleOf(token: String?): String? = claim(token, "role")

    private fun claim(token: String?, key: String): String? {
        val payload = payloadOf(token) ?: return null
        val needle = "\"$key\""
        var searchFrom = 0
        while (searchFrom < payload.length) {
            val at = payload.indexOf(needle, searchFrom)
            if (at < 0) return null
            // Ensure needle is a JSON key (not the tail of e.g. "clinic_name" or inside a value).
            var colon = at + needle.length
            while (colon < payload.length && payload[colon].isWhitespace()) colon++
            if (colon >= payload.length || payload[colon] != ':') {
                searchFrom = at + needle.length
                continue
            }
            var open = colon + 1
            while (open < payload.length && payload[open].isWhitespace()) open++
            if (open >= payload.length || payload[open] != '"') {
                // Value is null/number/object, not a string.
                return null
            }
            return readJsonString(payload, open + 1)?.ifEmpty { null }
        }
        return null
    }

    private fun readJsonString(json: String, start: Int): String? {
        val sb = StringBuilder()
        var i = start
        while (i < json.length) {
            val c = json[i]
            if (c == '"') return sb.toString()
            if (c == '\\') {
                if (i + 1 >= json.length) return null
                when (val esc = json[i + 1]) {
                    '"', '\\', '/' -> { sb.append(esc); i += 2 }
                    'b' -> { sb.append('\b'); i += 2 }
                    'f' -> { sb.append('\u000C'); i += 2 }
                    'n' -> { sb.append('\n'); i += 2 }
                    'r' -> { sb.append('\r'); i += 2 }
                    't' -> { sb.append('\t'); i += 2 }
                    'u' -> {
                        if (i + 6 > json.length) return null
                        val code = json.substring(i + 2, i + 6).toIntOrNull(16) ?: return null
                        sb.append(code.toChar())
                        i += 6
                    }
                    else -> { sb.append(esc); i += 2 }
                }
            } else {
                sb.append(c)
                i++
            }
        }
        return null
    }

    private fun payloadOf(token: String?): String? {
        if (token.isNullOrBlank()) return null
        val parts = token.split(".")
        if (parts.size < 2) return null
        return try {
            // URL-safe, to'ldiruvchisiz: JWT shunday yoziladi.
            String(Base64.getUrlDecoder().decode(parts[1]), Charsets.UTF_8)
        } catch (_: IllegalArgumentException) {
            null
        }
    }
}
