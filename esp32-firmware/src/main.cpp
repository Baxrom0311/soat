// ============================================================================
// Nurse-call ESP32 firmware
//
// Har qavatda turgan ESP32 433MHz RF receiver orqali bemor xonasidagi
// EV1527 protokolli SOS tugma signalini qabul qiladi va WiFi orqali
// markaziy backend serverga POST so'rov yuboradi.
//
// Arxitektura — IKKI task:
//   loop()      (core 1): faqat RF qabul + debounce + navbatga qo'shish.
//                Hech qachon tarmoq kutmaydi — TLS ulanish 10 soniya cho'zilsa
//                ham yangi tugma bosilishi o'tkazib yuborilmaydi (rc-switch
//                faqat BITTA dekodlangan qiymat saqlaydi, shuning uchun RF
//                o'qish kechiksa signal ustiga yozilib yo'qolishi mumkin edi).
//   networkTask (core 0): barcha HTTPS ishlari — chaqiruv yuborish, offline
//                retry-navbat, heartbeat. FreeRTOS queue orqali oziqlanadi.
//
// Har bosilishga noyob press_id beriladi: javob yo'qolib firmware qayta
// yuborsa, server press_id bo'yicha o'sha chaqiruvni qaytaradi — soxta
// dublikat chaqiruv yaratilmaydi.
//
// WiFi sozlamalari captive-portal (WiFiManager) orqali kiritiladi va ESP32
// NVS xotirasida saqlanadi — firmware ichida SSID/parol yo'q.
//
// WiFi ulanishi va captive-portal ham networkTask ichida, BLOKLAMAYDIGAN
// rejimda ishlaydi: RF qabul WiFi'dan MUSTAQIL — qurilma yoqilishi bilan
// tugmalar tinglanadi, WiFi/portal kutilayotgan paytda bosilgan chaqiruvlar
// NVS navbatiga yoziladi va tarmoq paydo bo'lganda yuboriladi.
//
// Kutubxonalar: sui77/rc-switch (EV1527/PT2262 dekodlash), ArduinoJson
// (JSON body yasash), tzapu/WiFiManager (captive-portal provisioning),
// ESP32 core WiFi/HTTPClient.
// ============================================================================

#include <Arduino.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <WiFiManager.h>
#include <ArduinoJson.h>
#include <RCSwitch.h>
#include <esp_task_wdt.h>
#include <Preferences.h>
#include <time.h>
#include <mbedtls/sha256.h>

#include "config.h"
#include "root_ca.h"

// Ikkala task ham shu vaqt ichida kamida bir marta wdt_reset qilmasa
// (masalan, WiFi/HTTP stack qotib qolsa), ESP32 avtomatik qayta yuklanadi.
// Hamshira chaqiruvi hech qachon "sababsiz jim qolib" ketmasligi uchun muhim.
// Bitta HTTP amal eng ko'pi ~15s: 5s TCP connect + 5s TLS handshake + 5s read.
// DIQQAT: handshake chegarasi HTTPClient.setConnectTimeout/setTimeout bilan
// O'RNATILMAYDI — WiFiClientSecure'da u alohida va standart qiymati 120s.
// Shuning uchun har bir secure client'da setHandshakeTimeout() chaqiriladi
// (pastdagi TLS_HANDSHAKE_TIMEOUT_SEC); aks holda handshake o'rtasida qotgan
// ulanish watchdog'ni (30s) otib, qurilmani qayta yuklar edi.
static const uint32_t WDT_TIMEOUT_SEC = 30;
static const unsigned long TLS_HANDSHAKE_TIMEOUT_SEC = 5;

// Captive-portal shu vaqt ichida sozlanmasa (o'rnatuvchi kelmadi/adashdi),
// portal yopiladi va saqlangan sozlamalar bilan qayta ulanishga uriniladi;
// ulanmasa portal yana ochiladi. Qurilma QAYTA YUKLANMAYDI — RF qabul va
// navbat shu paytda ham ishlab turadi.
static const uint32_t PORTAL_TIMEOUT_SEC = 180;
// WiFi sozlamalari allaqachon saqlangan bo'lsa (masalan, tok o'chib yonganda
// router ESP32'dan sekinroq ko'tariladi), portal qisqaroq ochiladi — saqlangan
// tarmoqqa tezroq qayta uriniladi. Portal sahifasi ochilgan bo'lsa WiFiManager
// vaqtni o'zi uzaytiradi, ya'ni o'rnatuvchi sozlayotgan paytda uzilmaydi.
static const uint32_t PORTAL_TIMEOUT_SAVED_SEC = 60;
// Saqlangan tarmoqqa bitta ulanish urinishi shuncha davom etadi (WDT'dan kichik).
static const uint32_t WIFI_CONNECT_TIMEOUT_SEC = 20;

// GPIO0 — ESP32 DevKit'dagi BOOT tugmasi. Startup'dan keyin shu tugma
// FACTORY_RESET_HOLD_MS davomida uzluksiz bosib turilsa, saqlangan WiFi
// sozlamalari o'chiriladi (o'rnatuvchi qurilmani boshqa klinikaga ko'chirsa).
static const int BOOT_BUTTON_PIN = 0;
static const uint32_t FACTORY_RESET_HOLD_MS = 5000;

// mbedTLS TLS handshake root CA sertifikatining notBefore/notAfter maydonlarini
// tizim soatiga solishtirib tekshiradi. NTP bilan sinxronlanmasa, ESP32 soati
// bootdan keyin ~1970 atrofida qoladi va HAR BIR HTTPS chaqiruv "sertifikat hali
// yaroqli emas" bilan ABADIY muvaffaqiyatsiz bo'ladi — WiFi ulangan ko'rinsa ham.
static const uint32_t NTP_SYNC_TIMEOUT_MS = 15000;
// 2024-01-01 UTC dan oldingi vaqt = hali NTP bilan sinxronlanmagan degani.
static const time_t NTP_SANE_EPOCH = 1704067200;

// ---- Zero-touch provisioning (qurilma kashf qilish/biriktirish) ----
// Qurilma dashboard'da hali biriktirilmagan bo'lsa, config.h'dagi qo'lda
// kiritiladigan DEVICE_ID/DEVICE_KEY o'rniga apparat chip ID'sidan
// (ESP.getEfuseMac() — har bir ESP32 chip'da noyob, qo'lda kiritish shart
// emas) foydalanib serverga muntazam avtorizatsiyasiz "men shu yerdaman"
// (announce) so'rovi yuboradi. Superadmin dashboard'da "Bog'lash" tugmasini
// bosgach, KEYINGI announce javobida device_id+device_key qaytadi — shu
// NVS (flash) xotirasiga saqlanadi va qurilma qayta yuklanmasdan asosiy
// (avtorizatsiyali) rejimga o'tadi.
static const char *PROVISION_NVS_NAMESPACE = "nursecall";
static const char *ANNOUNCE_PATH = "/api/v1/devices/announce";
// 10s: server /announce'ni IP bo'yicha 20 so'rov/daqiqa bilan cheklaydi. 5s'da
// bitta qurilma 12/daqiqa yuborardi -- bitta klinika tarmog'idan (bitta tashqi
// IP) ikkita yangi ESP32 birga yoqilsa, 429 olib ro'yxatda chiqmay qolardi.
static const uint32_t ANNOUNCE_INTERVAL_MS = 10000;
// 429 (juda ko'p so'rov) olinganda keyingi urinish shuncha kutadi.
static const uint32_t ANNOUNCE_BACKOFF_MS = 60000;
// Server kalitni ketma-ket shuncha marta rad etsa (401), qurilma o'chirilgan
// yoki qayta biriktirilishi kerak deb hisoblanadi va announce ham yuboriladi
// (pastdagi g_keyRejectedCount izohiga qarang). Heartbeat har 60s -- ~3 daqiqa.
static const uint8_t KEY_REJECTED_THRESHOLD = 3;

static char g_chipId[13] = {0};    // 12 xonali kichik-harfli hex + '\0'
static String g_provisioningSecret;
static String g_deviceId;          // asosiy rejimda ishlatiladigan device_id
static String g_deviceKey;         // asosiy rejimda ishlatiladigan device_key
// volatile: networkTask (core 0) yozadi, loop() (core 1) ham o'qiydi.
static volatile bool g_provisioned = false; // true => asosiy (avtorizatsiyali) rejim
// g_deviceId/g_deviceKey String'larini himoyalaydi: pollAnnounce (core 0) kalit
// almashganda ularni qayta yozadi, makePressId (core 1) esa shu paytda
// g_deviceId.c_str() ni o'qiyotgan bo'lishi mumkin — himoyasiz bu bo'shatilgan
// buferni o'qish edi. Qolgan barcha o'quvchilar yozuvchi bilan bir taskda
// (networkTask), ularga qulf kerak emas.
static SemaphoreHandle_t g_credMutex = nullptr;
// Server shu qurilmaning kalitini ketma-ket necha marta rad etdi (401).
//
// Eng ko'p uchraydigan "yangi qurilma chiqmayapti" holati: qurilma oldin
// biriktirilgan, keyin dashboard'da o'chirilgan, so'ng qayta flash qilingan.
// Oddiy `pio run -t upload` NVS'ni o'chirmaydi, shuning uchun eski
// device_id/device_key saqlanib qoladi -- qurilma to'g'ri asosiy rejimga
// o'tadi, server esa har so'rovni 401 bilan qaytaradi va qurilma hech qachon
// announce yubormaydi, ya'ni "yangi qurilmalar" ro'yxatida chiqmaydi.
//
// Endi kalit doimiy rad etilsa, qurilma announce'ni ham yuboradi. Eski kalit
// O'CHIRILMAYDI: server vaqtincha xato qilgan bo'lsa ham hech narsa yo'qolmaydi,
// faqat dashboard'da qayta biriktirilsa yangi kalit olinadi.
static uint8_t g_keyRejectedCount = 0;

RCSwitch mySwitch = RCSwitch();

// EV1527 tipidagi kodlar odatda 24 bit uzunlikda bo'ladi.
static const unsigned int EV1527_BIT_LENGTH = 24;

// ---- Debounce: kod boyicha kichik jadval ----
// Bitta o'zgaruvchi yetmaydi: ikki bemor BIR VAQTDA bossa, kadrlar A,B,A,B
// bo'lib almashib keladi va "oxirgi kod" debounce'i har kadrda yangi kod
// ko'rib, hammasini o'tkazib yuborar edi. 4 ta oxirgi kod eslab qolinadi.
struct DebounceEntry {
  unsigned long code;
  unsigned long lastSentAtMs;
};
static const size_t DEBOUNCE_TABLE_SIZE = 4;
static DebounceEntry debounceTable[DEBOUNCE_TABLE_SIZE] = {};

