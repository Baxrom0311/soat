# Ilova yangilanishi — amalga oshirish rejasi

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Telefon ilovasi serverdan o'z versiyasining holatini bilsin va uchta holatni ko'rsatsin — ixtiyoriy yangilanish, majburiy yangilanish, Play'ga ko'chish — bemorning chaqiruv yo'liga hech qachon tegmasdan.

**Architecture:** Server `/api/v1/meta/version` ni kengaytiradi va `get_clinic_user` dependency'siga versiya tekshiruvini qo'shadi. Bu dependency allaqachon chaqiruv yo'lidan ajratilgan (`get_clinic_user_ungated`), shuning uchun "chaqiruv hech qachon bloklanmaydi" qoidasi qo'shimcha kodsiz bajariladi. Flutter tomonida `UpdateService` holat mashinasi, bannerlar va sovuq ishga tushishdagi bloklovchi ekran.

**Tech Stack:** FastAPI + SQLAlchemy (server), Flutter 3.50 / Dart 3.14, Kotlin method channel (`uz.boos.nursecall/settings`), `package:http/testing.dart` `MockClient` (Dart testlari), pytest + `TestClient` (server testlari).

**Spec:** `docs/superpowers/specs/2026-12-10-yangilanish-dizayn.md`

## Global Constraints

- **Chaqiruv yo'li hech qachon bloklanmaydi:** `/api/v1/calls/active`, `/api/v1/calls/{id}/acknowledge`, push token yo'llari, `/ws/calls`, `/api/v1/auth/login`, `/api/v1/meta/version`.
- Yangi Flutter paketi qo'shilmaydi (`url_launcher` ham, `package_info_plus` ham). Mavjud `uz.boos.nursecall/settings` method channel kengaytiriladi.
- `/api/v1/meta/version` javobidagi `min_mobile_version` va `min_watch_version` kalitlari o'zgarmaydi — soat va Win7 klienti ularni o'qiydi.
- Ish stoli build'lari `X-Client: desktop-flutter` yuboradi, versiyasiz, va hech qachon bloklanmaydi.
- Tarmoq xatosi, timeout, buzuq JSON, yetishmayotgan maydon — har doim `UpdateState.ok`.
- 426 javobining `detail` qiymati `"update_required"` — mavjud `"subscription_suspended"` namunasiga mos.
- Barcha foydalanuvchiga ko'rinadigan matn o'zbekcha; kod izohlari inglizcha (repo odati).
- `MOBILE_APP_MIN_VERSION`, `MOBILE_APP_LATEST_VERSION` — Android `versionCode` (butun son), `versionName` emas.

## Review Focus

Spetsifikatsiya nazarda tutgan, lekin alohida ko'rsatmagan beshta holat. Har biriga tegishli task'da test qo'shilgan:

