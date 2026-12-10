import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The handful of things a nurse may choose, kept across restarts.
///
/// Deliberately short. Every option on a shared ward phone is something two
/// people can set differently and a third can be confused by, so each one here
/// has to earn its place: the theme, because daylight and a dark corridor are
/// genuinely different rooms, and whether this handset rings at all, because a
/// nurse going off shift needs a way to stop it that is not uninstalling the app.
class SettingsStore extends ChangeNotifier {
  SettingsStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _themeKey = 'nursecall.theme';
  static const _pushKey = 'nursecall.push';
  static const _dismissedUpdateKey = 'nursecall.update.dismissed';
  // Its own key. The two banners are dismissed against different numbers -- a
  // release for one, this phone's own version for the other -- and sharing a
  // counter meant waving away a release could silently suppress the Play
  // migration notice on exactly the side-loaded phones it was written for.
  static const _dismissedPlayKey = 'nursecall.update.play_dismissed';

  final FlutterSecureStorage _storage;

  ThemeMode _themeMode = ThemeMode.system;
  bool _pushEnabled = true;
  int _dismissedUpdateVersion = 0;
  int _dismissedPlayVersion = 0;
  bool _loaded = false;

  ThemeMode get themeMode => _themeMode;

  /// Whether this handset should receive call notifications at all. Switching it
  /// off unregisters the push token rather than merely hiding alerts, so the
  /// server stops sending to a phone nobody is carrying.
  bool get pushEnabled => _pushEnabled;

  /// The release the nurse has already waved away, so the optional banner
  /// does not reappear on every launch. Stored as the version number rather
  /// than a flag: the next release has a higher number and asks again by
  /// itself, with no reset to remember.
  int get dismissedUpdateVersion => _dismissedUpdateVersion;

  /// The version this phone was running when the Play migration banner was
  /// waved away.
  int get dismissedPlayVersion => _dismissedPlayVersion;

  bool get loaded => _loaded;

  Future<void> load() async {
    try {
      final theme = await _storage.read(key: _themeKey);
      _themeMode = switch (theme) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      _pushEnabled = (await _storage.read(key: _pushKey)) != 'off';
      _dismissedUpdateVersion =
          int.tryParse(await _storage.read(key: _dismissedUpdateKey) ?? '') ?? 0;
      _dismissedPlayVersion =
          int.tryParse(await _storage.read(key: _dismissedPlayKey) ?? '') ?? 0;
    } catch (_) {
      // Unreadable storage means defaults, not a crash on launch. The defaults
      // are the safe ones: follow the system, and ring.
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (mode == _themeMode) return;
    _themeMode = mode;
    notifyListeners();
    try {
      await _storage.write(
        key: _themeKey,
        value: switch (mode) {
          ThemeMode.light => 'light',
          ThemeMode.dark => 'dark',
          ThemeMode.system => 'system',
        },
      );
    } catch (_) {}
  }

  /// Held in memory first, written after, like every other setting here: on a
  /// handset whose storage refuses writes the nurse still gets the banner she
  /// dismissed to stay dismissed for this session.
  Future<void> setDismissedUpdateVersion(int version) async {
    if (version == _dismissedUpdateVersion) return;
    _dismissedUpdateVersion = version;
    notifyListeners();
    try {
      await _storage.write(key: _dismissedUpdateKey, value: '$version');
    } catch (_) {}
  }

  Future<void> setDismissedPlayVersion(int version) async {
    if (version == _dismissedPlayVersion) return;
    _dismissedPlayVersion = version;
    notifyListeners();
    try {
      await _storage.write(key: _dismissedPlayKey, value: '$version');
    } catch (_) {}
  }

  Future<void> setPushEnabled(bool on) async {
    if (on == _pushEnabled) return;
    _pushEnabled = on;
    notifyListeners();
    try {
      await _storage.write(key: _pushKey, value: on ? 'on' : 'off');
    } catch (_) {}
  }
}

/// What Android will actually do with a call alert on this handset.
///
/// Read from the system rather than assumed, because three separate things can
/// each silence a call on their own and none of them is visible from inside the
/// app: notifications switched off for the app, the channel lowered or muted
/// after it was created, and Do Not Disturb — which silences even the alarm
/// channel unless this app has been let through.
@immutable
class NotificationState {
  const NotificationState({
    required this.appEnabled,
    required this.channelExists,
    required this.channelImportance,
    required this.dndActive,
    required this.canBypassDnd,
    this.alarmVolume = -1,
    this.backgroundRestricted = false,
    this.fullScreenAllowed = true,
  });

  final bool appEnabled;
  final bool channelExists;

  /// Android's own scale. 4 is the max this app asks for; anything lower means
  /// somebody turned it down and the alert will not interrupt.
  final int channelImportance;

  final bool dndActive;
  final bool canBypassDnd;