// ---- loop -> networkTask navbati ----
// press_id: "<DEVICE_ID>-<random8hex><millis8hex>" — server uchun idempotensiya kaliti.
struct QueuedPress {
  unsigned long code;
  char pressId[48];
};
// makePressId() "<device_id>-<8hex><8hex>\0" formatini pressId[48] ga yozadi:
// device_id_len + 1 + 8 + 8 + 1 <= 48 => device_id_len <= 30. Bir bayt zaxira
// bilan 29 -- undan uzun device_id snprintf tomonidan jimgina kesilib,
// press_id'ning noyoblik kafolatini zaiflashtiradi.
static const size_t MAX_DEVICE_ID_LEN = 29;
// 16 -> 48: bitta yuborish urinishi ~10s cho'zilishi mumkin (5s connect + 5s
// read), shu oraliqda ko'p bemor bir vaqtda bossa navbat to'lib, eng yangi
// bosishlar jimgina tashlab yuborilardi. Kattaroq chuqurlik bu holatni deyarli
// yo'qqa chiqaradi (48 ta struct ~2.5KB — ESP32 uchun arzimas xotira narxi).
static const int CALL_QUEUE_DEPTH = 48;
static QueueHandle_t callQueue = nullptr;

// pollAnnounce() (networkTask, core 0) qurilma biriktirilganda RF interruptni
// to'g'ridan-to'g'ri o'zi yoqmaydi -- shu bayroqni ko'taradi, uni faqat loop()
// (core 1) ko'rib mySwitch.enableReceive() chaqiradi. attachInterrupt() qaysi
// core'dan chaqirilsa, RF ISR o'sha core'ga bog'lanib qoladi; buni networkTask'dan
// chaqirish RF qabulni core 0'dagi bloklovchi HTTPS ishlariga bog'lab qo'yardi --
// fayl boshidagi ikki-core arxitektura kafolatini buzardi.
static volatile bool g_needsEnableReceive = false;

// Serverga yuborish natijasi: qayta urinishga arziydimi yoki yo'qmi.
// 401 (kalit noto'g'ri) va 404 (kod noma'lum) — doimiy xatolar; tarmoq
// xatosi, 5xx, 429 (rate limit) va 408 (timeout) — vaqtincha.
enum SendResult {
  SEND_OK,
  SEND_RETRYABLE,
  SEND_PERMANENT,
};

// Offline retry-navbat (faqat networkTask ichida ishlatiladi): tarmoq
// uzilganda yoki server vaqtincha xato qaytarganda chaqiruv yo'qolmasligi
// uchun shu ring bufferda saqlanadi. press_id saqlanib qolgani uchun kech
// yetib borgan retry serverda dublikat chaqiruv yaratmaydi.
struct PendingCall {
  unsigned long code;
  char pressId[48];
  unsigned long firstAttemptMs;
  // Haqiqiy vaqt (NTP). millis() qayta yuklanishda noldan boshlanadi, shuning
  // uchun NVS'dan tiklangan chaqiruvning yoshini faqat shu orqali bilish mumkin.
  // 0 == bosilgan paytda soat hali sinxronlanmagan edi.
  uint32_t firstAttemptEpoch;
  uint8_t attempts;
  // false == NVS'dan tiklangan va haqiqiy yoshi hali aniqlanmagan (soat
  // sinxronlanmagan): firstAttemptMs vaqtincha "shu boot vaqti" bo'lib turadi.
  bool ageKnown;
  // Shu yozuv necha marta qayta yuklanishdan keyin NVS'dan tiklangan.
  uint8_t restores;
};
// 8 -> 32: bir necha daqiqalik tarmoq uzilishida 8+ bemor chaqirsa, eng eski
// (ehtimol eng shoshilinch) chaqiruv navbatga yangi joy ochish uchun jimgina
// tashlab yuborilardi. Kattaroq chuqurlik buni deyarli yo'qqa chiqaradi.
static const size_t PENDING_QUEUE_SIZE = 32;
static PendingCall pendingQueue[PENDING_QUEUE_SIZE];
static size_t pendingHead = 0;  // eng eski yozuv indeksi
static size_t pendingCount = 0;

// Navbat NVS'ga ham yoziladi. Avval u faqat RAM'da edi: tarmoq uzilgan paytda
// qurilma qayta yuklansa (WiFi stack qotib watchdog otsa yoki tok o'chsa --
// ikkalasi ham aynan uzilish paytida bo'ladigan narsa), navbatdagi har bir
// bemor chaqiruvi izsiz yo'qolardi.
//
// Bosilish serverga BIRINCHI yuborish urinishidan OLDIN yoziladi (avval faqat
// birinchi urinish muvaffaqiyatsiz bo'lgandan keyin yozilardi — urinish paytida
// qayta yuklansa chaqiruv yo'qolardi). Flash eskirishi: har bosilishga ikki
// kichik yozuv (qo'shish + o'chirish); qayta urinishlarda hech narsa yozilmaydi.
// NVS yozuvlarni sahifalar bo'ylab taqsimlaydi, kuniga yuzlab bosilish ham
// flash resursidan o'nlab yillar past.
static const char *PENDING_NVS_KEY = "pending2";
// Eski format (restores maydonisiz). Firmware yangilangandan keyingi birinchi
// bootda o'qilib, yangi kalitga ko'chiriladi.
static const char *PENDING_NVS_KEY_LEGACY = "pending";
struct LegacyStoredPending {
  uint32_t code;
  uint32_t firstAttemptEpoch;
  char pressId[48];
};
struct StoredPending {
  uint32_t code;
  uint32_t firstAttemptEpoch;
  char pressId[48];
  uint8_t restores;
  // Yoshi hali soat bo'yicha aniqlanmagan yozuv shu paytgacha necha soniya
  // "yashagan" (qurilma ishlab turgan vaqt, barcha bootlar bo'yicha yig'indi).
  // restores'dan keyingi tekislash (padding) baytlarida turadi — struct hajmi
  // o'zgarmaydi, eski yozuvlarda 0 bo'lib o'qiladi.
  uint16_t usedSec;
};
// usedSec padding ichida turishi va NVS blob formati o'zgarmasligi kafolati.
static_assert(sizeof(StoredPending) == 60, "StoredPending NVS formati o'zgardi — yangi NVS kaliti kerak");
// Yoshi soat bo'yicha noma'lum yozuv abadiy yashab qolmasligi va juda kech
// "yangi chaqiruv" bo'lib yetib bormasligi uchun:
//  (1) ishlagan vaqt bootlar bo'yicha YIG'ILADI (usedSec): yozuv jami
//      PENDING_MAX_AGE_MS ishlagandan keyin tashlanadi — har bootda yangidan
//      30 daqiqa emas. Yig'indi NVS'ga navbat o'zgarganda va uzilish paytida
//      har PENDING_UPTIME_SAVE_INTERVAL_MS'da yoziladi, shuning uchun to'satdan
//      o'chishda eng ko'pi shu interval hisobdan tushib qoladi.
//  (2) bosilganda ham soat yo'q bo'lgan (firstAttemptEpoch == 0) yozuv shuncha
//      marta qayta yuklanishdan omon chiqqan bo'lsa, keyingi bootda
//      tiklanmaydi — (1) dagi tushib qolgan intervallar yig'ilib ketmasin.
//      Vaqti ma'lum yozuvlarga bu chegara QO'LLANMAYDI: ularning haqiqiy yoshi
//      soat kelishi bilan aniq hisoblanadi (30 daqiqalik qoida).
static const uint8_t PENDING_MAX_RESTORES = 3;
static const unsigned long PENDING_UPTIME_SAVE_INTERVAL_MS = 5UL * 60UL * 1000UL;
static unsigned long g_lastPendingSaveMs = 0;

// ---- HTTPS doimiy ishlamay qolsa o'z-o'zini tiklash ----
// WiFi ulangan, lekin HTTPS ketma-ket shuncha marta VA shuncha vaqt davomida
// tarmoq/TLS darajasida muvaffaqiyatsiz bo'lsa (qotgan WiFi/DNS/TLS stack,
// SNTP boshlanmay qolgan), qurilma o'zini qayta yuklaydi. Kutish har qayta
// yuklashda ikki baravar uzayadi (10 -> 20 -> 40 -> 80 -> 160 daqiqa), shuning
// uchun server haqiqatan ham uzoq vaqt o'chiq bo'lsa reboot-loop bo'lmaydi.
// Navbat NVS'da, qayta yuklash uni yo'qotmaydi. Daraja RTC xotirada saqlanadi
// (dasturiy reset'dan omon chiqadi, tok o'chsa nolga qaytadi) va birinchi
// muvaffaqiyatli HTTPS javobida nolga tushadi.
static const uint16_t HTTPS_FAIL_RESTART_MIN_COUNT = 10;
static const unsigned long HTTPS_FAIL_RESTART_BASE_MS = 10UL * 60UL * 1000UL;
static const uint32_t HTTPS_FAIL_RESTART_MAX_LEVEL = 4;
static const uint32_t RESTART_BACKOFF_MAGIC = 0x4E43424BUL; // "NCBK"
struct RestartBackoff {
  uint32_t magic;
  uint32_t level;
};
static RTC_NOINIT_ATTR RestartBackoff g_restartBackoff;
static uint16_t g_httpsFailCount = 0;
static unsigned long g_httpsFailingSinceMs = 0;

// WiFiManager faqat networkTask (core 0) ichida ishlatiladi. Global obyekt
// emas, ko'rsatkich: konstruktori WiFi/Arduino tayyor bo'lgandan keyin ishlasin.
static WiFiManager *g_wm = nullptr;

// Tarmoq qaytganda navbat bitta o'tishda shuncha chaqiruvgacha bo'shatiladi.
// Avval har RETRY_INTERVAL_MS'da faqat bittasi yuborilardi: uzilish paytida
// 10 bemor chaqirgan bo'lsa, oxirgisi tarmoq tiklangandan keyin ham ~50
// soniya kutardi.
static const int PENDING_DRAIN_PER_PASS = 8;

void checkWiFiFactoryReset();
void startWiFi();
void tryConnectOrOpenPortal();
bool serviceWiFi();
String setupApName();
void ensureWiFiConnected();
void noteHttpsOutcome(bool transportOk);
void maybeRestartOnHttpsFailure();
void syncTimeWithNtp();
String readCappedResponse(HTTPClient &http);
void computeChipId();
void loadProvisioningState();
void clearProvisioningState();
void pollAnnounce(unsigned long nowMs);
bool isDuplicate(unsigned long code, unsigned long nowMs);
void makePressId(char *out, size_t outSize);
void networkTask(void *arg);
SendResult sendCallToServer(unsigned long code, const char *pressId);
void maybeSendHeartbeat(unsigned long nowMs);
void sendHeartbeat();
void noteKeyRejected();
void addPending(unsigned long code, const char *pressId);
void removePendingAt(size_t logicalIdx);
void dequeuePending();
void resolvePendingAges(unsigned long nowMs);
void processPendingQueue(unsigned long nowMs);
void savePendingQueue();
void loadPendingQueue();
uint32_t saneEpochNow();