1. **Oflayn sovuq ishga tushish.** Javob kelmasa ilova **hech qachon** bloklanmaydi — keshlangan eski "blocked" ham ishlatilmaydi. (Task 5)
2. **`latest_mobile_version` o'rnatilgan versiyadan kichik** (operator xatosi yoki orqaga qaytarish) → banner chiqmaydi. (Task 5)
3. **`X-App-Version` butun son emas** ("abc", bo'sh, juda uzun) → server 500 bermaydi, bloklamaydi. (Task 2)
4. **`UPDATE_BLOCK_EXEMPT_CLINICS` da axlat** ("3, , x,7") → crash yo'q, hamma klinika istisno bo'lib qolmaydi. (Task 2)
5. **`min_mobile_version > latest_mobile_version`** (noto'g'ri sozlash) → bloklovchi ekran chiqadi va **ishlaydigan tugma** beradi. (Task 5)

---

## Fayl tuzilishi

| Fayl | Mas'uliyati |
|---|---|
| `server/app/core/config.py` (modify) | Yangi env sozlamalari va ularning parsingi |
| `server/app/routers/meta.py` (modify) | Kengaytirilgan javob |
| `server/app/core/deps.py` (modify) | `get_clinic_user` ichidagi versiya bloki |
| `server/tests/test_app_update.py` (create) | Server tomonining hamma testi |
| `mobile-flutter/android/.../MainActivity.kt` (modify) | `appInfo`, `installSource`, `openUrl` |
| `mobile-flutter/lib/update/app_identity.dart` (create) | Klient nomi + versionCode + o'rnatma manbasi |
| `mobile-flutter/lib/api/models.dart` (modify) | `VersionInfo` ning yangi maydonlari |
| `mobile-flutter/lib/api/client.dart` (modify) | Sarlavhalar, 426 ni yuzaga chiqarish |
| `mobile-flutter/lib/update/update_service.dart` (create) | Holat mashinasi |
| `mobile-flutter/lib/settings/settings_store.dart` (modify) | Banner yopilishini eslab qolish |
| `mobile-flutter/lib/update/update_screen.dart` (create) | Bloklovchi ekran |
| `mobile-flutter/lib/update/update_banner.dart` (create) | Ixtiyoriy / Play banneri |
| `mobile-flutter/lib/main.dart` (modify) | Xizmatni ulash, sovuq ishga tushishda bloklash |
| `mobile-flutter/lib/calls/calls_screen.dart` (modify) | Bannerni joylash |
| `mobile-flutter/test/update_test.dart` (create) | Holat mashinasi testlari |
| `mobile-flutter/test/update_screen_test.dart` (create) | Widget testlari |
| `RUNBOOK.md` (modify) | Play'ga ko'chirish yo'riqnomasi |

---

### Task 1: Server — kengaytirilgan versiya endpoint'i

**Files:**
- Modify: `server/app/core/config.py` (187-189-satrlar atrofiga qo'shiladi)
- Modify: `server/app/routers/meta.py:10-17`
- Test: `server/tests/test_app_update.py` (create)

**Interfaces:**
- Consumes: hech nima
- Produces: `app.core.config` dan `MOBILE_APP_LATEST_VERSION: int`, `MOBILE_UPDATE_NOTE: str`, `MOBILE_UPDATE_URL: str`, `PLAY_LISTING_URL: str`, `PLAY_MIGRATION_ON: bool`, `UPDATE_BLOCK_EXEMPT_CLINICS: frozenset[int]`; `app.core.config.parse_int_set(raw: str) -> frozenset[int]`

- [ ] **Step 1: Write the failing tests**

```python
def test_the_old_keys_are_still_there(client):
    # The watch and the Win7 client read these two and nothing else.
    body = client.get("/api/v1/meta/version").json()
    assert "min_mobile_version" in body
    assert "min_watch_version" in body

def test_the_new_keys_are_reported(client):
    body = client.get("/api/v1/meta/version").json()
    for key in (
        "latest_mobile_version", "mobile_update_note",
        "mobile_update_url", "play_listing_url", "play_migration",
    ):
        assert key in body, key

def test_play_migration_is_off_while_there_is_no_listing(client, monkeypatch):
    # A button that leads to an empty URL is the dead end the design forbids.
    monkeypatch.setattr(meta, "PLAY_MIGRATION_ON", True)
    monkeypatch.setattr(meta, "PLAY_LISTING_URL", "")
    assert client.get("/api/v1/meta/version").json()["play_migration"] is False

def test_parse_int_set_survives_rubbish():
    assert parse_int_set("3, , x,7") == frozenset({3, 7})
    assert parse_int_set("") == frozenset()
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd server && .venv/bin/python -m pytest tests/test_app_update.py -q`
Expected: FAIL — `ImportError` / `KeyError`

- [ ] **Step 3: Add the settings to `server/app/core/config.py`**

`parse_int_set(raw: str) -> frozenset[int]` — vergul bilan ajratilgan, bo'sh va butun son bo'lmagan bo'laklar jimgina tashlanadi. Sozlamalar: `MOBILE_APP_LATEST_VERSION` (default `MOBILE_APP_MIN_VERSION`), `MOBILE_UPDATE_NOTE` (""), `MOBILE_UPDATE_URL` (`https://nurcecall.boos.uz/download/app`), `PLAY_LISTING_URL` (""), `PLAY_MIGRATION_ON` (bool, `{"1","true","yes"}`), `UPDATE_BLOCK_EXEMPT_CLINICS` (`parse_int_set`).

- [ ] **Step 4: Extend `version_info()` in `server/app/routers/meta.py`**

Mavjud ikkita kalit o'z joyida qoladi. `play_migration` = `PLAY_MIGRATION_ON and bool(PLAY_LISTING_URL)`.

- [ ] **Step 5: Run to verify they pass**

Run: `cd server && .venv/bin/python -m pytest tests/test_app_update.py -q`
Expected: PASS

- [ ] **Step 6: Regenerate the API contract snapshot**

Run: `cd server && UPDATE_CONTRACT=1 .venv/bin/python -m pytest tests/test_api_contract.py -q`
Expected: PASS — `tests/contract/api_contract.json` da faqat `meta/version` javobi o'sgan bo'lishi kerak.

- [ ] **Step 7: Commit**

```bash
git add server/app/core/config.py server/app/routers/meta.py server/tests/test_app_update.py server/tests/contract/api_contract.json
git commit -m "server: report the latest app version, not only the minimum"
```

---

### Task 2: Server — versiya bloki

**Files:**
- Modify: `server/app/core/deps.py:130-143` (`get_clinic_user`)
- Test: `server/tests/test_app_update.py` (extend)

**Interfaces:**
- Consumes: Task 1 dagi `MOBILE_APP_MIN_VERSION`, `UPDATE_BLOCK_EXEMPT_CLINICS`
- Produces: `app.core.deps.enforce_min_app_version(request: Request, clinic_id: int) -> None` — mos kelmasa `HTTPException(426, detail="update_required")`

> **Nega aynan `get_clinic_user`:** u allaqachon `get_clinic_user_ungated` dan ajratilgan va o'sha ajratmaning sababi aynan shu — "to'lanmagan hisob bemor chaqiruviga to'sqinlik qilmasin". Chaqiruv yo'li (`calls/active`, `acknowledge`, push tokenlari, billing-notice) ungated variantdan foydalanadi, demak ular avtomatik ravishda bloklanmaydi. Yangi carve-out ro'yxati yozilmaydi.

- [ ] **Step 1: Write the failing tests**

```python
def test_a_request_with_no_client_header_is_not_blocked(client, make_clinic):
    # The watch, the Win7 client and every Flutter build older than this one.
    c = make_clinic()
    r = client.get("/api/v1/clinic", headers=_auth(c))
    assert r.status_code == 200

def test_an_old_mobile_build_is_refused(client, make_clinic, monkeypatch):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 20)
    c = make_clinic()
    r = client.get("/api/v1/clinic", headers={**_auth(c), "X-Client": "mobile-flutter", "X-App-Version": "19"})
    assert r.status_code == 426
    assert r.json()["detail"] == "update_required"

def test_a_current_mobile_build_passes(client, make_clinic, monkeypatch):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 20)
    c = make_clinic()
    r = client.get("/api/v1/clinic", headers={**_auth(c), "X-Client": "mobile-flutter", "X-App-Version": "20"})
    assert r.status_code == 200

def test_the_desk_build_is_never_blocked(client, make_clinic, monkeypatch):
    # Same ApiClient, same pubspec version. Blocking phones must not stop the
    # nurses' station PC, which has its own installer and its own release pace.
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    r = client.get("/api/v1/clinic", headers={**_auth(c), "X-Client": "desktop-flutter"})
    assert r.status_code == 200

@pytest.mark.parametrize("value", ["abc", "", "1.2", "9" * 400])
def test_an_unparseable_version_header_does_not_blow_up(client, make_clinic, monkeypatch, value):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 20)
    c = make_clinic()
    r = client.get("/api/v1/clinic", headers={**_auth(c), "X-Client": "mobile-flutter", "X-App-Version": value})
    assert r.status_code == 200

def test_an_exempt_clinic_is_let_through(client, make_clinic, monkeypatch):
    c = make_clinic()
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    monkeypatch.setattr(deps, "UPDATE_BLOCK_EXEMPT_CLINICS", frozenset({c["clinic_id"]}))
    r = client.get("/api/v1/clinic", headers={**_auth(c), "X-Client": "mobile-flutter", "X-App-Version": "1"})
    assert r.status_code == 200

@pytest.mark.parametrize("path", ["/api/v1/calls/active"])
def test_the_alerting_path_works_on_an_outdated_build(client, make_clinic, monkeypatch, path):
    # The whole point of the system. An outdated build must still show and
    # accept a waiting patient's call.
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    r = client.get(path, headers={**_auth(c), "X-Client": "mobile-flutter", "X-App-Version": "1"})
    assert r.status_code == 200

def test_acknowledging_works_on_an_outdated_build(client, make_clinic, monkeypatch):
    c = make_clinic()
    call_id = client.post("/api/v1/calls", json={"device_id": c["device_id"], "ev1527_code": c["ev1527_code"]},
                          headers={"X-Device-Key": c["device_key"]}).json()["call_id"]
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    r = client.post(f"/api/v1/calls/{call_id}/acknowledge",
                    headers={**_auth(c), "X-Client": "mobile-flutter", "X-App-Version": "1"})
    assert r.status_code == 200

def test_login_and_meta_are_reachable_by_an_outdated_build(client, make_clinic, monkeypatch):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    old = {"X-Client": "mobile-flutter", "X-App-Version": "1"}
    assert client.get("/api/v1/meta/version", headers=old).status_code == 200
    assert client.post("/api/v1/auth/login",
                       json={"email": c["nurse_email"], "password": c["nurse_password"]},
                       headers=old).status_code == 200
```

`_auth(c)` — testlar faylidagi kichik yordamchi: nurse tokeni bilan `Authorization` sarlavhasi. `make_clinic` qaytaradigan kalitlarning aniq nomlari `server/tests/conftest.py` dan olinadi.

- [ ] **Step 2: Run to verify they fail**

Run: `cd server && .venv/bin/python -m pytest tests/test_app_update.py -q`
Expected: FAIL — eski build 200 qaytaradi, 426 emas

- [ ] **Step 3: Implement `enforce_min_app_version(request: Request, clinic_id: int) -> None` in `server/app/core/deps.py` and call it from `get_clinic_user`**

`get_clinic_user` ga `request: Request` parametri qo'shiladi. Chaqiruv billing tekshiruvidan **keyin** turadi. `X-Client` aynan `"mobile-flutter"` bo'lmasa — qaytadi. `X-App-Version` ni `int()` qilishda `ValueError` bo'lsa — qaytadi. `clinic_id` istisno ro'yxatida bo'lsa — qaytadi.

- [ ] **Step 4: Run to verify they pass**

Run: `cd server && .venv/bin/python -m pytest tests/test_app_update.py -q`
Expected: PASS

- [ ] **Step 5: Run the whole server suite**

Run: `cd server && .venv/bin/python -m pytest -q`
Expected: hammasi PASS (regressiya yo'q)

- [ ] **Step 6: Commit**

```bash
git add server/app/core/deps.py server/tests/test_app_update.py
git commit -m "server: refuse outdated mobile builds, except on the alerting path"
```

---

### Task 3: Android — ilova haqidagi ma'lumot va havola ochish

**Files:**
- Modify: `mobile-flutter/android/app/src/main/kotlin/uz/boos/nursecall/MainActivity.kt` (`configureFlutterEngine` ichidagi `settings` kanali)
- Create: `mobile-flutter/lib/update/app_identity.dart`
- Test: `mobile-flutter/test/app_identity_test.dart` (create)

**Interfaces:**
- Consumes: mavjud `MethodChannel('uz.boos.nursecall/settings')`
- Produces:
  - Kotlin: `"appInfo"` → `{"versionCode": Int, "versionName": String}`; `"installSource"` → `"play"` yoki `"other"`; `"openUrl"` (arg `url: String`) → `Boolean`
  - Dart: `class AppIdentity { const AppIdentity({required String client, int? versionCode, bool fromPlay = false}); final String client; final int? versionCode; final bool fromPlay; static const AppIdentity unknown = AppIdentity(client: 'desktop-flutter'); static Future<AppIdentity> detect() }`

- [ ] **Step 1: Write the failing test**

```dart
test('a desk build identifies itself as desk and carries no version', () async {
  // The desk clients share this ApiClient and this pubspec number. If they
  // claimed to be the phone, raising the phone's minimum would black out the
  // nurses' station PC.
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  final id = await AppIdentity.detect();
  expect(id.client, 'desktop-flutter');
  expect(id.versionCode, isNull);
  debugDefaultTargetPlatformOverride = null;
});

test('a channel that answers nothing still yields a usable identity', () async {
  // An older native half, or a platform with no channel at all.
  // Never a crash on launch, and never a version that invites a block.
  final id = await AppIdentity.detect();
  expect(id.versionCode, isNull);
  expect(id.fromPlay, isFalse);
});
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd mobile-flutter && flutter test test/app_identity_test.dart`
Expected: FAIL — `AppIdentity` topilmaydi

- [ ] **Step 3: Add the three methods to the `settings` channel in `MainActivity.kt`**

`appInfo`: `packageManager.getPackageInfo(packageName, 0)`, API 28+ da `longVersionCode`, undan pastda `versionCode`. `installSource`: API 30+ da `getInstallSourceInfo().installingPackageName`, undan pastda `getInstallerPackageName()`; `"com.android.vending"` → `"play"`. `openUrl`: `Intent(Intent.ACTION_VIEW, Uri.parse(url))` + `FLAG_ACTIVITY_NEW_TASK`; `ActivityNotFoundException` → `result.success(false)`.

- [ ] **Step 4: Implement `AppIdentity` in `mobile-flutter/lib/update/app_identity.dart`**

Android'da `client: 'mobile-flutter'` va kanaldan olingan `versionCode`/`fromPlay`; boshqa platformalarda `AppIdentity.unknown`. Har bir kanal chaqiruvi `try/catch` ichida; xato → `null`/`false`.

- [ ] **Step 5: Run to verify it passes**

Run: `cd mobile-flutter && flutter test test/app_identity_test.dart`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add mobile-flutter/android/app/src/main/kotlin/uz/boos/nursecall/MainActivity.kt mobile-flutter/lib/update/app_identity.dart mobile-flutter/test/app_identity_test.dart
git commit -m "app: learn our own version, install source and how to open a link"
```

---

### Task 4: Flutter — sarlavhalar, kengaytirilgan `VersionInfo`, 426

**Files:**
- Modify: `mobile-flutter/lib/api/models.dart:148-155` (`VersionInfo`)
- Modify: `mobile-flutter/lib/api/client.dart:40-44` (`_headers`), `:49-61` (`_decode`), `:28-35` (`setToken` yonida)
- Test: `mobile-flutter/test/update_test.dart` (create, shu task'ning qismi)

**Interfaces:**
- Consumes: Task 3 dagi `AppIdentity`
- Produces:
  - `VersionInfo({required int minMobileVersion, int latestMobileVersion = 0, String updateNote = '', String updateUrl = '', String playListingUrl = '', bool playMigration = false})`
  - `ApiClient.setIdentity(AppIdentity identity)` — `setToken` namunasida
  - `ApiClient.onUpgradeRequired` — `void Function()?`, 426 kelganda chaqiriladi

- [ ] **Step 1: Write the failing tests**

```dart
test('the phone identifies itself on every request', () async {
  late Map<String, String> seen;
  final api = ApiClient(httpClient: MockClient((req) async {
    seen = req.headers;
    return http.Response('{"min_mobile_version":1}', 200);
  }))..setIdentity(const AppIdentity(client: 'mobile-flutter', versionCode: 20));
  await api.versionInfo();
  expect(seen['X-Client'], 'mobile-flutter');
  expect(seen['X-App-Version'], '20');
});

test('a desk build sends no version at all', () async {
  late Map<String, String> seen;
  final api = ApiClient(httpClient: MockClient((req) async {
    seen = req.headers;
    return http.Response('{"min_mobile_version":1}', 200);
  }))..setIdentity(AppIdentity.unknown);
  await api.versionInfo();
  expect(seen['X-Client'], 'desktop-flutter');
  expect(seen.containsKey('X-App-Version'), isFalse);
});

test('a 426 is announced once, and still throws', () async {
  var announced = 0;
  final api = ApiClient(httpClient: MockClient((_) async =>
      http.Response('{"detail":"update_required"}', 426)))
    ..onUpgradeRequired = () => announced++;
  await expectLater(api.clinic(), throwsA(isA<ApiException>()));
  expect(announced, 1);
});

test('an old server that sends only the minimum still parses', () {
  // Backward compatibility in the other direction: a client newer than its server.
  final v = VersionInfo.fromJson({'min_mobile_version': 20});
  expect(v.latestMobileVersion, 0);
  expect(v.playMigration, isFalse);
});
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd mobile-flutter && flutter test test/update_test.dart`
Expected: FAIL — `setIdentity` yo'q

- [ ] **Step 3: Extend `VersionInfo` in `lib/api/models.dart`**

Yangi maydonlar, hammasi xavfsiz default bilan (`as int? ?? 0`, `as String? ?? ''`, `as bool? ?? false`).

- [ ] **Step 4: Add `setIdentity`, the headers and the 426 hook to `lib/api/client.dart`**

`_headers` ga `X-Client` va (versiya bo'lsa) `X-App-Version` qo'shiladi. `_decode` da `r.statusCode == 426` bo'lsa `onUpgradeRequired?.call()` chaqiriladi, **so'ng odatdagidek** `ApiException` tashlanadi. `_detailUz` ga `'update_required'` → `'Ilovaning yangi versiyasi kerak'`.

- [ ] **Step 5: Run to verify they pass**

Run: `cd mobile-flutter && flutter test test/update_test.dart`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add mobile-flutter/lib/api/models.dart mobile-flutter/lib/api/client.dart mobile-flutter/test/update_test.dart
git commit -m "app: identify the client to the server and notice a 426"
```

---

### Task 5: Flutter — holat mashinasi

**Files:**
- Create: `mobile-flutter/lib/update/update_service.dart`
- Modify: `mobile-flutter/lib/settings/settings_store.dart` (banner yopilishini saqlash)
- Test: `mobile-flutter/test/update_test.dart` (extend)

**Interfaces:**
- Consumes: Task 3 `AppIdentity`, Task 4 `ApiClient.versionInfo()` / `onUpgradeRequired` / `VersionInfo`
- Produces:
  - `enum UpdateState { ok, optional, moveToPlay, blocked }`
  - `class UpdateStatus { const UpdateStatus(this.state, {this.note = '', this.actionUrl = ''}); final UpdateState state; final String note; final String actionUrl; }`
  - `class UpdateService extends ChangeNotifier { UpdateService({required ApiClient api, required SettingsStore settings, required AppIdentity identity, Duration recheckAfter = const Duration(hours: 6)}); UpdateStatus get status; bool get blockedAtStartup; bool get bannerVisible; Future<void> check({bool force = false}); void noteUpgradeRequired(); Future<void> dismissBanner(); }`
  - `SettingsStore.dismissedUpdateVersion` (`int`, default 0) va `Future<void> setDismissedUpdateVersion(int v)`

- [ ] **Step 1: Write the failing tests**

```dart
UpdateService svc(
  String body, {
  int code = 200,
  int? version = 20,
  bool fromPlay = false,
}) {
  final api = ApiClient(httpClient: MockClient((_) async => http.Response(body, code)));
  return UpdateService(
    api: api,
    settings: SettingsStore(storage: _MemoryStorage()),
    identity: AppIdentity(
      client: version == null ? 'desktop-flutter' : 'mobile-flutter',
      versionCode: version,
      fromPlay: fromPlay,
    ),
  );
}

test('a current build sees nothing', ...);              // state == ok
test('an older build than the latest gets the optional banner', ...);
test('an older build than the minimum is blocked', ...);
test('blocked outranks the play banner', ...);          // priority
test('a sideload install is told to move to Play', ...);// play_migration true, fromPlay false
test('a Play install is not told to move to Play', ...);// fromPlay true -> ok

// Review Focus 1
test('no answer at cold start never blocks', () async {
  // Offline on a ward with bad wifi must look exactly like "all fine".
  final s = svc('', code: 500);
  await s.check();
  expect(s.status.state, UpdateState.ok);
  expect(s.blockedAtStartup, isFalse);
});
test('a timeout leaves the previous state alone', ...);
test('malformed json is treated as all fine', ...);

// Review Focus 2
test('a latest version older than ours shows no banner', () async {
  // An operator typo or a rollback must not nag every phone in every clinic.
  final s = svc('{"min_mobile_version":1,"latest_mobile_version":15}', version: 20);
  await s.check();
  expect(s.status.state, UpdateState.ok);
});

// Review Focus 5
test('a minimum above the latest still offers a working button', () async {
  final s = svc('{"min_mobile_version":30,"latest_mobile_version":25,'
      '"mobile_update_url":"https://example.test/app"}', version: 20);
  await s.check();
  expect(s.status.state, UpdateState.blocked);
  expect(s.status.actionUrl, isNotEmpty);
});

test('a 426 mid-session blocks the state but not the screen', () async {
  // The blocking screen must never cover a calls screen a nurse is watching.
  final s = svc('{"min_mobile_version":1,"latest_mobile_version":1}');
  await s.check();
  s.noteUpgradeRequired();
  expect(s.status.state, UpdateState.blocked);
  expect(s.blockedAtStartup, isFalse);
});

test('a build that does not know its own version shows nothing', () async {
  // The desk clients: same ApiClient, no versionCode to compare. Passive, as
  // the design says -- never a banner, never a block.
  final s = svc('{"min_mobile_version":99,"latest_mobile_version":99,'
      '"play_migration":true}', version: null);
  await s.check();
  expect(s.status.state, UpdateState.ok);
  expect(s.blockedAtStartup, isFalse);
});

test('a dismissed banner stays dismissed for that version only', ...);
test('a recheck inside the window does not call the server again', ...);
test('force skips the window', ...);
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd mobile-flutter && flutter test test/update_test.dart`
Expected: FAIL — `UpdateService` topilmaydi

- [ ] **Step 3: Add `dismissedUpdateVersion` to `SettingsStore`**

`_dismissedUpdateKey = 'nursecall.update.dismissed'`, `load()` da o'qiladi, o'qib bo'lmasa `0`. Mavjud `setPushEnabled` namunasida.

- [ ] **Step 4: Implement `UpdateService` in `lib/update/update_service.dart`**

Ustunlik: `blocked` > `moveToPlay` > `optional` > `ok`. `check()` `recheckAfter` oralig'ini hisobga oladi (`force` uni chetlab o'tadi). Har qanday istisno → holat o'zgarmaydi. `blockedAtStartup` faqat **birinchi** `check()` `blocked` qaytarganda `true` bo'ladi. `actionUrl`: `moveToPlay` da `playListingUrl`, aks holda `updateUrl`.

- [ ] **Step 5: Run to verify they pass**

Run: `cd mobile-flutter && flutter test test/update_test.dart`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add mobile-flutter/lib/update/update_service.dart mobile-flutter/lib/settings/settings_store.dart mobile-flutter/test/update_test.dart
git commit -m "app: work out whether this build is current, behind or too old"
```

---

### Task 6: Flutter — ekran, banner va ulanish

**Files:**
- Create: `mobile-flutter/lib/update/update_screen.dart`, `mobile-flutter/lib/update/update_banner.dart`
- Modify: `mobile-flutter/lib/main.dart:206-224` (`home:`), `mobile-flutter/lib/calls/calls_screen.dart` (banner joyi)
- Modify: `RUNBOOK.md`
- Test: `mobile-flutter/test/update_screen_test.dart` (create)

**Interfaces:**
- Consumes: Task 5 `UpdateService`, `UpdateStatus`, `UpdateState`; Task 3 `openUrl`
- Produces: `UpdateScreen({required UpdateStatus status, required VoidCallback onAction})`, `UpdateBanner({required UpdateStatus status, required VoidCallback onAction, required VoidCallback onDismiss})`

- [ ] **Step 1: Write the failing widget tests**

```dart
testWidgets('the blocking screen says what to do and offers a button', ...);
testWidgets('the Play migration banner names the admin, because the nurse cannot sign back in', () async {
  // Uninstalling loses the session and the watch token, and on a shared ward
  // phone the nurse does not know the password the admin set.
  ... expect(find.textContaining('administrator'), findsOneWidget);
});
testWidgets('the optional banner can be dismissed', ...);
testWidgets('the calls screen is not covered while a call is waiting', () async {
  // blockedAtStartup == false must leave the calls list on screen.
});
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd mobile-flutter && flutter test test/update_screen_test.dart`
Expected: FAIL

- [ ] **Step 3: Build `UpdateScreen` and `UpdateBanner`**

Matnlar o'zbekcha. Bloklovchi ekran: sarlavha, sabab, `status.note` (bo'sh bo'lmasa), tugma. Play banneri alohida matn: eski ilovani o'chirish kerakligi va **administratorga murojaat qilish**. Ranglar `Palette` dan.

- [ ] **Step 4: Wire `UpdateService` into `lib/main.dart`**

`_update` yaratiladi, `_api.onUpgradeRequired = _update.noteUpgradeRequired`, sovuq ishga tushishda `unawaited(_update.check())`, `AppLifecycleState.resumed` da `check()`. `home:` da `_sessions.restored` dan keyin, `CallsScreen` dan **oldin**: `_update.blockedAtStartup` bo'lsa `UpdateScreen`.

- [ ] **Step 5: Place `UpdateBanner` in `lib/calls/calls_screen.dart`**

Chaqiruvlar ro'yxatining tepasida, mavjud ogohlantirish chizig'i namunasida.
Ko'rsatish sharti `UpdateService.bannerVisible` (u yopilganini ham hisobga
oladi). `state == blocked && !blockedAtStartup` bo'lsa yopilmaydigan variant —
`onDismiss` berilmaydi.

- [ ] **Step 6: Add the Play migration runbook section to `RUNBOOK.md`**

Admin qanday qayta kiritadi, soat qanday qayta ulanadi, nima uchun eski ilovani o'chirish kerak (imzolar boshqa).

- [ ] **Step 7: Run the whole Flutter suite and the analyzer**

Run: `cd mobile-flutter && flutter test && flutter analyze`
Expected: hammasi PASS; `flutter analyze` da yangi **error** yo'q

- [ ] **Step 8: Commit**

```bash
git add mobile-flutter/lib/update mobile-flutter/lib/main.dart mobile-flutter/lib/calls/calls_screen.dart mobile-flutter/test/update_screen_test.dart RUNBOOK.md
git commit -m "app: show the update banner, and block a build the server refuses"
```

---

### Task 7: Stendda tekshirish

**Files:** o'zgarish yo'q (tekshiruv)

**Interfaces:**
- Consumes: Task 1–6 ning hammasi

- [ ] **Step 1: Deploy the stand and build a debug APK**

Build 100.73.187.66 da (`soat-api`, `soat-pg` konteynerlari), emulyator `soat_phone` (API 34). AWS'ga tegilmaydi.

- [ ] **Step 2: `MOBILE_APP_LATEST_VERSION` ni ko'tarish**

Kutilgan: ixtiyoriy banner chiqadi; yopilsa yo'qoladi; ilova qayta ochilganda qaytmaydi.

- [ ] **Step 3: `MOBILE_APP_MIN_VERSION` ni ko'tarish, ilova ochiq turganda**

Kutilgan: chaqiruvlar ekrani **ochiq qoladi**, yopilmaydigan ogohlantirish chizig'i chiqadi, va kutayotgan chaqiruvni qabul qilish baribir ishlaydi.

- [ ] **Step 4: Restart the app**

Kutilgan: bloklovchi ekran chiqadi, tugma yuklash sahifasini ochadi.

- [ ] **Step 5: Add the clinic to `UPDATE_BLOCK_EXEMPT_CLINICS`, restart the API, reopen the app**

Kutilgan: blok yo'qoladi.

- [ ] **Step 6: Record the results**

`docs/TEST-2026-12-10.md` ga yoziladi: nima sinaldi, nima chiqdi.

- [ ] **Step 7: Commit**

```bash
git add docs/TEST-2026-12-10.md
git commit -m "docs: record the update-flow verification on the stand"
```