  /// The alarm stream's volume, which is the stream a call plays on. -1 when
  /// the system was not asked. Zero is the quietest way to miss a call: every
  /// other setting reads as fine and nothing can be heard.
  final int alarmVolume;

  /// The user (or the handset maker's battery manager, where it reports it)
  /// has restricted this app in the background. Android then holds back the
  /// push that is supposed to wake it.
  final bool backgroundRestricted;

  /// Android 14+ may show a call over the lock screen only while this is true.
  /// Play grants it at install to apps it has accepted as alarm or call apps,
  /// and the nurse can revoke it afterwards in system settings. Losing it is
  /// silent: the call still sounds, but a locked phone no longer lights up with
  /// the room number, so a phone in a pocket tells her nothing until she picks
  /// it up. Always true below Android 14, where it cannot be withheld.
  final bool fullScreenAllowed;

  static const unknown = NotificationState(
    appEnabled: true,
    channelExists: false,
    channelImportance: -1,
    dndActive: false,
    canBypassDnd: true,
  );

  /// True only when nothing is standing between a call and the nurse hearing it.
  ///
  /// Deliberately not affected by [fullScreenAllowed]: without it the call is
  /// still audible, it just stops taking over the lock screen. That is a real
  /// loss and [lockScreenProblem] reports it, but it is not the same failure as
  /// a call nobody can hear, and folding the two together would make this getter
  /// mean two things at once.
  bool get willAlert =>
      appEnabled &&
      (!channelExists || channelImportance >= 4) &&
      (!dndActive || canBypassDnd) &&
      alarmVolume != 0 &&
      !backgroundRestricted;

  /// The single most important thing wrong, in the order it silences a call.
  String? get problem {
    if (!appEnabled) return 'Bildirishnomalar o‘chirilgan';
    if (channelExists && channelImportance <= 0) {
      return 'Chaqiruv bildirishnomasi o‘chirilgan';
    }
    if (channelExists && channelImportance < 4) {
      return 'Chaqiruv bildirishnomasi pasaytirilgan — ekranda chiqmaydi';
    }
    if (dndActive && !canBypassDnd) {
      return '“Bezovta qilmang” yoqilgan — chaqiruv ovozi eshitilmaydi';
    }
    if (alarmVolume == 0) {
      return 'Signal (budilnik) ovozi nolga tushirilgan — chaqiruv eshitilmaydi';
    }
    if (backgroundRestricted) {
      return 'Batareya cheklovi yoqilgan — ilova yopiq bo‘lsa chaqiruv kelmaydi';
    }
    return null;
  }

  /// The lock screen no longer lights up, reported apart from [problem].
  ///
  /// Kept separate because it is a lesser failure than anything in [problem]:
  /// the call still arrives and is still heard. Folding it in would let it
  /// outrank a phone that never registered with the server -- the nurse would
  /// read about her lock screen while the real news was that no call is coming
  /// at all.
  String? get lockScreenProblem => fullScreenAllowed
      ? null
      : 'Qulflangan ekranda chaqiruv chiqmaydi — ovoz keladi, lekin xona '
            'raqamini ko‘rish uchun telefonni ochish kerak';

  factory NotificationState.fromMap(Map<dynamic, dynamic> m) =>
      NotificationState(
        appEnabled: m['appEnabled'] as bool? ?? true,
        channelExists: m['channelExists'] as bool? ?? false,
        channelImportance: m['channelImportance'] as int? ?? -1,
        dndActive: m['dndActive'] as bool? ?? false,
        canBypassDnd: m['canBypassDnd'] as bool? ?? true,
        alarmVolume: m['alarmVolume'] as int? ?? -1,
        backgroundRestricted: m['backgroundRestricted'] as bool? ?? false,
        // Defaults true: an older native side does not send the key at all, and
        // a missing answer must not be read as "the lock screen is broken".
        fullScreenAllowed: m['fullScreenAllowed'] as bool? ?? true,
      );
}

/// Why this phone will not ring for a call while the app is closed, or null
/// when nothing known stands in the way.
///
/// One answer for the calls screen and the profile, so the two cannot
/// disagree -- the profile used to say "all is well" from the system settings
/// alone, on a phone the server had never been able to register.
String? ringProblem({
  required bool pushEnabled,
  required bool registrationFailed,
  required NotificationState notif,
}) {
  // Switched off by the nurse herself. That is a choice, said plainly next to
  // the switch; a red warning is for a phone that is meant to ring and will
  // not.
  if (!pushEnabled) return null;
  if (notif.problem case final problem?) return problem;
  if (registrationFailed) {
    return 'Bu telefon serverda ro‘yxatdan o‘tmadi — ilova yopiq bo‘lsa chaqiruv kelmaydi';
  }
  // Last of all: everything above means a call that is never heard, this one
  // means a call that is heard but not shown on a locked screen.
  return notif.lockScreenProblem;
}