void setup() {
  Serial.begin(115200);
  delay(200);
  Serial.println();
  Serial.println("=== Nurse-call ESP32 firmware boshlanmoqda ===");

  computeChipId();
  Serial.printf("Chip ID: %s\n", g_chipId);

  // Factory reset tekshiruvi watchdog yoqilishidan OLDIN — tugma 5 soniya
  // ushlab turilganda watchdog aralashmasligi uchun.
  pinMode(BOOT_BUTTON_PIN, INPUT_PULLUP);
  checkWiFiFactoryReset();

  // Parol WPA2 talabidan qisqa bo'lsa WiFiManager portalni OCHIQ (parolsiz) AP
  // qilib ochadi — buni kompilyatsiya paytida ushlaymiz.
  static_assert(sizeof(SETUP_AP_PASSWORD) - 1 >= 8, "SETUP_AP_PASSWORD kamida 8 belgi bo'lishi kerak");

  if (g_restartBackoff.magic != RESTART_BACKOFF_MAGIC) {
    g_restartBackoff.magic = RESTART_BACKOFF_MAGIC;
    g_restartBackoff.level = 0;
  }

  g_credMutex = xSemaphoreCreateMutex();

  WiFi.mode(WIFI_STA); // Enable the radio entropy source before generating bootstrap secrets.
  loadProvisioningState();
  if (g_provisioned) {
    Serial.printf("Device ID: %s (asosiy rejim)\n", g_deviceId.c_str());
  } else {
    Serial.println("Qurilma hali biriktirilmagan — kutish rejimida (announce) ishga tushmoqda...");
  }

  esp_task_wdt_init(WDT_TIMEOUT_SEC, true);
  esp_task_wdt_add(NULL);

  // Soat hali sinxronlanmagan (WiFi ham yo'q) — tiklangan chaqiruvlar yoshi
  // keyinroq, NTP kelganda aniqlanadi (resolvePendingAges).
  if (g_provisioned) loadPendingQueue();

  callQueue = xQueueCreate(CALL_QUEUE_DEPTH, sizeof(QueuedPress));

  // RF qabul WiFi'dan OLDIN yoqiladi. Avval bu connectToWiFi()'dan keyin edi:
  // boot paytida WiFi yo'q bo'lsa (tok o'chib yondi, router hali ko'tarilmagan)
  // qurilma 180 soniya portalda turib, shu vaqt ichidagi barcha bosilishlarni
  // umuman eshitmas edi — navbatga ham tushmasdi.
  if (g_provisioned) {
    mySwitch.enableReceive(RF_RECEIVER_PIN);
    Serial.printf("RF receiver GPIO%d pinda tinglanmoqda...\n", RF_RECEIVER_PIN);
  } else {
    // Hali qaysi xonaga tegishli ekani noma'lum — RF signal shu bosqichda
    // qabul qilinmaydi. Qurilma biriktirilgach (pollAnnounce ichida)
    // enableReceive() chaqiriladi.
    Serial.println("RF receiver hali YOQILMAGAN — qurilma dashboard'da biriktirilishini kutmoqda.");
  }

  // Tarmoq ishlari core 0'da (WiFi stack ham shu yerda), loop() core 1'da qoladi.
  // WiFi ulanishi, captive-portal va NTP ham shu task ichida — setup()/loop()
  // ularni hech qachon kutmaydi.
  xTaskCreatePinnedToCore(networkTask, "network", 8192, nullptr, 1, nullptr, 0);
}

void loop() {
  esp_task_wdt_reset();

  // Qurilma zero-touch orqali endigina biriktirilgan bo'lsa: RF interruptni
  // shu (core 1) core'dan o'zimiz yoqamiz, networkTask (core 0) emas -- shu
  // fayl boshidagi ikki-core arxitektura kafolatini saqlab qolish uchun.
  if (g_needsEnableReceive) {
    g_needsEnableReceive = false;
    mySwitch.enableReceive(RF_RECEIVER_PIN);
    Serial.printf("RF receiver GPIO%d pinda tinglanmoqda...\n", RF_RECEIVER_PIN);
  }

  if (mySwitch.available()) {
    unsigned long code = mySwitch.getReceivedValue();
    unsigned int bitLength = mySwitch.getReceivedBitlength();
    unsigned int protocol = mySwitch.getReceivedProtocol();

    mySwitch.resetAvailable();

    if (code == 0) {
      // getReceivedValue() 0 qaytarsa, dekodlashda xatolik bo'lgan (noise).
      Serial.println("RF signal qabul qilindi, lekin dekodlab bo'lmadi (shovqin?). O'tkazib yuborildi.");
      return;
    }

    if (bitLength != EV1527_BIT_LENGTH) {
      Serial.printf("Kutilmagan bit uzunligi (%u), EV1527 (%u) emas deb hisoblab o'tkazib yuborildi.\n",
                    bitLength, EV1527_BIT_LENGTH);
      return;
    }

    unsigned long nowMs = millis();
    if (isDuplicate(code, nowMs)) {
      return;  // takroriy kadr — jimgina tashlab yuboriladi (log ham shart emas, sekundiga o'nlab keladi)
    }

    Serial.printf("RF signal: code=%lu, bitLength=%u, protocol=%u\n", code, bitLength, protocol);

    QueuedPress press;
    press.code = code;
    makePressId(press.pressId, sizeof(press.pressId));

    // 0 timeout o'rniga qisqa (50ms) chegaralangan kutish: navbat 48 chuqurlikda
    // deyarli hech qachon to'lmaydi, lekin to'lib qolgan nodir holatda ham
    // networkTask'ga bitta slot bo'shatishga ozgina imkon beradi -- signalni
    // darhol tashlab yuborishdan ko'ra xavfsizroq. RCSwitch bitta dekodlangan
    // qiymatni ISR darajasida saqlaydi, shuning uchun 50ms bu buferni yo'qotish
    // xavfini sezilarli darajada oshirmaydi.
    if (xQueueSend(callQueue, &press, pdMS_TO_TICKS(50)) != pdTRUE) {
      Serial.println("OGOHLANTIRISH: chaqiruv navbati to'la, signal tashlab yuborildi!");
    }
  }
}

// Startup'dan keyin BOOT tugmasi (GPIO0) 5 soniya uzluksiz bosib turilsa,
// saqlangan WiFi sozlamalarini o'chiradi va qayta yuklanadi — keyingi bootda
// captive-portal ochiladi. O'rnatuvchilar uchun: qurilmani boshqa klinika
// tarmog'iga ko'chirishda kompyuter/flash kerak emas.
void checkWiFiFactoryReset() {
  if (digitalRead(BOOT_BUTTON_PIN) != LOW) {
    return;
  }

  Serial.println("BOOT tugmasi bosilgan — WiFi sozlamalarini o'chirish uchun 5 soniya ushlab turing...");
  unsigned long heldSinceMs = millis();
  while (digitalRead(BOOT_BUTTON_PIN) == LOW) {
    delay(50);
    if (millis() - heldSinceMs >= FACTORY_RESET_HOLD_MS) {
      Serial.println("WiFi sozlamalari o'chirildi (factory reset).");
      WiFiManager wm;
      wm.resetSettings();
      // Qurilma biriktiruvini (device_id/device_key) ham tozalaymiz —
      // qurilma boshqa klinikaga ko'chirilganda qayta "kutish rejimi"ga
      // (announce) tushishi uchun.
      clearProvisioningState();
      Serial.println("Qurilma biriktiruvi (device_id/device_key) ham tozalandi.");
      // MUHIM: GPIO0 — strapping pin. Tugma hali bosib turilganda restart
      // qilinsa, chip ROM download rejimiga tushib "o'lik" ko'rinadi.
      // Shuning uchun avval tugma qo'yib yuborilishini kutamiz.
      Serial.println("Endi BOOT tugmasini QO'YIB YUBORING — qurilma qayta yuklanadi...");
      while (digitalRead(BOOT_BUTTON_PIN) == LOW) {
        delay(50);
      }
      delay(200);
      ESP.restart();
    }
  }
  Serial.println("BOOT tugmasi 5 soniyadan oldin qo'yib yuborildi, WiFi reset bekor qilindi.");
}

// Sozlash AP'sining nomi. Har qurilmada NOYOB bo'lishi shart: tok o'chib
// yonganda bir nechta qabul qilgich bir vaqtda portal ochsa, bir xil SSID
// ostida qaysi biri sozlanayotganini ajratib bo'lmaydi. Shuning uchun
// SETUP_AP_NAME to'ldirilgan bo'lsa ham oxiriga chip ID'ning so'nggi 4 belgisi
// qo'shiladi; bo'sh bo'lsa "NurseCall-<device_id yoki chip ID>".
String setupApName() {
  if (strlen(SETUP_AP_NAME) > 0) {
    // SSID eng ko'pi 32 belgi: nom 27 gacha kesiladi + "-" + 4 belgi.
    String base = String(SETUP_AP_NAME).substring(0, 27);
    return base + "-" + String(g_chipId).substring(8);
  }
  String raw = String("NurseCall-") + (g_provisioned ? g_deviceId : String(g_chipId));
  return raw.substring(0, 32);
}

// networkTask boshida bir marta chaqiriladi. WiFiManager BLOKLAMAYDIGAN rejimda:
// saqlangan sozlamalar bilan ulana olmasa captive-portal ochadi va darhol
// qaytadi — portal serviceWiFi() ichidagi process() orqali xizmat qilinadi.
void startWiFi() {
  g_wm = new WiFiManager();
  g_wm->setConfigPortalBlocking(false);
  g_wm->setConnectTimeout(WIFI_CONNECT_TIMEOUT_SEC);
  if (strcmp(SETUP_AP_PASSWORD, "CHANGE-ME-setup-password") == 0) {
    Serial.println("OGOHLANTIRISH: SETUP_AP_PASSWORD config.h.example'dagi namuna qiymatida qolgan — "
                   "ishlab chiqarish qurilmasiga flash qilishdan oldin o'zgartiring.");
  }
  tryConnectOrOpenPortal();
}

