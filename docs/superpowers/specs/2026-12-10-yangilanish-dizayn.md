# Ilova yangilanishi: ogohlantirish, ixtiyoriy va majburiy

Sana: 2026-12-10 · Holat: dizayn, tasdiqlash kutilmoqda

## Nima uchun

Play'ga tayyorgarlik. Hozir NurseCall faqat serverdan APK sifatida tarqatiladi.
Play qo'shilganda **ikki xil o'rnatma uzoq vaqt yonma-yon yashaydi**: bugungi
klinikalardagi sideload APK va Play nusxasi.

Ularning imzosi boshqa — Play App Signing o'z kalitini qo'yadi. Demak biri
ikkinchisiga yangilanish bo'lib tusha olmaydi: eskisini **o'chirib**, Play'dan
qayta o'rnatish kerak. Hozir buni hech kim aytmaydi; hamshira shunchaki
"App not installed" xatosini ko'radi va sababi hech qayerda yozilmagan.

Shu bilan birga telefon ilovasida yangilanish haqida **umuman hech narsa yo'q**,
holbuki soat ilovasida bor: u har ishga tushganda `/api/v1/meta/version` dan
`min_watch_version` ni o'qiydi va o'zidan eski bo'lsa `OUTDATED` holatiga o'tib
poll siklini to'xtatadi. Eski Windows klienti ham shu endpointni o'qiydi.
Telefon — eng ko'p ishlatiladigan klient — yagona tekshirmaydigani.

## Maqsadlar

1. Telefon ilovasi serverdan **minimal** va **oxirgi** versiyani biladi.
2. Uch holat: yaxshi / **ixtiyoriy** yangilanish (yopib qo'ysa bo'ladigan banner)
   / **majburiy** yangilanish (bloklovchi ekran).
3. Sideload o'rnatmalarga **Play'ga ko'chish** xabarini bera olish — yumshoq,
   yopib qo'ysa bo'ladigan banner sifatida, bloklamasdan.
4. Blok haqiqiy bo'lsin: serverga ham tayanadi, faqat klientning o'z vijdoniga emas.
5. Hammasi sinov stendida sinaladigan bo'lsin.

## Maqsad emas

- **Play Core (In-App Updates).** Keyinroq. Bugun Play orqali o'rnatilgan bitta
  ham telefon yo'q, ya'ni uni sinab ko'rib bo'lmaydi. Dizayn uni keyin xuddi shu
  holat mashinasi ortiga qo'shish mumkin bo'ladigan qilib quriladi.
- **Ilovaning o'zini o'rnatishi.** Play siyosati (Device and Network Abuse)
  Play'dan tarqatilgan ilovaning o'zini tashqaridan yangilashini taqiqlaydi.
  Ilova faqat Play sahifasini yoki yuklash sahifasini **ochadi**.
- **Soat va eski Windows klienti.** Ular allaqachon ishlaydi; endpoint
  kengaytmasi ularni buzmasligi shart (orqaga moslik).
- **Ish stoli klientlari (Windows/macOS/Linux).** Keyingi bosqich. Xizmat ular
  uchun ham yoziladi, lekin hozir ish stolida passiv turadi.
- iOS.

## Muvaffaqiyatsizlik belgilari (ishlasa ham, shunday bo'lsa — noto'g'ri)

1. **Hamshira chaqiruv kutayotganda bloklovchi ekran chiqib, chaqiruvni to'sib
   qo'yishi.** Bu eng og'iri: yangilanish xabari bemor kutayotgan ekranni
   yopib qo'ysa, tizim o'z vazifasiga qarshi ishlagan bo'ladi.
2. **Tarmoq yo'qligi "eski versiya" deb o'qilishi.** Javob kelmasa holat
   o'zgarmaydi; shubha har doim "ishlashda davom et" foydasiga hal qilinadi.
