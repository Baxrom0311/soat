# Google Play'ga chiqarish — holat va to'siqlar

Sana: 2026-yil 10-dekabr. Ilova: `uz.boos.nursecall`, versiya **3.1.0 (versionCode 20)**.

Shu paytgacha ilova faqat APK sifatida, serverdan yuklab olish orqali tarqatilgan
(`/download/app`). Play'ga chiqarish — tarqatish yo'lini almashtirish, shuning uchun
texnik tomondan tashqari hisob va hujjat tomoni ham bor. Quyida ikkisi ajratilgan:
**kod tomoni deyarli tayyor, asosiy to'siqlar — hisob va hujjatlar.**

---

## 1. Texnik holat

| Talab | Holat |
|---|---|
| App Bundle (`.aab`) — Play 2021-yildan APK qabul qilmaydi | ✅ yig'ildi, 61.5 MB |
| `targetSdk` ≥ 36 (2026-yil 31-avgustdan majburiy) | ✅ 36 |
| `compileSdk` | ✅ 37 |
| `minSdk` | ✅ 24 (Android 7.0) |
| 64-bit kod | ✅ (Flutter arm64 + x86_64 beradi) |
| 16 KB sahifa o'lchami (Android 15+) | ✅ Flutter 3.50 hal qiladi |
| Release imzosi (debug kalit emas) | ✅ `android/sign-release.sh` |
| Imzolangan AAB | ✅ `release_builds/NurseCall_Play_v3.1.0.aab` |

### Yig'ish va imzolash

```bash
# Build mashinasida (kalit u yerda yo'q — ataylab):
flutter build appbundle --release

# Kalit turgan mashinada:
./mobile-flutter/android/sign-release.sh release_builds/NurseCall_Play_v3.1.0.aab
```

Kalit faqat bitta mashinada turadi. `keystore.properties` bo'lmasa Gradle release'ni
**imzosiz** chiqaradi (debug kalit bilan imzolamaydi) — bu ataylab shunday, chunki
debug kalit bilan imzolangan release Play tomonidan ham qaytariladi, telefonga ham
yangilanish sifatida tushmaydi.

> **Play App Signing.** Play'ga birinchi yuklaganda Google o'z tarqatish kalitini
> yaratadi, bizning kalit esa **upload key** bo'lib qoladi. Bu yaxshi tomoni: upload
> key yo'qolsa yoki sizib chiqsa, Google uni almashtirib beradi. Yomon tomoni:
> Play'dan tushgan ilova va serverdan tushgan APK **boshqa imzoga ega bo'ladi** —
> ya'ni klinika telefonida APK turgan bo'lsa, Play versiyasi uning ustiga
> yangilanish bo'lib tushmaydi. Avval o'chirib, keyin o'rnatish kerak.
> Shuning uchun o'tish klinikalarga oldindan aytilishi lozim.

---

## 2. To'siqlar — bu ishlar qilinmasa Play qabul qilmaydi

### 2.1. "12 tester, 14 kun" — eng uzun to'siq

Hisob **shaxsiy (personal)**. 2023-yil 13-noyabrdan keyin ochilgan shaxsiy
hisoblar uchun Play qoidasi: ilovani productionga chiqarishdan oldin
**kamida 12 ta tester** bilan **14 kun uzluksiz** yopiq test (closed testing)
o'tkazilishi shart.

Muhim tafsilotlar, chunki ular ko'pincha e'tibordan chetda qoladi:

- 12 tester **production uchun ariza berilayotgan paytda ham** opt-in holatida
  turishi kerak. Test qilib, keyin chiqib ketgan tester hisobga olinmaydi.
- Soat emas, **kun** sanaladi, va 14 kun **uzluksiz** bo'lishi kerak. Tester
  soni 12 dan tushsa, hisoblash qaytadan boshlanadi.