// Saqlangan sozlamalar bilan ulanishga urinadi (eng ko'pi
// WIFI_CONNECT_TIMEOUT_SEC bloklaydi — WDT'dan kichik); ulanmasa portal ochadi.
void tryConnectOrOpenPortal() {
  g_wm->setConfigPortalTimeout(g_wm->getWiFiIsSaved() ? PORTAL_TIMEOUT_SAVED_SEC : PORTAL_TIMEOUT_SEC);

  String apName = setupApName();
  Serial.printf("WiFi'ga ulanmoqda (saqlangan sozlamalar; bo'lmasa portal: %s)...\n", apName.c_str());

  esp_task_wdt_reset();
  bool connected = g_wm->autoConnect(apName.c_str(), SETUP_AP_PASSWORD);
  esp_task_wdt_reset();

  if (connected) {
    Serial.printf("WiFi ulandi. IP manzil: %s\n", WiFi.localIP().toString().c_str());
  } else {
    Serial.println("WiFi'ga ulanib bo'lmadi — sozlash portali ochiq. RF qabul va navbat ishlab turibdi.");
  }
}

// networkTask'ning har aylanishida chaqiriladi: portalga xizmat qiladi, portal
// vaqti tugasa saqlangan tarmoqqa qayta urinadi, WiFi birinchi marta ulanganda
// NTP'ni boshlaydi, ish paytida uzilsa reconnect qiladi. Portal ochiq bo'lsa
// true qaytaradi (chaqiruvchi shunda aylanishni tezlashtiradi — portal sahifasi
// sekin ochilmasligi uchun).
bool serviceWiFi() {
  static bool timeConfigured = false;

  if (g_wm->getConfigPortalActive()) {
    // DNS + HTTP so'rovlari; vaqt tugagan bo'lsa portalni o'zi yopadi.
    // O'rnatuvchi sozlamani saqlasa, shu yerda ulanadi.
    g_wm->process();
    esp_task_wdt_reset();
    if (g_wm->getConfigPortalActive()) {
      // Portal ochilganda WiFiManager STA'ni o'chiradi (ulanmagan STA kanal
      // skanerlab, sozlash AP'sini javobsiz qilib qo'yadi). O'rnatuvchi
      // noto'g'ri parol saqlasa, ulanish urinishi STA'ni qayta yoqadi va
      // bloklamaydigan rejimda kutubxona uni o'chirmaydi (bloklovchi rejimda
      // o'chiradi). Shu yerda o'sha ishni o'zimiz qilamiz: process() ulanish
      // urinishi tugagandan keyingina qaytadi, demak "portal ochiq + STA yoqiq
      // + ulanmagan" == saqlash muvaffaqiyatsiz bo'ldi.
      if ((WiFi.getMode() & WIFI_MODE_STA) && WiFi.status() != WL_CONNECTED) {
        Serial.println("Portal: kiritilgan WiFi'ga ulanib bo'lmadi — AP barqaror turishi uchun STA o'chirildi. "
                       "Portalda qayta urinib ko'ring.");
        WiFi.disconnect();
        WiFi.enableSTA(false);
      }
      return true;
    }
    if (WiFi.status() != WL_CONNECTED) {
      Serial.println("Portal vaqti tugadi, saqlangan WiFi sozlamalari bilan qayta urinilmoqda...");
      tryConnectOrOpenPortal();
      return g_wm->getConfigPortalActive();
    }
    Serial.printf("WiFi ulandi. IP manzil: %s\n", WiFi.localIP().toString().c_str());
  }

  if (WiFi.status() == WL_CONNECTED) {
    static unsigned long lastNtpKickMs = 0;
    if (!timeConfigured) {
      timeConfigured = true;
      lastNtpKickMs = millis();
      syncTimeWithNtp();
    } else if (time(nullptr) < NTP_SANE_EPOCH && (millis() - lastNtpKickMs >= 60000UL)) {
      // Initial NTP attempt timed out (e.g. WAN came up after WiFi): re-arm SNTP
      // non-blockingly so TLS verification recovers without waiting for a reboot.
      lastNtpKickMs = millis();
      configTime(0, 0, "pool.ntp.org", "time.google.com");
    }
    return false;
  }

  // WiFi yo'q paytdagi HTTPS xatolari "qotgan stack" belgisi emas.
  g_httpsFailCount = 0;
  ensureWiFiConnected();
  return false;
}

// WiFi ulangandan keyin, birinchi HTTPS chaqiruvdan OLDIN vaqtni NTP orqali
// sinxronlaydi -- aks holda TLS sertifikat tekshiruvi ~1970 yildagi soatga
// solishtirib "hali yaroqli emas" deb abadiy rad etadi. Timeout bilan
// chegaralangan: NTP portlari klinika tarmog'ida bloklangan bo'lsa ham qurilma
// abadiy osilib qolmaydi -- shunchaki ogohlantirib davom etadi (keyingi HTTPS
// chaqiruvlar muvaffaqiyatsiz bo'lib, odatdagi retry-navbat orqali qayta uriniladi).
// SNTP fonda urinishda davom etadi. networkTask ichida chaqiriladi (WiFi
// birinchi marta ulanganda) — RF qabulni kutdirmaydi.
void syncTimeWithNtp() {
  configTime(0, 0, "pool.ntp.org", "time.google.com");
  Serial.print("NTP orqali vaqt sinxronlanmoqda");

  unsigned long startMs = millis();
  while (time(nullptr) < NTP_SANE_EPOCH) {
    esp_task_wdt_reset();
    if (millis() - startMs > NTP_SYNC_TIMEOUT_MS) {
      Serial.println("\nOGOHLANTIRISH: NTP vaqt sinxronizatsiyasi vaqti tugadi -- TLS chaqiruvlar muvaffaqiyatsiz bo'lishi mumkin.");
      return;
    }
    delay(250);
    Serial.print(".");
  }

  time_t now = time(nullptr);
  Serial.printf("\nVaqt sinxronlandi: %s", ctime(&now));
}

// serviceWiFi() ichidan (networkTask) chaqiriladi: agar WiFi uzilib qolgan
// bo'lsa, qayta ulanishga harakat qiladi. Interval 15s — sekin DHCP'li klinika tarmoqlarida har 5s
// reconnect chaqirish hali tugamagan assotsiatsiyani uzib, qurilmani abadiy
// "ulanmoqda" holatida qoldirishi mumkin edi. Sozlamalar NVS'da saqlangani
// uchun WiFi.reconnect() yetarli — SSID/parol keraksiz.
void ensureWiFiConnected() {
  static unsigned long lastReconnectAttemptMs = 0;
  const unsigned long RECONNECT_INTERVAL_MS = 15000;

  if (WiFi.status() == WL_CONNECTED) {
    return;
  }

  unsigned long nowMs = millis();
  if (nowMs - lastReconnectAttemptMs < RECONNECT_INTERVAL_MS) {
    return;
  }
  lastReconnectAttemptMs = nowMs;

  Serial.println("WiFi ulanishi uzilgan, qayta ulanishga harakat qilinmoqda...");
  WiFi.reconnect();
}

// ESP32 chip'ning 48-bitli noyob apparat MAC'idan (ESP.getEfuseMac()) 12
// xonali kichik-harfli hex ID yasaydi. Har bir ESP32 chip'da o'zi noyob —
// hech qanday qo'lda kiritish yoki flash paytida sozlash shart emas.
void computeChipId() {
  uint64_t mac = ESP.getEfuseMac();
  uint32_t hi = (uint32_t)((mac >> 32) & 0xFFFFULL);
  uint32_t lo = (uint32_t)(mac & 0xFFFFFFFFULL);
  snprintf(g_chipId, sizeof(g_chipId), "%04x%08x", (unsigned)hi, (unsigned)lo);
}

// Provisioning holatini aniqlaydi:
//   1) NVS'da saqlangan device_id+device_key bo'lsa (oldin announce orqali
//      biriktirilgan) — ular ishlatiladi.
//   2) Bo'lmasa, config.h'dagi qo'lda kiritilgan DEVICE_ID/DEVICE_KEY
//      (bo'sh bo'lmasa) — eski, qo'lda-sozlangan qurilmalar bilan orqaga
//      moslik uchun fallback.
//   3) Ikkalasi ham bo'sh bo'lsa — qurilma "kutish rejimi"da (announce)
//      qoladi, g_provisioned false bo'lib qoladi.
void loadProvisioningState() {
  Preferences prefs;
  prefs.begin(PROVISION_NVS_NAMESPACE, false);
  g_provisioningSecret = prefs.getString("bootstrap", "");
  if (g_provisioningSecret.length() != 64) {
    char secret[65];
    for (size_t i = 0; i < 8; ++i) snprintf(secret + i * 8, 9, "%08x", (unsigned)esp_random());
    g_provisioningSecret = secret;
    prefs.putString("bootstrap", g_provisioningSecret);
  }
  unsigned char digest[32];
  mbedtls_sha256_ret((const unsigned char *)g_provisioningSecret.c_str(), 64, digest, 0);
  char pairingCode[13];
  for (size_t i = 0; i < 6; ++i) snprintf(pairingCode + i * 2, 3, "%02x", digest[i]);
  Serial.printf("Biriktirish kodi: %s (administratorga kiriting)\n", pairingCode);
  String storedId = prefs.getString("device_id", "");
  String storedKey = prefs.getString("device_key", "");
  prefs.end();

  if (storedId.length() > 0 && storedKey.length() > 0) {
    g_deviceId = storedId;
    g_deviceKey = storedKey;
    g_provisioned = true;
    return;
  }

  if (strlen(DEVICE_ID) > 0 && strlen(DEVICE_KEY) > 0) {
    g_deviceId = DEVICE_ID;
    g_deviceKey = DEVICE_KEY;
    g_provisioned = true;
    return;
  }

  g_provisioned = false;
}

// Factory reset paytida (checkWiFiFactoryReset) WiFi sozlamalari bilan
// birga chaqiriladi — qurilma biriktiruvini butunlay o'chiradi.
void clearProvisioningState() {
  Preferences prefs;
  prefs.begin(PROVISION_NVS_NAMESPACE, false);
  prefs.remove("device_id");
  prefs.remove("device_key"); // Preserve the bootstrap identity across WiFi/factory reset.
  // Yuborilmagan chaqiruvlar navbati ham: ular OLDINGI klinikaning tugmalariga
  // tegishli, yangi biriktiruvdan keyin yangi kalit bilan qayta yuborilmasligi kerak.
  prefs.remove(PENDING_NVS_KEY);
  prefs.remove(PENDING_NVS_KEY_LEGACY);
  prefs.end();
}