3. **Yangilana olmaydigan telefonni boshi berk ko'chaga qamash.** Bloklovchi
   ekran har doim nima qilish kerakligini ko'rsatadi, va serverda o'sha klinikani
   blokdan chiqarish imkoni bor.
4. **Chaqiruv yo'lini kesib qo'yish.** Eskirgan versiya ham bemorning chaqiruvini
   ko'ra olishi va qabul qila olishi shart.

## Cheklovlar

- **Faqat shu versiyadan keyin ishlaydi.** Bugun klinikalarda turgan build'larda
  bu kod yo'q, demak ular na ogohlantirishni, na Play xabarini ko'radi. Ularni
  bir marta **hozirgi APK kanali orqali** yangilash kerak — shundan keyin
  mexanizm ishlaydi. Bu ham Play'ga tayyorgarlikning bir qismi.
- Serverdagi blok ham faqat o'zini tanitadigan build'larga ta'sir qiladi
  (pastga qarang) — eski build'lar uchun yagona vosita klinikaga aytish.
- Yangi Flutter paketi qo'shilmaydi. Ilovaning o'z versiyasi mavjud
  `uz.boos.nursecall/settings` method channel orqali olinadi.

## Ko'rib chiqilgan yo'llar

**1. Faqat serverdan boshqariladigan.** `/api/v1/meta/version` kengaytiriladi,
ilova uch holatni o'zi chizadi, tugma APK yoki Play sahifasiga olib boradi.
*Ortiqchasi:* bitta mexanizm ikkala o'rnatmaga yetadi, yangi kutubxona yo'q,
soatdagi mantiqning aynan o'zi, stendda to'liq sinaladi.
*Kamchiligi:* Play foydalanuvchisi uchun "joyida yangilash" emas, do'konga
o'tkazish.

**2. Play In-App Updates (Play Core) + zaxira yo'l.** FLEXIBLE/IMMEDIATE.
*Ortiqchasi:* Google'ning o'z yo'li, yangilanish joyida bo'ladi.
*Kamchiligi:* ikki mexanizm; Play'dan o'rnatilgan telefon hozir yo'q, ya'ni
sinab ko'rib bo'lmaydi; eng muhimi — hozir haqiqatan kerak bo'lgan "eski APK'ni
o'chirib, Play'ga ko'ching" xabarini Play Core **qila olmaydi**.

**3. Avval serverdan, Play Core keyinroq. ← tanlandi**
1-variant quriladi, ichida o'rnatma manbasi aniqlanadi va tugma shunga qarab
yo'naltiriladi. Play Core keyin shu holat mashinasi ortiga qo'shiladi.
*Nega:* bugun sinab ko'rsa bo'ladigan yagona variant; hech narsa bekorga
ketmaydi; Play'ga o'tishdagi asosiy og'riqni darhol hal qiladi; Play Core
keyinchalik qo'shimcha bo'ladi, qayta yozish emas.

## Qanday quriladi

### Eng muhim qoida: chaqiruv yo'li hech qachon to'silmaydi

Bu dizaynning boshqa hamma qarori shundan kelib chiqadi. Eskirgan build ham
`/api/v1/calls/active` ni o'qiy oladi, chaqiruvni qabul qila oladi va tizimga
kira oladi — **bu yo'llar hech qachon bloklanmaydi**. Majburiy yangilanish
boshqa hamma narsani to'xtatadi, lekin bemor kutayotgan yo'lni emas. Aks holda
tizim o'z vazifasiga qarshi ishlagan bo'lardi.

### Server

`app/core/config.py` ga yangi sozlamalar:

```
MOBILE_APP_LATEST_VERSION      # default: MOBILE_APP_MIN_VERSION
MOBILE_UPDATE_NOTE             # default: "" — ixtiyoriy, bir qatorlik izoh
MOBILE_UPDATE_URL              # default: https://nurcecall.boos.uz/download/app
PLAY_LISTING_URL               # default: "" — listing hali yo'q
PLAY_MIGRATION_ON              # default: false
UPDATE_BLOCK_EXEMPT_CLINICS    # default: "" — "3,7" ko'rinishida
```