- Testerlar Google hisoblari bo'yicha qo'shiladi (pochta ro'yxati yoki Google
  Group). Eng ishonchlisi — Google Group ochib, 12–15 kishini qo'shish
  (zaxira bilan, kimdir chiqib ketsa deb).
- Testerlar ilovani **haqiqatan ochishi** kerak. Faqat o'rnatib qo'yish yetarli
  emas degan ko'rsatmalar bor.

**Reja:** klinikalardagi hamshiralar va o'z xodimlaringiz — 12–15 ta Google
hisobi. Ular allaqachon ilovadan foydalanayotgani bu talabni sun'iy emas,
haqiqiy qiladi: yopiq test oddiygina hozirgi foydalanuvchilarni Play orqali
o'tkazish bo'ladi.

> **Diqqat — imzo almashadi.** Play App Signing yoqilgach, Play'dan tushgan
> ilova serverdan tushgan APK'dan boshqa imzoga ega bo'ladi. Shuning uchun
> testerlar avval eski APK'ni **o'chirishi**, so'ng Play'dan o'rnatishi kerak.
> Buni testerlarga oldindan aytish shart, aks holda ular "o'rnatilmadi" degan
> xatoga duch keladi va sababi ko'rinmaydi.

### 2.2. Aloqa ma'lumotlari ishlamaydi

Landing sahifada `info@nursecall.uz` va `+998 90 123 45 67` turibdi. Ikkinchisi —
ochiq namuna raqam. Google maxfiylik siyosatidagi pochtaga xat yuborib tekshiradi;
javob kelmasa ilova qaytariladi.

**Kerak:** ishlayotgan pochta va haqiqiy telefon. Ular quyidagi joylarda
bir xil bo'lishi kerak:
`server/static/landing.html`, `server/static/maxfiylik.html`,
`server/static/malumotlarni-ochirish.html`, Play Console → Store listing.

### 2.3. Reviewer ilovaga kira olmaydi

Ilovada ro'yxatdan o'tish yo'q — hisobni klinika ochadi. Reviewer kira olmasa,
ilova **"we were unable to review your app"** sababi bilan qaytariladi. Bu
login talab qiladigan ilovalar uchun eng ko'p uchraydigan rad etish sababi.

**Kerak:** Play Console → **App access** → "All or some functionality is
restricted" → demo hisob (pochta + parol) kiritiladi. Buning uchun production
serverda demo klinika va demo hamshira hisobi ochilishi kerak — ichida haqiqiy
klinika ma'lumoti bo'lmagan, lekin chaqiruvlar ko'rinadigan hisob.

### 2.4. Maxfiylik siyosati va ma'lumot o'chirish sahifalari

Ikkisi ham yozildi, lekin **hali deploy qilinmagan** (hech narsa serverga
yuborilmadi). Play ikkalasini ham talab qiladi: maxfiylik siyosati — barcha
ilovalar uchun, ma'lumot o'chirish havolasi — hisob ochiladigan ilovalar uchun.

- `/maxfiylik` → `server/static/maxfiylik.html`
- `/malumotlarni-ochirish` → `server/static/malumotlarni-ochirish.html`

Deploydan keyin ikkisi ham ochiq (login talab qilmaydigan) URL bo'lishi shart.

### 2.5. Sezgir ruxsatlar uchun deklaratsiya

Play Console → **App content** bo'limida ikkita alohida forma to'ldiriladi va
ikkisi ham **ishlash videosi** talab qiladi.

#### a) `USE_FULL_SCREEN_INTENT`

Android 14+ uchun bu ruxsat **faqat** asosiy vazifasi signal (alarm) yoki
qo'ng'iroq bo'lgan ilovalarga avtomatik beriladi. NurseCall aynan shunday —
lekin buni deklaratsiyada aytib berish kerak. Deklaratsiya bo'lmasa ruxsat
avtomatik berilmaydi va ilova qulflangan ekranga chaqiruvni chiqara olmaydi.