// "Kutish rejimi"da (hali biriktirilmagan, g_provisioned == false) har
// ANNOUNCE_INTERVAL_MS'da avtorizatsiyasiz "men shu yerdaman" so'rovi
// yuboradi. Superadmin dashboard'da "Bog'lash" tugmasini bosgach, KEYINGI
// javobda device_id+device_key qaytadi — shu yerda NVS'ga saqlanadi va
// qurilma qayta yuklanmasdan asosiy rejimga o'tadi (mySwitch.enableReceive
// shu yerdan chaqiriladi).
void pollAnnounce(unsigned long nowMs) {
  static unsigned long lastAnnounceMs = 0;
  static uint32_t waitMs = 0; // birinchi announce darhol
  if (nowMs - lastAnnounceMs < waitMs) {
    return;
  }
  lastAnnounceMs = nowMs;
  waitMs = ANNOUNCE_INTERVAL_MS;

  if (WiFi.status() != WL_CONNECTED) {
    return;
  }

  WiFiClientSecure secureClient;
  secureClient.setCACert(LETSENCRYPT_ROOT_CA);
  secureClient.setHandshakeTimeout(TLS_HANDSHAKE_TIMEOUT_SEC);

  HTTPClient http;
  String url = String("https://") + SERVER_HOST + ":" + String(SERVER_PORT) + ANNOUNCE_PATH;
  http.begin(secureClient, url);
  http.setConnectTimeout(5000);
  http.setTimeout(5000);
  http.addHeader("Content-Type", "application/json");

  JsonDocument doc;
  doc["chip_id"] = g_chipId;
  doc["provisioning_secret"] = g_provisioningSecret;
  String body;
  serializeJson(doc, body);

  // Tana logga yozilmaydi: unda provisioning_secret bor, u esa qurilmani
  // biriktirish huquqini beradi. Serial portga ulangan har kim uni ko'rardi.
  Serial.printf("Announce: POST %s (chip_id=%s)\n", url.c_str(), g_chipId);
  int httpCode = http.POST(body);
  noteHttpsOutcome(httpCode > 0);

  if (httpCode <= 0) {
    Serial.printf("Announce so'rovi muvaffaqiyatsiz, xatolik: %s\n", http.errorToString(httpCode).c_str());
    if (time(nullptr) < NTP_SANE_EPOCH) {
      // Eng ko'p sabab: soat sinxronlanmagan, TLS sertifikatni rad etadi.
      Serial.println("  Sabab: soat hali sinxronlanmagan (NTP 123/UDP port tarmoqda yopiq bo'lishi mumkin).");
    }
    http.end();
    return;
  }

  String response = readCappedResponse(http);
  http.end();

  if (httpCode != 200) {
    Serial.printf("Announce kutilmagan javob kodi (%d): %s\n", httpCode, response.c_str());
    // Har bir kod uchun -- nima uchun dashboard'da chiqmayotgani va nima qilish kerakligi.
    if (httpCode == 403) {
      Serial.println("  Sabab: bu chip serverda BOSHQA biriktirish siri bilan yozilgan (qurilma flash'i to'liq");
      Serial.println("  o'chirilgan, NVS'dagi sir yangilangan). Eski yozuv 24 soat ko'rinmasa o'zi o'chadi;");
      Serial.println("  tezroq kerak bo'lsa, serverdagi discovered_devices jadvalidan shu chip_id'ni o'chiring.");
    } else if (httpCode == 422) {
      Serial.println("  Sabab: firmware va server versiyalari mos emas -- ikkalasini ham oxirgi main'dan yangilang.");
    } else if (httpCode == 429) {
      Serial.println("  Sabab: shu tarmoqdan juda ko'p announce. 60 soniya kutiladi.");
      waitMs = ANNOUNCE_BACKOFF_MS;
    } else if (httpCode >= 500) {
      Serial.println("  Sabab: server xatosi -- server logini tekshiring (migratsiya qo'llanmaganmi?).");
    }
    return;
  }

  JsonDocument resp;
  DeserializationError err = deserializeJson(resp, response);
  if (err) {
    Serial.printf("Announce javobini JSON qilib o'qib bo'lmadi: %s\n", err.c_str());
    return;
  }

  bool claimed = resp["claimed"] | false;
  if (!claimed) {
    // Shu satr chiqsa, server qurilmani ko'ryapti: dashboard'dagi "Yangi topilgan
    // ESP32 qurilmalari" ro'yxatida aynan shu chip_id turibdi.
    Serial.printf("Kutish rejimida: dashboard'da chip_id=%s ni toping va biriktiring.\n", g_chipId);
    return;
  }

  const char *newDeviceId = resp["device_id"] | "";
  const char *newDeviceKey = resp["device_key"] | "";

  if (strlen(newDeviceId) == 0) {
    Serial.println("XATO: announce claimed=true qaytardi, lekin device_id bo'sh. Qayta urinishda davom etilmoqda.");
    return;
  }
  if (strlen(newDeviceKey) == 0 && g_provisioned) {
    // Kalit rad etilgan qurilma: server uni hali ham biriktirilgan deb biladi,
    // lekin yangi kalit bermaydi. Eski kalit bilan davom etamiz.
    Serial.printf("Server qurilmani %s sifatida biriktirilgan deb biladi, yangi kalit bermadi. "
                  "Kalit mos kelmasa, dashboard'da qurilmani o'chirib qayta biriktiring.\n", newDeviceId);
    return;
  }
  if (strlen(newDeviceKey) == 0) {
    // Contract: bu holat asosan xato — biz hali NVS'ga hech narsa
    // saqlamaganmiz (aks holda g_provisioned allaqachon true bo'lardi),
    // shuning uchun "eski kalitni davom ettirish" imkoni yo'q — faqat
    // log qilib qayta urinishda davom etamiz.
    //
    // Amalda bu shunday yuz beradi: dashboard'da "Bog'lash" bosilgan, lekin
    // qurilma kalitni olib ulgurmagan (tok/WiFi uzilgan) va serverdagi kalit
    // berish oynasi (15 daqiqa) yopilgan. Server endi kalitni QAYTA bermaydi,
    // shuning uchun kutish o'z-o'zidan tuzalmaydi — nima qilish kerakligi
    // aniq yoziladi. Announce davom etadi: qurilma o'chirib qayta
    // biriktirilgach, keyingi javobda yangi kalit keladi.
    Serial.printf("XATO: server bu qurilmani %s sifatida biriktirilgan deb biladi, lekin kalit berish "
                  "oynasi yopilgan (device_key bo'sh).\n", newDeviceId);
    Serial.printf("  YECHIM: dashboard'da %s qurilmasini O'CHIRING, so'ng chip_id=%s ni qayta biriktiring. "
                  "Qurilma kutishda davom etadi (har %u soniyada qayta so'raydi).\n",
                  newDeviceId, g_chipId, (unsigned)(ANNOUNCE_INTERVAL_MS / 1000));
    return;
  }
  if (strlen(newDeviceId) > MAX_DEVICE_ID_LEN) {
    // makePressId() "%s-%08x%08x" formatida g_deviceId'ni 48 baytli buferga
    // yozadi -- juda uzun device_id snprintf tomonidan jimgina kesib
    // tashlanadi va press_id'ning noyoblik kafolati zaiflashadi. Bunday
    // qurilmani biriktirmasdan, qayta urinishda davom etamiz.
    Serial.printf(
        "XATO: server juda uzun device_id qaytardi (%u belgi, max %u) -- press_id kesilib "
        "ketmasligi uchun rad etildi. Qayta urinishda davom etilmoqda.\n",
        (unsigned)strlen(newDeviceId), (unsigned)MAX_DEVICE_ID_LEN);
    return;
  }

  Preferences prefs;
  prefs.begin(PROVISION_NVS_NAMESPACE, false);
  prefs.putString("device_id", newDeviceId);
  prefs.putString("device_key", newDeviceKey);
  prefs.end();

  bool wasProvisioned = g_provisioned;
  // loop() (core 1) shu paytda makePressId ichida g_deviceId'ni o'qiyotgan
  // bo'lishi mumkin — String qayta ajratilayotganda o'qimasligi uchun qulf.
  xSemaphoreTake(g_credMutex, portMAX_DELAY);
  g_deviceId = newDeviceId;
  g_deviceKey = newDeviceKey;
  xSemaphoreGive(g_credMutex);
  g_keyRejectedCount = 0;
  g_provisioned = true;

  Serial.printf("Qurilma biriktirildi! device_id=%s, endi asosiy rejimda ishlayapti\n", newDeviceId);
  // Kaliti almashtirilgan qurilmada RF qabul allaqachon yoqilgan.
  if (wasProvisioned) return;

  // mySwitch.enableReceive() bu yerda (networkTask, core 0) emas -- loop()
  // (core 1) da chaqiriladi, chunki attachInterrupt() RF ISR'ni chaqirgan
  // core'ga bog'laydi. Shu bayroq loop()'ga signal beradi.
  g_needsEnableReceive = true;
}

// Kod DEDUPE_WINDOW_MS ichida qayta kelsa true — tugma bosilganda RF remote
// kadrni o'nlab marta takrorlaydi. Jadval bir nechta kodni eslab qoladi,
// shuning uchun ikki tugma bir vaqtda bosilsa ham har biri faqat bir marta
// navbatga tushadi. Yangi kod eng eski yozuv o'rniga yoziladi.
bool isDuplicate(unsigned long code, unsigned long nowMs) {
  size_t oldestIdx = 0;
  unsigned long oldestAgeMs = 0;
  for (size_t i = 0; i < DEBOUNCE_TABLE_SIZE; i++) {
    if (debounceTable[i].code == code) {
      if (nowMs - debounceTable[i].lastSentAtMs < (unsigned long)DEDUPE_WINDOW_MS) {
        return true;
      }
      debounceTable[i].lastSentAtMs = nowMs;
      return false;
    }
    // Xom lastSentAtMs qiymatlarini to'g'ridan-to'g'ri solishtirish millis()
    // ~49.7 kunlik overflow chegarasida xronologik tartibni teskari qilib
    // qo'yishi mumkin edi. Ayirma asosidagi "yosh" hisobi unsigned
    // arifmetika tufayli overflow'ga chidamli.
    unsigned long ageMs = nowMs - debounceTable[i].lastSentAtMs;
    if (ageMs >= oldestAgeMs) {
      oldestAgeMs = ageMs;
      oldestIdx = i;
    }
  }
  debounceTable[oldestIdx].code = code;
  debounceTable[oldestIdx].lastSentAtMs = nowMs;
  return false;
}

// Har bosilish uchun noyob idempotensiya kaliti. Server shu kalit bo'yicha
// takroriy yuborishni taniydi (javob yo'qolganda ham dublikat bo'lmaydi).
void makePressId(char *out, size_t outSize) {
  // Qulf: pollAnnounce (core 0) kalit almashganda g_deviceId'ni qayta yozadi.
  // Qulf mikrosoniyalar ushlanadi, RF o'qishni sezilarli kechiktirmaydi.
  xSemaphoreTake(g_credMutex, portMAX_DELAY);
  snprintf(out, outSize, "%s-%08x%08x", g_deviceId.c_str(), (unsigned)esp_random(), (unsigned)millis());
  xSemaphoreGive(g_credMutex);
}