`GET /api/v1/meta/version` javobiga **qo'shiladi** (mavjud ikkita kalit o'z
joyida qoladi — soat va Windows klienti buzilmaydi; ikkisi ham qo'shimcha
kalitlarga befarq ekani tekshirildi):

```json
{
  "min_mobile_version": 20,
  "min_watch_version": 9,
  "latest_mobile_version": 21,
  "mobile_update_note": "Qulflangan ekrandagi chaqiruv tuzatildi",
  "mobile_update_url": "https://nurcecall.boos.uz/download/app",
  "play_listing_url": "",
  "play_migration": false
}
```

`play_migration` faqat `PLAY_MIGRATION_ON` yoqilgan **va** `PLAY_LISTING_URL`
bo'sh bo'lmaganda `true` bo'ladi. Ikkinchi shart qo'riqchi: listing hali
mavjud emas, va bo'sh havolaga olib boradigan tugma — aynan taqiqlangan
boshi berk ko'cha.

**Server tomonidagi blok.** Ilova har so'rovda o'zini tanitadi:

```
X-Client: mobile-flutter      (Android)  |  desktop-flutter  (Windows/macOS/Linux)
X-App-Version: 21             (faqat Android — pastga qarang)
```

Dependency qoidasi: `X-Client` aynan `mobile-flutter`, `X-App-Version` butun son,
va u `MOBILE_APP_MIN_VERSION` dan kichik bo'lsa → `426 Upgrade Required`,
`{"detail": ..., "code": "update_required"}`.

Bloklanmaydigan yo'llar:

| Yo'l | Nega |
|---|---|
| `/api/v1/meta/version` | Bloklangan klient nima qilish kerakligini bilishi uchun |
| `/api/v1/auth/login` | Kira olmagan hamshira ogohlantirishni ham ko'ra olmaydi |
| `/api/v1/calls/active` | Chaqiruv yo'li |
| `/api/v1/calls/{id}/acknowledge` | Chaqiruv yo'li |
| WebSocket `/ws/calls` | Chaqiruv yo'li; bundan tashqari Dart'ning WS klienti maxsus sarlavhalarni ishonchli yubora olmaydi, shuning uchun u yerda blok baribir ko'zbo'yamachilik bo'lardi |

Sarlavha yo'q bo'lsa — **bloklanmaydi**. Soat, Windows klienti va bu
versiyadan oldingi Flutter build'lari o'zini tanitmaydi.

**Klinika uchun istisno.** `UPDATE_BLOCK_EXEMPT_CLINICS` ro'yxatidagi klinika
hech qachon 426 olmaydi. Blok faqat autentifikatsiyadan o'tgan so'rovlarda
ishlaydi, shuning uchun klinika kim ekani o'sha yerda ma'lum. Istisno —
yangilana olmaydigan telefon uchun zaxira yo'l; u serverda turadi, ya'ni
hamshira uni o'zi chetlab o'ta olmaydi. *Quruvchiga eslatma:* bu env sozlama,
o'zgarishi uchun qayta ishga tushirish kerak. Agar amalda tez-tez ishlatilsa,
`clinics` jadvaliga ustun bo'lib ko'chishi kerak.

**`MOBILE_APP_MIN_VERSION` ni ko'tarish — operator qarori.** U o'sha
versiyadagi hamma telefonni cheklaydi, shuning uchun klinikalarga oldindan
aytilishi kerak (JWT kalitini almashtirishdagi kabi).

### Flutter

**Versiyani bilish.** Yangi paket qo'shilmaydi: mavjud `uz.boos.nursecall/settings`
method channel'iga `appInfo` qo'shiladi va `versionCode` bilan `versionName`
qaytaradi. Bu Android tomonida yozilgan, shuning uchun **ish stolida versiya
ma'lum emas** — ish stoli `X-Client: desktop-flutter` yuboradi, versiyasiz,
va hech qachon bloklanmaydi. Xizmat u yerda passiv turadi.