Tayyor matn (ingliz tilida, Console shuni so'raydi):

> NurseCall is a nurse-call system for hospitals. When a patient presses the
> call button in their room, the assigned nurse's phone must show the call
> immediately, over the lock screen, the same way an incoming phone call does.
> The nurse does not hold the phone in her hand during a shift; the phone is in
> her pocket with the screen off. A standard notification is not sufficient,
> because the nurse would have to unlock the phone before she knows which room
> is waiting. Full-screen intent is used for exactly one thing: showing an
> incoming patient call. It is never used for promotions, reminders or any other
> content. The notification is categorised as a call/alarm and is dismissed as
> soon as the nurse accepts the call.

#### b) Fonda ishlash xizmati (`FOREGROUND_SERVICE_SPECIAL_USE`)

Avval `CallAlarmService` o'zini `mediaPlayback` turi bilan e'lon qilardi. Google
bu turning tasdiqlangan qo'llanilishini "fonda audio yoki video ijrosini davom
ettirish" deb ta'riflaydi — ya'ni foydalanuvchi o'zi boshlagan musiqa yoki
video. Bizning xizmat esa hech kim tanlamagan bitta signal ohangini chaladi va
chaqiruv qabul qilinishi bilan to'xtaydi; faqat ogohlantirish ovozi chaladigan
ilovalar bu tur bilan **qaytarilgan hollari bor**.

**Qilindi:** `specialUse` ga o'tkazildi.

| Fayl | O'zgarish |
|---|---|
| `AndroidManifest.xml` | `FOREGROUND_SERVICE_MEDIA_PLAYBACK` → `FOREGROUND_SERVICE_SPECIAL_USE` |
| `AndroidManifest.xml` | `foregroundServiceType="specialUse"` + `PROPERTY_SPECIAL_USE_FGS_SUBTYPE = patient_call_alarm` |
| `CallAlarm.kt` | `startForeground(..., FOREGROUND_SERVICE_TYPE_SPECIAL_USE)` API 34+ da; undan pastda ikki argumentli chaqiruv (tur manifestdan olinadi) |

`specialUse` ham Play ko'rigidan o'tadi — deklaratsiyada quyidagi matn
ishlatiladi:

> NurseCall is a hospital nurse-call system. When a patient presses the button in
> their room, the assigned nurse's phone must keep sounding an alert until a nurse
> accepts the call, even if she switches apps or the screen turns off. The
> foreground service exists for exactly that: it holds the alert for one pending
> patient call and stops the moment the call is accepted or muted. A persistent
> notification naming the waiting room, with a mute action, is visible the entire
> time the service runs.
>
> No other foreground service type describes this. It is not mediaPlayback: nothing
> is being played back that the user chose, and the sound is a single alert tone,
> not media. It is not phoneCall: the app is not a dialer and holds no call role.
> It is not shortService: a patient call may wait longer than three minutes, and
> going silent at that point is the one failure the system exists to prevent.

### 2.5.1. To'liq ekran ruxsati berilmasa nima bo'ladi — tuzatildi

Deklaratsiya tasdiqlanmasa (yoki hamshira ruxsatni o'zi bekor qilsa) Android 14+
to'liq ekranli bildirishnomani **jimgina** oddiy bildirishnomaga tushiradi.
Hech narsa xato bermaydi: chaqiruv keladi, ovoz chalinadi — lekin qulflangan
ekran yonmaydi, ya'ni cho'ntakdagi telefon xona raqamini ko'rsatmaydi.

Ilova `fullScreenIntent: true` qo'yardi-yu, **u berilganini hech qachon
tekshirmasdi**. Endi tekshiradi:

| Qism | O'zgarish |
|---|---|
| `MainActivity.kt` | `notificationState()` ga `fullScreenAllowed` qo'shildi (`canUseFullScreenIntent()`, API 34+) |
| `MainActivity.kt` | `openFullScreenSettings` — `ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT` ga yo'naltiradi |
| `settings_store.dart` | `fullScreenAllowed` maydoni va alohida `lockScreenProblem` getteri |
| `calls_screen.dart` | Profil ekranida ogohlantirish va "Tuzatish" tugmasi |

**Nega alohida getter.** Bu nosozlik qolganlaridan yengilroq: chaqiruv baribir
eshitiladi. `problem` ichiga qo'shilganda u "bu telefon serverda ro'yxatdan
o'tmadi" degan ancha jiddiy xabarni bosib qo'ygan edi — hamshira qulflangan
ekran haqida o'qib turganda, aslida unga umuman chaqiruv kelmayotgan bo'lardi.
Shuning uchun tartib: eshitilmaydigan nosozliklar → ro'yxatdan o'tmagan telefon
→ qulflangan ekran.

Shu sababdan matn ham boshqacha: "Yoqilgan, lekin hozir ishlamaydi" emas,
**"Chaqiruv keladi va eshitiladi"**.

Emulyatorda (API 34) to'liq tsikl tekshirildi:

| Qadam | Natija |
|---|---|
| Ruxsat berilgan | ✅ "Tizim sozlamalari joyida" (yashil) |
| `appops ... deny` | ✅ aniq ogohlantirish + "Tuzatish" tugmasi |
| "Tuzatish" bosilsa | ✅ Android'ning "Allow full screen notifications" ekrani ochiladi |
| Ruxsat qaytarilsa | ✅ ogohlantirish yo'qoladi, yashil holat tiklanadi |

### 2.6. `specialUse` o'zgarishi — sinovdan o'tkazildi

Signal yo'li o'zgargani uchun emulyatorda (`soat_phone`, **API 34** — aynan
`SPECIAL_USE` kuchga kiradigan daraja) haqiqiy stendga qarshi sinaldi:

| Tekshiruv | Natija |
|---|---|
| Ikkala ruxsat o'rnatilganda berilganmi | ✅ `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE` — `granted=true` |
| Birlashtirilgan release manifest | ✅ `foregroundServiceType="specialUse"`, subtype `patient_call_alarm`, `mediaPlayback` qolmagan |
| Chaqiruv kelganda xizmat ishga tushdimi | ✅ `isForeground=true`, `startForegroundCount=1` |
| Xizmat turi (tizim ko'rsatgani) | ✅ `types=40000000` = `FOREGROUND_SERVICE_TYPE_SPECIAL_USE` |
| Halokat yoki istisno | ✅ yo'q (`ForegroundServiceStartNotAllowedException` ham, boshqasi ham) |
| Qabul qilingandan keyin to'xtadimi | ✅ xizmat ro'yxatdan chiqdi |

Bu muhim edi: API 34 dan boshlab `startForeground()` berilgan turni manifest
bilan solishtiradi va mos kelmasa **istisno tashlaydi** — ya'ni xato bo'lganda
ilova aynan bemor kutayotgan paytda qulardi.

## 3. Data safety formasi — tayyor javoblar

Play Console → App content → **Data safety**. Quyidagilar koddan tekshirilgan
(`server/app/models.py`, `mobile-flutter/pubspec.yaml`): ilovada reklama SDK'si,
analitika SDK'si, Crashlytics va reklama identifikatori **yo'q**.

| Savol | Javob |
|---|---|
| Ma'lumot to'playdimi? | **Ha** |
| Ma'lumot shifrlangan holda uzatiladimi? | **Ha** (HTTPS/TLS) |
| Foydalanuvchi ma'lumot o'chirishni so'rashi mumkinmi? | **Ha** → `https://nurcecall.boos.uz/malumotlarni-ochirish` |
| Ma'lumot uchinchi tomonlarga ulashiladimi? | **Ha** — faqat Google FCM (bildirishnoma yetkazish uchun) |
| Bolalar uchunmi? | **Yo'q** |

To'planadigan toifalar:

| Toifa | Turi | Majburiy? | Maqsad |
|---|---|---|---|
| Personal info → Email address | To'planadi, ulashilmaydi | Ha | Account management, App functionality |
| Personal info → Name | To'planadi, ulashilmaydi | Ha | App functionality |
| App activity → Other actions (chaqiruv va qabul yozuvlari) | To'planadi, ulashilmaydi | Ha | App functionality, Analytics (klinika statistikasi) |
| Device or other IDs | To'planadi, **ulashiladi** (Google FCM) | Ha | App functionality (bildirishnoma) |

> Parol "to'planadi" deb belgilanmaydi: Play'ning o'z qo'llanmasiga ko'ra faqat
> autentifikatsiya uchun ishlatiladigan va xesh holida saqlanadigan parol alohida
> e'lon qilinmaydi. Agar shubha bo'lsa, "Personal info → Other info" sifatida
> ko'rsatish xavfsizroq.
>
> **Bemor ma'lumoti yo'q.** Tizim faqat xona raqamini biladi. Buni Data safety'da
> ham, kerak bo'lsa ilova tavsifida ham aytish foydali: aks holda "hospital"
> so'zi reviewer'ni sog'liq ma'lumotlari toifasiga olib boradi.

---

## 4. Store listing — kerak bo'ladigan narsalar

| Element | Talab | Holat |
|---|---|---|
| Ilova nomi | ≤ 30 belgi | `NurseCall` ✅ |
| Qisqa tavsif | ≤ 80 belgi | quyida |
| To'liq tavsif | ≤ 4000 belgi | quyida |
| Ilova ikonkasi | 512×512 PNG | ✅ `play-assets/icon-512.png` |
| Feature graphic | 1024×500 PNG/JPG | ✅ `play-assets/feature-graphic-1024x500.png` |
| Telefon skrinshotlari | kamida 2 ta, uzun tomoni qisqasidan 2 barobardan oshmasin | ✅ `play-assets/01..03-*.png` |
| Kategoriya | — | Medical |
| Content rating anketasi | — | to'ldirilishi kerak |

Ikonka adaptive icon'ning ichki 72dp "xavfsiz zonasi"dan yig'ilgan — ya'ni
do'kondagi ikonka telefon ekranidagisi bilan bir xil ko'rinadi. Manba 432px
bo'lgani uchun 512 ga biroz kattalashtirilgan; vektor manba topilsa, qaytadan
yasash yaxshiroq.

Skrinshotlar **sinov stendidan** olingan (emulyator, API 34), haqiqiy klinikadan
emas: haqiqiy palata raqamlari va xodim ismlari Play'da ochiq ko'rinib qolardi.
Ko'rinadigan hamma narsa — "Sinov klinikasi", "Hamshira Sinov", 101/314/306 —
sinov ma'lumoti.

> **Nisbat tuzog'i.** Telefon ekrani 1080×2400, ya'ni 2.22:1. Play telefon
> skrinshotining uzun tomoni qisqasidan **2 barobardan ko'p** bo'lishini qabul
> qilmaydi, shuning uchun xom `screencap` fayli to'g'ridan-to'g'ri rad etilardi.
> Status bar va jest paneli kesilib, yon tomonlar ilovaning o'z fon rangi bilan
> kengaytirildi — natija 1160×2234 (1.93:1), mazmundan hech narsa yo'qotilmagan.

> **Yo'l-yo'lakay topilgan ikkita ikonka nuqsoni (Play'ga aloqasi yo'q), ikkisi
> ham tuzatildi.** macOS klienti Flutter'ning standart ko'k logotipi bilan
> ketayotgan edi — endi Apple'ning Big Sur to'ridagi (1024 kanvas, 824 plita,
> radius 185) to'g'ri ikonka. Linux'da esa ikonka **umuman yo'q edi**:
> `install.sh` mavjud bo'lmagan `assets/images/app_icon.png` ni `-f` sharti
> ostida nusxalardi, ya'ni har bir o'rnatish jimgina bo'sh ikonka bilan
> tugardi. Fayl yaratildi, shart endi ogohlantirish beradi, va ikonka
> `hicolor/256x256` o'rniga o'z o'lchamiga mos `hicolor/512x512` ga tushadi
> (eski yo'ldagi fayl o'chiriladi — ba'zi mavzularda eskisi yutib ketardi).
> Windows ikonkasi to'g'ri edi. Hammasi serverda `install.sh` ishga tushirilib
> tekshirildi.

### Qisqa tavsif (73 belgi)

```
Bemor tugmani bosadi — hamshira darhol qaysi palata ekanini biladi.
```

### To'liq tavsif

```
NurseCall — klinikalar uchun simsiz hamshira chaqiruv tizimi.

Bemor palatadagi tugmani bosadi. Hamshiraning telefoni darhol signal beradi va
ekranda qaysi xona chaqirganini ko'rsatadi — telefon qulflangan va kissada
bo'lsa ham. Hamshira "Qabul qilish" tugmasini bossa, signal to'xtaydi va
chaqiruv kim tomonidan qabul qilinganini tizim yozib qo'yadi.

ASOSIY IMKONIYATLAR

• Chaqiruv bir soniyada yetib keladi — qulflangan ekranda, ovoz va tebranish bilan
• Ilova yopiq bo'lsa ham xabar keladi
• Chaqiruv qabul qilinmaguncha signal to'xtamaydi
• Kutish vaqti uzaygan sayin chaqiruv rangi o'zgaradi: ko'k → sariq → qizil
• Qavat bo'yicha taqsimlash: har bir hamshira faqat o'ziga tegishli qavatni oladi
• Javob vaqti statistikasi — klinika ma'muriyati uchun
• Smart-soat ilovasi: xabar bilakda, telefonni olmasdan
• Hamshiralar posti uchun kompyuter klienti (Windows, macOS, Linux)

BEMOR MA'LUMOTI YO'Q

Tizim bemorlar haqida hech qanday ma'lumot saqlamaydi — na ism, na tashxis, na
tibbiy yozuv. U faqat qaysi xonadan chaqiruv kelganini biladi.

KIMGA

Ilova klinika xodimlari — hamshira va ma'murlar uchun. Hisobni klinika ochadi;
ilovada o'zingiz ro'yxatdan o'ta olmaysiz. Tizimni klinikangizga o'rnatish uchun
nurcecall.boos.uz saytiga murojaat qiling.

Maxfiylik siyosati: https://nurcecall.boos.uz/maxfiylik
```

---

## 5. Soat ilovasi (Wear OS) — alohida masala

`app/` katalogidagi soat ilovasi hozir `targetSdk = 34`, `compileSdk = 34`.
Play'ning Wear OS uchun talabi **API 35**, ya'ni soat ilovasini hozirgi holatda
Play'ga yuklash mumkin emas. Soat ilovasi alohida ish — telefon ilovasi
chiqqandan keyin.

---

## 6. Tartib bo'yicha nima qilinadi

1. **Testerlar ro'yxati** — 12–15 ta Google hisobi yig'ish va Google Group
   ochish. 14 kunlik sanoq shundan boshlanadi, shuning uchun bu birinchi qadam.
2. **Aloqa** — ishlayotgan pochta va telefon belgilash, uchta HTML faylga va
   Console'ga bir xil yozish.
3. **Deploy** — `/maxfiylik` va `/malumotlarni-ochirish` sahifalarini serverga
   chiqarish, login talab qilmasligini tekshirish.
4. **Demo hisob** — production'da demo klinika + demo hamshira ochish, App
   access bo'limiga kiritish.
5. **Skrinshotlar** — sinov stendidan 2–4 ta (haqiqiy klinikadan emas).
6. **Yuklash** — imzolangan AAB → Internal testing (tez tekshirish uchun)
   → Closed testing (12 tester × 14 kun) → Production uchun ariza.
7. **Soat ilovasi** — telefon ilovasi chiqqandan keyin, `targetSdk` 35 ga
   ko'tarilgach.