// http.getString() javob tanasini hech qanday hajm chegarasiz to'liq String'ga
// yuklaydi. Backend'ning o'zi kichik JSON javob qaytaradi, lekin noto'g'ri
// ishlagan/almashtirilgan server (yoki shu ildiz sertifikatiga ishonadigan
// boshqa xost) o'zboshimchalik bilan katta javob yuborsa, bu ESP32 heap'ini
// tugatib qo'yishi mumkin edi. Ma'lum (Content-Length'dan) va katta bo'lsa,
// o'qimasdan rad etamiz; noma'lum uzunlik (chunked) bo'lsa odatdagidek o'qiladi.
static const int MAX_RESPONSE_BYTES = 8192;

// Caps heap growth even for chunked responses (where http.getSize() returns -1).
class CappedResponseStream : public Stream {
public:
  String body;
  bool overflow = false;

  int available() override { return 0; }
  int read() override { return -1; }
  int peek() override { return -1; }

  size_t write(uint8_t b) override {
    if (body.length() >= (unsigned int)MAX_RESPONSE_BYTES) {
      overflow = true;
      return 1;
    }
    body += (char)b;
    return 1;
  }

  size_t write(const uint8_t *buffer, size_t size) override {
    size_t remaining = body.length() < (unsigned int)MAX_RESPONSE_BYTES
                           ? (unsigned int)MAX_RESPONSE_BYTES - body.length()
                           : 0;
    size_t take = size < remaining ? size : remaining;
    if (take > 0) {
      body.concat(reinterpret_cast<const char *>(buffer), take);
    }
    if (size > take) {
      overflow = true;
    }
    return size;
  }
};

String readCappedResponse(HTTPClient &http) {
  int len = http.getSize();
  if (len > MAX_RESPONSE_BYTES) {
    Serial.printf("OGOHLANTIRISH: server javobi juda katta (%d bayt), o'qilmadi.\n", len);
    return String();
  }
  CappedResponseStream sink;
  http.writeToStream(&sink);
  if (sink.overflow) {
    Serial.printf("OGOHLANTIRISH: server javobi %d baytdan oshdi, rad etildi.\n", MAX_RESPONSE_BYTES);
    return String();
  }
  return sink.body;
}

// ---- Tarmoq taski (core 0) ----
// Barcha bloklovchi ishlar faqat shu yerda: WiFi ulanishi/portal, navbatdan
// chaqiruv olish, retry-navbat, heartbeat. Har amal orasida watchdog
// to'ydiriladi — bitta amal maksimal ~15-20s, WDT esa 30s.
void networkTask(void *arg) {
  (void)arg;
  esp_task_wdt_add(NULL);

  startWiFi();

  for (;;) {
    esp_task_wdt_reset();
    bool portalActive = serviceWiFi();
    esp_task_wdt_reset();

    if (!g_provisioned) {
      // Hali biriktirilmagan: faqat announce so'raladi — SOS/heartbeat/
      // offline navbat mantiqi ishlamaydi (qaysi xonaga tegishli ekani
      // hali noma'lum, callQueue ham hech qachon to'lmaydi chunki RF
      // receiver bu bosqichda yoqilmagan).
      pollAnnounce(millis());
      maybeRestartOnHttpsFailure();
      vTaskDelay(pdMS_TO_TICKS(portalActive ? 10 : 200));
      continue;
    }

    // 1) Yangi bosilishlar AVVAL NVS navbatiga yoziladi, keyin yuboriladi:
    //    yuborish paytida qurilma qayta yuklansa (watchdog, tok) ham chaqiruv
    //    yo'qolmaydi. callQueue'da to'planganlarning hammasi bitta NVS yozuvi
    //    bilan ko'chiriladi. Portal ochiq bo'lsa qisqa kutiladi — portal
    //    sahifasiga xizmat sekinlashmasligi uchun.
    QueuedPress press;
    size_t fresh = 0;
    if (xQueueReceive(callQueue, &press, pdMS_TO_TICKS(portalActive ? 10 : 1000)) == pdTRUE) {
      do {
        addPending(press.code, press.pressId);
        fresh++;
      } while (fresh < PENDING_QUEUE_SIZE && xQueueReceive(callQueue, &press, 0) == pdTRUE);
      savePendingQueue();
    }

    // 2) Hozirgina kelganlar eski navbatdan OLDIN yuboriladi (ular navbat
    //    oxirida turibdi): hozir chaqirayotgan bemor eng muhimi. Vaqtinchalik
    //    xato bo'lsa navbatda qoladi va processPendingQueue qayta urinadi.
    if (fresh > pendingCount) fresh = pendingCount;
    size_t idx = pendingCount - fresh;
    bool removed = false;
    while (idx < pendingCount) {
      PendingCall &p = pendingQueue[(pendingHead + idx) % PENDING_QUEUE_SIZE];
      esp_task_wdt_reset();
      SendResult result = sendCallToServer(p.code, p.pressId);
      if (result == SEND_RETRYABLE) {
        break;  // tarmoq/server tayyor emas — qolganlari ham navbatda kutadi
      }
      // Muvaffaqiyat yoki doimiy xato (401/404): navbatdan chiqadi.
      removePendingAt(idx);
      removed = true;
    }
    if (removed) {
      savePendingQueue();
    }

    unsigned long nowMs = millis();
    esp_task_wdt_reset();
    processPendingQueue(nowMs);
    esp_task_wdt_reset();
    maybeSendHeartbeat(nowMs);
    if (g_keyRejectedCount >= KEY_REJECTED_THRESHOLD) {
      esp_task_wdt_reset();
      pollAnnounce(millis());
    }
    maybeRestartOnHttpsFailure();
  }
}

// Har HTTPS so'rovdan keyin chaqiriladi. transportOk == server HTTP javob
// qaytardi (kodi qanday bo'lishidan qat'i nazar — TCP+TLS ishladi degani).
void noteHttpsOutcome(bool transportOk) {
  if (transportOk) {
    g_httpsFailCount = 0;
    g_restartBackoff.level = 0;
    return;
  }
  if (g_httpsFailCount == 0) {
    g_httpsFailingSinceMs = millis();
  }
  if (g_httpsFailCount < UINT16_MAX) {
    g_httpsFailCount++;
  }
}

// WiFi ulangan holda HTTPS uzoq vaqt umuman ishlamasa, qurilmani qayta
// yuklaydi (yuqoridagi HTTPS_FAIL_RESTART_* izohiga qarang). callQueue'da hali
// NVS'ga yozilmagan bosilishlar restart'dan bevosita oldin navbatga ko'chiriladi.
void maybeRestartOnHttpsFailure() {
  if (g_httpsFailCount < HTTPS_FAIL_RESTART_MIN_COUNT) {
    return;
  }
  uint32_t level = g_restartBackoff.level;
  if (level > HTTPS_FAIL_RESTART_MAX_LEVEL) level = HTTPS_FAIL_RESTART_MAX_LEVEL;
  unsigned long thresholdMs = HTTPS_FAIL_RESTART_BASE_MS << level;
  if (millis() - g_httpsFailingSinceMs < thresholdMs) {
    return;
  }

  Serial.printf("OGOHLANTIRISH: HTTPS %u marta ketma-ket, %lu daqiqadan beri ishlamayapti (WiFi ulangan) — "
                "qurilma qayta yuklanmoqda.\n",
                (unsigned)g_httpsFailCount, (millis() - g_httpsFailingSinceMs) / 60000UL);
  Serial.flush();
  if (level < HTTPS_FAIL_RESTART_MAX_LEVEL) {
    g_restartBackoff.level = level + 1;
  }

  // ENG OXIRGI qadam: callQueue'da turgan (hali NVS'ga yozilmagan) bosilishlar
  // navbatga ko'chiriladi va yoziladi, so'ng DARHOL restart — oradan log ham,
  // kutish ham yo'q. Avval navbat bo'shligi tekshirilib, keyin log + NVS +
  // 100ms kutish bo'lardi: shu oraliqda bosilgan tugma yo'qolardi. (Oxirgi
  // xQueueReceive bilan ESP.restart() orasida mikrosoniyalik oraliq qoladi —
  // uni yopib bo'lmaydi, RF dekodlash bitta kadrga millisekundlar oladi.)
  if (g_provisioned) {
    if (callQueue != nullptr) {
      QueuedPress press;
      while (xQueueReceive(callQueue, &press, 0) == pdTRUE) {
        addPending(press.code, press.pressId);
      }
    }
    savePendingQueue();
    if (callQueue != nullptr) {
      // NVS yozuvi (millisekundlar) paytida kelgan bo'lsa — yana bir marta.
      QueuedPress press;
      bool late = false;
      while (xQueueReceive(callQueue, &press, 0) == pdTRUE) {
        addPending(press.code, press.pressId);
        late = true;
      }
      if (late) savePendingQueue();
    }
  }
  ESP.restart();
}

// EV1527 kodini backendga POST qiladi va javobni Serial'ga log qiladi.
// Natija sifatida xatoning turini qaytaradi: tarmoq xatosi, 5xx, 429, 408 —
// SEND_RETRYABLE (navbatga tushadi), 401/404 va boshqa 4xx — SEND_PERMANENT
// (qayta yuborish foydasiz).
SendResult sendCallToServer(unsigned long code, const char *pressId) {
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("WiFi ulanmagan, so'rov yuborilmadi.");
    return SEND_RETRYABLE;
  }

  WiFiClientSecure secureClient;
  secureClient.setCACert(LETSENCRYPT_ROOT_CA);
  secureClient.setHandshakeTimeout(TLS_HANDSHAKE_TIMEOUT_SEC);

  HTTPClient http;
  String url = String("https://") + SERVER_HOST + ":" + String(SERVER_PORT) + SERVER_PATH;

  http.begin(secureClient, url);
  http.setConnectTimeout(5000);
  http.setTimeout(5000);
  http.addHeader("Content-Type", "application/json");
  http.addHeader("X-Device-Key", g_deviceKey.c_str());

  JsonDocument doc;
  doc["ev1527_code"] = code;
  doc["device_id"] = g_deviceId;
  doc["press_id"] = pressId;

  String body;
  serializeJson(doc, body);

  Serial.printf("POST %s -> %s\n", url.c_str(), body.c_str());

  int httpCode = http.POST(body);
  noteHttpsOutcome(httpCode > 0);
  SendResult result;

  if (httpCode > 0) {
    String response = readCappedResponse(http);
    if (httpCode == 201) {
      g_keyRejectedCount = 0;
      Serial.printf("OK (201): chaqiruv qabul qilindi. Javob: %s\n", response.c_str());
      result = SEND_OK;
    } else if (httpCode == 404) {
      Serial.printf("XATO (404): kod noma'lum, xona topilmadi. Javob: %s\n", response.c_str());
      result = SEND_PERMANENT;
    } else if (httpCode == 401) {
      Serial.printf("XATO (401): X-Device-Key noto'g'ri. Javob: %s\n", response.c_str());
      noteKeyRejected();
      result = SEND_PERMANENT;
    } else if (httpCode >= 500 || httpCode == 429 || httpCode == 408) {
      // 429/408 — reverse-proxy/CDN'ning vaqtinchalik javoblari, retry to'g'ri.
      Serial.printf("Vaqtinchalik xato (%d), keyinroq qayta uriniladi. Javob: %s\n", httpCode, response.c_str());
      result = SEND_RETRYABLE;
    } else {
      Serial.printf("Kutilmagan javob kodi (%d). Javob: %s\n", httpCode, response.c_str());
      result = SEND_PERMANENT;
    }
  } else {
    Serial.printf("So'rov muvaffaqiyatsiz tugadi, xatolik: %s\n", http.errorToString(httpCode).c_str());
    result = SEND_RETRYABLE;
  }

  http.end();
  return result;
}