> Bu tekshiruvda topilgan haqiqiy xavfni yopadi: Windows/macOS/Linux klientlari
> **xuddi shu** `ApiClient` dan va **xuddi shu** `pubspec.yaml` versiyasidan
> foydalanadi. Agar ular ham `mobile-flutter` deb tanishsa, telefonlarni
> majburlash uchun minimal versiyani ko'tarish hamshiralar postidagi
> kompyuterlarni ham bloklab qo'yardi.

**`lib/update/update_service.dart`** — holat mashinasi:

| Holat | Qachon | Ko'rinishi |
|---|---|---|
| `ok` | Hammasi joyida, yoki javob kelmadi, yoki tushunarsiz | Hech narsa |
| `optional` | `versionCode < latest_mobile_version` | Yopib qo'ysa bo'ladigan banner |
| `moveToPlay` | `play_migration` true **va** o'rnatma Play'dan emas | Yopib qo'ysa bo'ladigan banner, boshqa matn |
| `required` | `versionCode < min_mobile_version` | Sovuq ishga tushishda bloklovchi ekran |

Ustunlik tartibi: `required` > `moveToPlay` > `optional`.

Qoidalar:
- Sovuq ishga tushishda bir marta, keyin fonga qaytganda — ko'pi bilan har
  6 soatda (aniq oraliq quruvchiga).
- Tarmoq xatosi, timeout, noto'g'ri JSON, yetishmayotgan maydon — **hammasi
  `ok`**. Oldingi holat saqlanadi, yangisi taxmin qilinmaydi.
- Banner qaysi versiya uchun yopilgani `SettingsStore` da eslab qolinadi.

**426 o'rtada kelsa.** Bu tekshiruvda topilgan qarama-qarshilik edi: jadval
"426 → `required`" deydi, xavfsizlik qoidasi esa bloklovchi ekran faqat
sovuq ishga tushishda chiqishini talab qiladi. Yechim:

- Smena o'rtasida kelgan 426 **bloklovchi ekranni chiqarmaydi.** U chaqiruvlar
  ekranida yopilmaydigan ogohlantirish chizig'ini yoqadi.
- To'liq blok **keyingi sovuq ishga tushishda** chiqadi.
- Chaqiruv yo'li baribir ishlayveradi (yuqoridagi asosiy qoida), shuning uchun
  hamshira ogohlantirish bilan ham chaqiruvni qabul qila oladi.

**Bloklovchi ekran.** Faqat server aniq "bu build juda eski" deganda, faqat
sovuq ishga tushishda, chaqiruvlar ekranidan oldin. Hech qachon tarmoq xatosida.

**Havolani ochish.** `url_launcher` paketi qo'shilmaydi — `settings`
channel'iga `openUrl` qo'shiladi (Android `ACTION_VIEW`).

**Play'ga ko'chish banneri nima deydi.** Ko'chish eski ilovani o'chirishni
talab qiladi, ya'ni telefondagi sessiya ham, soatdagi token ham yo'qoladi.
Hamshira umumiy palata telefonida parolni odatda bilmaydi. Shuning uchun matn
**administratorga murojaat qilishni** aytadi, va `RUNBOOK.md` ga ko'chirish
yo'riqnomasi qo'shiladi (admin qayta kiritadi, soat qayta ulanadi). Ilovaga
ko'chirish kodi kabi qo'shimcha mexanizm **qo'shilmaydi**.

### Nima sinaladi

**Server**
- Javob shakli: eski ikkita kalit joyida (orqaga moslik).
- Sarlavhasiz so'rov bloklanmaydi.
- `X-Client: desktop-flutter` hech qachon bloklanmaydi.
- `X-Client: mobile-flutter` + eski versiya → 426; yangi versiya → 200.
- **Chaqiruv yo'li eski versiyada ham ishlaydi**: `calls/active` va
  `acknowledge` 200 qaytaradi. Bu eng muhim test.
