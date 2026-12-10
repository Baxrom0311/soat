# Google Play do'kon materiallari

Bu papkadagi hamma narsa qayta yasalishi mumkin — qanday yasalgani shu yerda
yozilgan, chunki bir yildan keyin "bu 512px qayerdan kelgan?" degan savolga
javob topish qiyin bo'ladi.

| Fayl | Nima uchun | Manbasi |
|---|---|---|
| `icon-512.png` | Play ilova ikonkasi (512×512, majburiy) | `mipmap-xxxhdpi/ic_launcher_foreground.png` ning ichki 72dp "xavfsiz zonasi" + `ic_launcher_background` rangi (`#090E17`) |
| `feature-graphic-1024x500.png` | Play feature graphic (majburiy) | Yuqoridagi ikonka + Avenir Next; fon gradienti landing sahifasining rangi |
| `01-chaqiruvlar.png` | Skrinshot: chaqiruvlar ro'yxati, qavat filtri, kutish vaqti bo'yicha rang | Emulyator (API 34), sinov stendi |
| `02-signal.png` | Skrinshot: yangi chaqiruv, signal chalinmoqda | Emulyator (API 34), sinov stendi |
| `03-profil.png` | Skrinshot: bildirishnoma holati, soat, hisob | Emulyator (API 34), sinov stendi |

## Ikkita tuzoq

**Ikonka adaptive icon'ning ichki 72dp zonasidan olinadi, butun 108dp
kanvasidan emas.** Launcher ham shunday qiladi — butun kanvas ishlatilsa,
do'kondagi ikonka telefondagisidan sezilarli kichik ko'rinadi.

**Skrinshot nisbati 2:1 dan oshmasligi kerak.** Telefon ekrani 1080×2400,
ya'ni 2.22:1 — xom `screencap` fayli Play tomonidan rad etiladi. Bu yerdagilar
status bar va jest paneli kesilib, yon tomonlari ilovaning o'z fon rangi bilan
kengaytirilgan: 1160×2234 (1.93:1).

## Skrinshotlar haqida

Hammasi **sinov stendidan** olingan: "Sinov klinikasi", "Hamshira Sinov",
101/314/306-xonalar. Haqiqiy klinikadan olinmasligi kerak — haqiqiy palata
raqamlari va xodim ismlari Play'da ochiq ko'rinib qoladi.

Qolgan hamma narsa `docs/PLAY-STORE.md` da.