// Heartbeat vaqtini kuzatadi: birinchi marta boot'dan keyin darhol (WiFi
// ulanishi bilan), keyin har HEARTBEAT_INTERVAL_MS'da yuboradi. Xatoliklar
// faqat log qilinadi — heartbeat hech qachon tugma signalini bloklamaydi.
void maybeSendHeartbeat(unsigned long nowMs) {
  static unsigned long lastHeartbeatMs = 0;
  static bool firstSent = false;

  if (WiFi.status() != WL_CONNECTED) {
    return;
  }
  if (firstSent && nowMs - lastHeartbeatMs < (unsigned long)HEARTBEAT_INTERVAL_MS) {
    return;
  }

  lastHeartbeatMs = nowMs;
  firstSent = true;
  sendHeartbeat();
}

// 401 sanog'i. Chegaraga yetganda networkTask announce'ni ham yubora boshlaydi --
// qurilma dashboard'da yana "yangi topilgan" bo'lib chiqadi.
void noteKeyRejected() {
  if (g_keyRejectedCount < 255) ++g_keyRejectedCount;
  if (g_keyRejectedCount == KEY_REJECTED_THRESHOLD) {
    Serial.printf("Kalit %u marta ketma-ket rad etildi. Announce yoqildi: dashboard'da chip_id=%s ni qayta biriktiring.\n",
                  (unsigned)KEY_REJECTED_THRESHOLD, g_chipId);
  }
}

// Serverga "tirikman" xabarini POST qiladi — dashboard'da qurilmaning
// online/offline holati devices.last_seen_at ustuni orqali ko'rsatiladi.
void sendHeartbeat() {
  WiFiClientSecure secureClient;
  secureClient.setCACert(LETSENCRYPT_ROOT_CA);
  secureClient.setHandshakeTimeout(TLS_HANDSHAKE_TIMEOUT_SEC);

  HTTPClient http;
  String url = String("https://") + SERVER_HOST + ":" + String(SERVER_PORT) + HEARTBEAT_PATH;

  http.begin(secureClient, url);
  http.setConnectTimeout(5000);
  http.setTimeout(5000);
  http.addHeader("Content-Type", "application/json");
  http.addHeader("X-Device-Key", g_deviceKey.c_str());

  JsonDocument doc;
  doc["device_id"] = g_deviceId;

  String body;
  serializeJson(doc, body);

  int httpCode = http.POST(body);
  noteHttpsOutcome(httpCode > 0);

  if (httpCode == 200) {
    g_keyRejectedCount = 0;
    Serial.println("Heartbeat yuborildi (200).");
  } else if (httpCode == 401) {
    Serial.println("Heartbeat: server kalitni rad etdi (401) -- qurilma dashboard'da o'chirilganmi?");
    noteKeyRejected();
  } else if (httpCode > 0) {
    Serial.printf("Heartbeat kutilmagan javob kodi qaytardi (%d).\n", httpCode);
  } else {
    Serial.printf("Heartbeat yuborilmadi, xatolik: %s\n", http.errorToString(httpCode).c_str());
  }

  http.end();
}

// Kodni navbat oxiriga qo'shadi (NVS'ga YOZMAYDI — chaqiruvchi bir nechta
// bosilishni qo'shib, keyin bir marta savePendingQueue() chaqiradi). Navbat
// to'la bo'lsa, eng eski yozuv ogohlantirish bilan tashlab yuboriladi — eng
// yangi chaqiruvlar muhimroq.
void addPending(unsigned long code, const char *pressId) {
  if (pendingCount == PENDING_QUEUE_SIZE) {
    Serial.printf("OGOHLANTIRISH: offline navbat to'la, eng eski kod %lu tashlab yuborildi.\n",
                  pendingQueue[pendingHead].code);
    dequeuePending();
  }

  size_t tail = (pendingHead + pendingCount) % PENDING_QUEUE_SIZE;
  pendingQueue[tail].code = code;
  snprintf(pendingQueue[tail].pressId, sizeof(pendingQueue[tail].pressId), "%s", pressId);
  pendingQueue[tail].firstAttemptMs = millis();
  pendingQueue[tail].firstAttemptEpoch = saneEpochNow();
  pendingQueue[tail].attempts = 0;
  pendingQueue[tail].ageKnown = true;
  pendingQueue[tail].restores = 0;
  pendingCount++;
}

// Eng eski yozuvni navbatdan chiqaradi.
void dequeuePending() {
  if (pendingCount == 0) {
    return;
  }
  pendingHead = (pendingHead + 1) % PENDING_QUEUE_SIZE;
  pendingCount--;
}

// Navbatning mantiqiy indeksidagi (0 == eng eski) yozuvni chiqaradi, undan
// keyingilarni bir pog'ona oldinga suradi — tartib saqlanadi.
void removePendingAt(size_t logicalIdx) {
  if (logicalIdx >= pendingCount) {
    return;
  }
  if (logicalIdx == 0) {
    dequeuePending();
    return;
  }
  for (size_t i = logicalIdx; i + 1 < pendingCount; i++) {
    pendingQueue[(pendingHead + i) % PENDING_QUEUE_SIZE] = pendingQueue[(pendingHead + i + 1) % PENDING_QUEUE_SIZE];
  }
  pendingCount--;
}

// NVS'dan tiklangan yozuvlarning haqiqiy yoshini soat (NTP) ma'lum bo'lgach
// hisoblaydi. Ungacha ular "shu bootda paydo bo'lgan" deb turadi — ya'ni soat
// sinxronlanmagani uchun tashlab yuborilmaydi (avval shunday edi: boot paytida
// NTP 15 soniyada kelmasa butun saqlangan navbat o'chirilardi).
void resolvePendingAges(unsigned long nowMs) {
  uint32_t nowEpoch = saneEpochNow();
  if (nowEpoch == 0) {
    return;
  }
  const uint32_t maxAgeSec = (uint32_t)(PENDING_MAX_AGE_MS / 1000);
  for (size_t i = 0; i < pendingCount; i++) {
    PendingCall &p = pendingQueue[(pendingHead + i) % PENDING_QUEUE_SIZE];
    if (p.firstAttemptEpoch == 0) {
      // Bosilganda soat yo'q edi. Yoshi sifatida yig'ilgan ishlash vaqti
      // (firstAttemptMs shundan hisoblangan) olinadi va haqiqiy vaqtga
      // aylantiriladi — shundan keyin bu yozuv ham oddiy, vaqti ma'lum yozuv.
      uint32_t usedSec = (uint32_t)((nowMs - p.firstAttemptMs) / 1000UL);
      p.firstAttemptEpoch = nowEpoch > usedSec ? nowEpoch - usedSec : nowEpoch;
      p.ageKnown = true;
      continue;
    }
    if (p.ageKnown) {
      continue;
    }
    uint32_t ageSec = nowEpoch > p.firstAttemptEpoch ? nowEpoch - p.firstAttemptEpoch : 0;
    if (ageSec > maxAgeSec) ageSec = maxAgeSec;  // *1000 toshib ketmasin; baribir eskirgan
    // Unsigned ayirma: ageMs > nowMs bo'lsa ham `nowMs - firstAttemptMs` to'g'ri yoshni beradi.
    p.firstAttemptMs = nowMs - (unsigned long)ageSec * 1000UL;
    p.ageKnown = true;
  }
}

// Har RETRY_INTERVAL_MS'da navbatdagi ENG ESKI chaqiruvlarni qayta yuborishga
// harakat qiladi — tarmoq tiklanganda navbat bo'shaydi.
// PENDING_MAX_AGE_MS'dan eskirgan yozuvlar ogohlantirish bilan tashlab
// yuboriladi (juda kechikkan chaqiruv hamshira uchun foydasiz; press_id
// tufayli yetib borgan-lekin-javobsiz qolgan retry'lar dublikat yaratmaydi).
void processPendingQueue(unsigned long nowMs) {
  static unsigned long lastRetryMs = 0;

  if (pendingCount == 0) {
    return;
  }
  if (nowMs - lastRetryMs < (unsigned long)RETRY_INTERVAL_MS) {
    return;
  }
  lastRetryMs = nowMs;

  resolvePendingAges(nowMs);

  // Eskirgan yozuvlarni tashlab yuborish. Butun navbat ko'riladi (faqat boshi
  // emas): tiklangan yozuvlarning yoshi keyin aniqlangani uchun eskirgani
  // navbat o'rtasida ham bo'lishi mumkin.
  bool changed = false;
  for (size_t i = 0; i < pendingCount;) {
    PendingCall &entry = pendingQueue[(pendingHead + i) % PENDING_QUEUE_SIZE];
    if (nowMs - entry.firstAttemptMs < (unsigned long)PENDING_MAX_AGE_MS) {
      i++;
      continue;
    }
    Serial.printf("OGOHLANTIRISH: kod %lu %u urinishdan keyin ham yuborilmadi (%lu ms eskirdi), tashlab yuborildi.\n",
                  entry.code, entry.attempts, nowMs - entry.firstAttemptMs);
    removePendingAt(i);
    changed = true;
  }

  for (int sent = 0; sent < PENDING_DRAIN_PER_PASS; sent++) {
    if (pendingCount == 0 || WiFi.status() != WL_CONNECTED) {
      break;
    }
    // Yangi bosilish kutib turgan bo'lsa, u eski navbatdan oldin ketadi:
    // hozir chaqirayotgan bemor eng muhimi.
    if (sent > 0 && uxQueueMessagesWaiting(callQueue) > 0) {
      break;
    }

    PendingCall &oldest = pendingQueue[pendingHead];
    if (oldest.attempts < 255) oldest.attempts++;
    Serial.printf("Navbatdagi chaqiruvni qayta yuborish (urinish %u): kod=%lu\n",
                  oldest.attempts, oldest.code);

    esp_task_wdt_reset();
    SendResult result = sendCallToServer(oldest.code, oldest.pressId);
    esp_task_wdt_reset();
    if (result == SEND_RETRYABLE) {
      break;  // tarmoq hali tayyor emas -- keyingi RETRY_INTERVAL_MS'da
    }
    // Muvaffaqiyat yoki doimiy xato (401/404) — ikkalasida ham navbatdan
    // chiqadi, qayta urinish hech narsani o'zgartirmaydi.
    dequeuePending();
    changed = true;
  }

  // Yoshi soat bo'yicha hali noma'lum yozuv bo'lsa, yig'ilgan ishlash vaqti
  // (usedSec) vaqti-vaqti bilan NVS'ga yoziladi — aks holda qayta yuklanishda
  // hisob yo'qolib, yozuv har bootda yangidan 30 daqiqa yashardi. Faqat
  // uzilish paytida va har 5 daqiqada bir marta: flash uchun arzimas.
  if (!changed && nowMs - g_lastPendingSaveMs >= PENDING_UPTIME_SAVE_INTERVAL_MS) {
    for (size_t i = 0; i < pendingCount; i++) {
      const PendingCall &p = pendingQueue[(pendingHead + i) % PENDING_QUEUE_SIZE];
      if (!p.ageKnown || p.firstAttemptEpoch == 0) {
        changed = true;
        break;
      }
    }
  }

  // Faqat navbat tarkibi o'zgarganda (yoki yuqoridagi davriy holatda) yoziladi —
  // muvaffaqiyatsiz qayta urinishlar flash'ga hech narsa yozmaydi.
  if (changed) {
    savePendingQueue();
  }
}