- `meta/version` va `auth/login` eski versiyada ham 200.
- Istisno ro'yxatidagi klinika 426 olmaydi.
- `PLAY_LISTING_URL` bo'sh bo'lsa `play_migration` har doim `false`.

**Flutter**
- Holat mashinasi: to'rt holat va ustunlik tartibi.
- Tarmoq xatosi → `ok` (eng muhim test).
- Yetishmayotgan/noto'g'ri maydon → `ok`.
- Banner yopilishi versiyaga bog'lab eslab qolinadi.
- 426 o'rtada kelsa → ogohlantirish chizig'i, bloklovchi ekran **emas**.
- Bloklovchi ekranning widget testi.

**Stendda**
- `MOBILE_APP_MIN_VERSION` ko'tariladi → telefon keyingi ochilishda bloklanadi,
  lekin blokdan oldin chaqiruvni qabul qila oladi.
- Tushiriladi → blok yo'qoladi.
- `MOBILE_APP_LATEST_VERSION` ko'tariladi → banner chiqadi, yopiladi, qayta
  ochilganda chiqmaydi.
- `PLAY_MIGRATION_ON` + havola → ko'chish banneri chiqadi.

## Men qabul qilgan qarorlar (tekshiruvdan keyin)

Tekshiruvchi sakkizta ochiq joyni ko'rsatdi. Uchtasi sizga berildi va
javoblaringiz yuqorida. Qolganlarini o'zim hal qildim — tekshirib chiqing:

1. **Ish stoli alohida tanitiladi** (`desktop-flutter`) va hech qachon
   bloklanmaydi. Bu tekshiruvda topilgan haqiqiy xato edi.
2. **Chaqiruv yo'li hech qachon bloklanmaydi**, va 426 o'rtada kelsa bloklovchi
   ekran chiqmaydi — faqat ogohlantirish chizig'i.
3. **Login bloklanmaydi.** Kira olmagan hamshira sababini ham ko'ra olmaydi.
4. **WebSocket bu bosqichda bloklanmaydi** — chaqiruv yo'li, va Dart'ning WS
   klienti maxsus sarlavhani ishonchli yubora olmaydi.
5. **Bitta versiya ketma-ketligi** Play va sideload uchun. Operator
   `MOBILE_APP_LATEST_VERSION` ni ikkala kanalda ham chiqqandan keyin ko'taradi.
6. **URL'lar env sozlamasi**, `PLAY_LISTING_URL` bo'sh — listing hali yo'q.
7. **`url_launcher` qo'shilmaydi**, mavjud method channel kengaytiriladi.
8. **Klinika istisnosi env ro'yxati** (qayta ishga tushirish kerak). Tez-tez
   ishlatilsa, `clinics` jadvaliga ustun bo'lib ko'chishi kerak.

## Quruvchiga qoldiriladi

- Matnlarning aniq so'zlari (dizayn ularning ma'nosini belgilaydi, so'zini emas).
- Banner chaqiruvlar ekranining qayerida turishi.
- Qayta tekshirish oralig'ining aniq qiymati (taxminan 6 soat).
- `update_service` ning `AlarmService` kabi mavjud xizmatlarga qanday ulanishi.

## Allaqachon bor va ishlatiladi

- `ApiClient.versionInfo()` va `VersionInfo` modeli Flutter ilovasida **yozilgan,
  lekin hech kim chaqirmaydi.** Shu ish uchun qoldirilgan; kengaytiriladi.
- `/api/v1/meta/version` va `MOBILE_APP_MIN_VERSION` serverda bor.
- Soatdagi mantiq (`CallMonitorService.pollLoop`) — xuddi shu g'oyaning
  ishlayotgan namunasi.
