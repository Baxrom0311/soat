# nursecall

NurseCall — hamshira ilovasi

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Kompyuter (hamshiralar posti) — Windows, macOS, Linux

Xuddi shu ilova uchala ish stoli uchun ham yig‘iladi, bitta koddan:

| OS | Artefakt | Eng past talab |
|---|---|---|
| Windows | `NurseCall-Setup-<versiya>.exe` | Windows 10 |
| macOS | `NurseCall-<versiya>-macos.zip` | macOS 12 |
| Linux | `nursecall-<versiya>-linux-x64.tar.gz` | GTK 3 bo‘lgan har qanday x86-64 distributiv |

Windows 7 va 8 uchun alohida klient bor — `legacy-desktop-win7/` (C#/WPF,
.NET Framework 4.8). Flutter Windows 10 dan pastga tushmaydi, shuning uchun
o‘sha eski mashinalar uchun ikkinchi klient saqlanib turibdi.

- **Yuklab olish:** GitHub → Actions → "Desktop" → oxirgi muvaffaqiyatli run →
  Artifacts. `desktop-v<versiya>` tegi push qilinsa, uchala fayl ham shu nomdagi
  Release'ga qo‘shiladi.
- **Qanday ishlaydi:** hech bir ish stolida Firebase push yo‘q, shuning uchun chaqiruvlar
  serverning WebSocket'i (`/ws/calls`) va 30/5 soniyalik so‘rov orqali keladi.
  Chaqiruv kelganda ilova o‘zi telefonlardagi `nursecall_chime` ovozini to‘xtovsiz
  chaladi, xona nomi bilan tizim bildirishnomasini ko‘rsatadi (Windows toast,
  macOS Notification Center, Linux'da `org.freedesktop.Notifications`) va oynani
  oldinga chiqaradi. Qabul qilinganda yoki "Ovozni o‘chirish" bosilganda to‘xtaydi.
- **Oyna yopilsa** signal ham to‘xtaydi, shuning uchun yopish tugmasi avval so‘raydi
  va kichraytirishni taklif qiladi. O‘rnatgich "Windows bilan birga ishga tushirish"
  belgisini beradi; ikkinchi nusxa ochilmaydi (ikki marta chalmasligi uchun).
- **Oyna o‘lchami:** ish stoli ko‘rinishida chaqiruvlar yonida navigatsiya paneli
  turadi, shuning uchun eng kichik kenglik 820px qilib qo‘yilgan. Undan tor
  oynada klinika nomi va statistika kartalari so‘z o‘rtasidan kesiladi — bu
  o‘lchovga asoslangan: 480px da buziladi, 820px da to‘g‘ri.

- **Qo‘lda yig‘ish.** Har bir platforma o‘z OS'ida yig‘iladi.

      # Windows (Visual Studio "Desktop development with C++")
      flutter build windows --release
      iscc /DAppVersion=3.0.3 /DSourceDir=..\..\build\windows\x64\runner\Release windows\installer\nursecall.iss

      # macOS (Xcode)
      flutter build macos --release

      # Linux (avval tizim kutubxonalari)
      sudo apt install -y clang cmake ninja-build pkg-config libgtk-3-dev \
        liblzma-dev libsecret-1-dev libjsoncpp-dev \
        libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev gstreamer1.0-plugins-good
      flutter build linux --release
      # o‘rnatish (root kerak emas):
      cd build/linux/x64/release/bundle && ./install.sh

  Linux'da `libsecret` saqlangan sessiyani, GStreamer esa signal ovozini olib
  yuradi; ularsiz yig‘ish link bosqichida to‘xtaydi (ishlayotganda emas — shu
  yaxshi tartib).