// NTP bilan sinxronlangan bo'lsa hozirgi Unix vaqti, aks holda 0.
uint32_t saneEpochNow() {
  time_t now = time(nullptr);
  return now >= NTP_SANE_EPOCH ? (uint32_t)now : 0;
}

// Navbatni (eng eskisidan boshlab) NVS'ga bitta blob qilib yozadi. Faqat navbat
// tarkibi o'zgarganda chaqiriladi (bosilish qo'shilganda / yetkazilganda /
// eskirganda) — qayta urinishlarda emas.
void savePendingQueue() {
  static StoredPending buf[PENDING_QUEUE_SIZE];
  uint32_t nowEpoch = saneEpochNow();
  unsigned long nowMs = millis();
  for (size_t i = 0; i < pendingCount; i++) {
    PendingCall &p = pendingQueue[(pendingHead + i) % PENDING_QUEUE_SIZE];
    // Bosilganda soat yo'q edi, endi bor: haqiqiy vaqtni orqaga hisoblab
    // to'ldiramiz, shunda keyingi bootda ham yoshi ma'lum bo'ladi.
    if (p.firstAttemptEpoch == 0 && p.ageKnown && nowEpoch != 0) {
      uint32_t ageSec = (uint32_t)((nowMs - p.firstAttemptMs) / 1000UL);
      p.firstAttemptEpoch = nowEpoch > ageSec ? nowEpoch - ageSec : nowEpoch;
    }
    memset(&buf[i], 0, sizeof(buf[i]));
    buf[i].code = (uint32_t)p.code;
    buf[i].firstAttemptEpoch = p.firstAttemptEpoch;
    memcpy(buf[i].pressId, p.pressId, sizeof(buf[i].pressId));
    buf[i].restores = p.restores;
    // Yoshi soat bo'yicha noma'lum yozuv uchun: shu paytgacha yig'ilgan
    // ishlash vaqti. firstAttemptMs tiklanganda oldingi bootlar hisobini
    // o'z ichiga olgan (loadPendingQueue), shuning uchun bu — jami qiymat.
    if (!p.ageKnown || p.firstAttemptEpoch == 0) {
      unsigned long usedSec = (nowMs - p.firstAttemptMs) / 1000UL;
      buf[i].usedSec = usedSec > UINT16_MAX ? UINT16_MAX : (uint16_t)usedSec;
    }
  }
  g_lastPendingSaveMs = nowMs;
  Preferences prefs;
  if (!prefs.begin(PROVISION_NVS_NAMESPACE, false)) {
    Serial.printf("XATO: NVS ochilmadi — navbat (%u ta chaqiruv) flash'ga YOZILMADI; "
                  "qayta yuklanishda yo'qolishi mumkin.\n", (unsigned)pendingCount);
    return;
  }
  if (pendingCount == 0) {
    if (prefs.isKey(PENDING_NVS_KEY)) {
      prefs.remove(PENDING_NVS_KEY);
    }
  } else {
    size_t expected = pendingCount * sizeof(StoredPending);
    size_t written = prefs.putBytes(PENDING_NVS_KEY, buf, expected);
    if (written != expected) {
      Serial.printf("XATO: navbatni NVS'ga yozib bo'lmadi (%u baytdan %u yozildi; NVS to'lganmi?) — "
                    "%u ta chaqiruv qayta yuklanishda yo'qolishi mumkin.\n",
                    (unsigned)expected, (unsigned)written, (unsigned)pendingCount);
    }
  }
  prefs.end();
}

// Boot'da: oldingi ishga tushishdan qolgan chaqiruvlarni navbatga qaytaradi.
// Bu paytda soat hali sinxronlanmagan (WiFi ham ulanmagan), shuning uchun
// yoshiga qarab HECH NARSA tashlanmaydi: yozuvlar "shu bootda paydo bo'lgan"
// deb tiklanadi va haqiqiy yoshi NTP kelgach resolvePendingAges() ichida
// aniqlanadi. Soat hech kelmasa ham abadiy yashab qolmaydi: ishlash vaqti
// bootlar bo'yicha yig'iladi (usedSec), PENDING_MAX_RESTORES esa faqat
// bosilganda ham soat yo'q bo'lgan yozuvlarga qo'llanadi. press_id saqlangani uchun server avval yetib borganlarini qayta
// yaratmaydi.
void loadPendingQueue() {
  static StoredPending buf[PENDING_QUEUE_SIZE];
  Preferences prefs;
  if (!prefs.begin(PROVISION_NVS_NAMESPACE, false)) {
    Serial.println("XATO: NVS ochilmadi — saqlangan chaqiruvlar navbatini o'qib bo'lmadi.");
    return;
  }
  size_t n = 0;
  if (prefs.isKey(PENDING_NVS_KEY)) {
    size_t bytes = prefs.getBytesLength(PENDING_NVS_KEY);
    if (bytes > 0 && bytes % sizeof(StoredPending) == 0 && bytes <= sizeof(buf)) {
      n = prefs.getBytes(PENDING_NVS_KEY, buf, bytes) / sizeof(StoredPending);
    }
  } else if (prefs.isKey(PENDING_NVS_KEY_LEGACY)) {
    // Eski firmware qoldirgan navbat: yangi formatga ko'chiriladi.
    static LegacyStoredPending legacy[PENDING_QUEUE_SIZE];
    size_t bytes = prefs.getBytesLength(PENDING_NVS_KEY_LEGACY);
    if (bytes > 0 && bytes % sizeof(LegacyStoredPending) == 0 && bytes <= sizeof(legacy)) {
      n = prefs.getBytes(PENDING_NVS_KEY_LEGACY, legacy, bytes) / sizeof(LegacyStoredPending);
      for (size_t i = 0; i < n; i++) {
        buf[i].code = legacy[i].code;
        buf[i].firstAttemptEpoch = legacy[i].firstAttemptEpoch;
        memcpy(buf[i].pressId, legacy[i].pressId, sizeof(buf[i].pressId));
        buf[i].restores = 0;
        buf[i].usedSec = 0;
      }
    }
  }
  if (prefs.isKey(PENDING_NVS_KEY_LEGACY)) {
    prefs.remove(PENDING_NVS_KEY_LEGACY);
  }
  prefs.end();
  if (n == 0) {
    return;
  }

  unsigned long nowMs = millis();
  const uint32_t maxAgeSec = (uint32_t)(PENDING_MAX_AGE_MS / 1000);
  size_t restored = 0;
  for (size_t i = 0; i < n && pendingCount < PENDING_QUEUE_SIZE; i++) {
    const StoredPending &sp = buf[i];
    // Qayta yuklanishlar soni chegarasi FAQAT bosilganda ham soat yo'q bo'lgan
    // yozuvlarga: vaqti ma'lum yozuvning yoshi soat kelishi bilan aniq
    // hisoblanadi, uni reboot soniga qarab tashlash — yetkazsa bo'ladigan
    // chaqiruvni yo'qotish edi.
    if (sp.firstAttemptEpoch == 0 && sp.restores >= PENDING_MAX_RESTORES) {
      continue;
    }
    // Oldingi bootlarda yig'ilgan ishlash vaqti allaqachon chegaradan oshgan.
    if (sp.usedSec >= maxAgeSec) {
      continue;
    }
    size_t tail = (pendingHead + pendingCount) % PENDING_QUEUE_SIZE;
    PendingCall &p = pendingQueue[tail];
    p.code = sp.code;
    memcpy(p.pressId, sp.pressId, sizeof(p.pressId));
    p.pressId[sizeof(p.pressId) - 1] = '\0';
    // Yoshi oldingi bootlarda yig'ilgan ishlash vaqtidan DAVOM etadi (noldan
    // emas): soat hech kelmasa ham yozuv jami PENDING_MAX_AGE_MS ishlagach
    // tashlanadi. Soat ma'lum bo'lgach resolvePendingAges() haqiqiy yoshini
    // qo'yadi. Unsigned ayirma: usedSec*1000 > nowMs bo'lsa ham
    // `nowMs - firstAttemptMs` to'g'ri qiymat beradi.
    p.firstAttemptMs = nowMs - (unsigned long)sp.usedSec * 1000UL;
    p.firstAttemptEpoch = sp.firstAttemptEpoch;
    p.attempts = 0;
    p.ageKnown = false;
    p.restores = sp.restores < 255 ? (uint8_t)(sp.restores + 1) : 255;
    pendingCount++;
    restored++;
  }
  Serial.printf("NVS'dan %u ta yuborilmagan chaqiruv tiklandi (%u tasi tashlandi: eskirgan yoki yoshi noma'lum).\n",
                (unsigned)restored, (unsigned)(n - restored));
  // restores hisobini (va yangi formatni) saqlab qo'yamiz — bootda bitta yozuv.
  savePendingQueue();
}
