// The profile settings, tested where the subtlety actually is.
//
// Not the layout -- that is checked by screenshot -- but the two pieces of
// logic a nurse's safety rests on: whether the app is honest about Android
// being about to swallow a call, and whether a preference survives storage
// that refuses to answer.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nursecall/settings/settings_store.dart';

NotificationState _state({
  bool appEnabled = true,
  bool channelExists = true,
  int channelImportance = 4,
  bool dndActive = false,
  bool canBypassDnd = true,
  bool fullScreenAllowed = true,
}) => NotificationState(
  appEnabled: appEnabled,
  channelExists: channelExists,
  channelImportance: channelImportance,
  dndActive: dndActive,
  canBypassDnd: canBypassDnd,
  fullScreenAllowed: fullScreenAllowed,
);

void main() {
  group('NotificationState', () {
    test('a revoked lock-screen permission is reported, not swallowed', () {
      // Android 14 grants the full-screen intent only to apps Play has accepted
      // as alarm or call apps, and the nurse can take it away afterwards. Nothing
      // throws when she does: the call still sounds, but a locked phone in a
      // pocket stops showing the room number, and the app used to have no idea.
      final s = _state(fullScreenAllowed: false);
      expect(s.lockScreenProblem, contains('Qulflangan ekranda'));
      // Not in `problem`: that one is reserved for a call nobody can hear.
      expect(s.problem, isNull);
    });

    test('losing the lock screen does not claim the call is inaudible', () {
      // willAlert is about hearing the call. The sound is untouched here, so
      // saying otherwise would send a nurse hunting for a volume problem that
      // does not exist.
      expect(_state(fullScreenAllowed: false).willAlert, isTrue);
    });

    test('a problem that actually silences the call outranks the lock screen', () {
      final s = _state(appEnabled: false, fullScreenAllowed: false);
      expect(
        ringProblem(pushEnabled: true, registrationFailed: false, notif: s),
        contains('Bildirishnomalar'),
      );
    });

    test('a phone that never registered outranks the lock screen too', () {
      // Both are wrong at once. The nurse must hear about the calls that are
      // not coming at all before the ones that come without lighting the screen.
      final s = _state(fullScreenAllowed: false);
      expect(
        ringProblem(pushEnabled: true, registrationFailed: true, notif: s),
        contains('ro‘yxatdan o‘tmadi'),
      );
    });

    test('the lock screen is reported when it is the only thing wrong', () {
      expect(
        ringProblem(
          pushEnabled: true,
          registrationFailed: false,
          notif: _state(fullScreenAllowed: false),
        ),
        contains('Qulflangan ekranda'),
      );
    });

    test('a native side that does not know the key is not read as broken', () {
      // An older build of the Android half omits fullScreenAllowed entirely.
      // Absent must mean "unknown, assume fine", never "the lock screen is dead".
      final s = NotificationState.fromMap({
        'appEnabled': true,
        'channelExists': true,
        'channelImportance': 4,
      });
      expect(s.fullScreenAllowed, isTrue);
      expect(s.problem, isNull);
      expect(s.lockScreenProblem, isNull);
    });

    test('a healthy handset reports no problem', () {
      final s = _state();
      expect(s.willAlert, isTrue);
      expect(s.problem, isNull);
    });

    test('notifications off for the app silences everything', () {
      final s = _state(appEnabled: false);
      expect(s.willAlert, isFalse);
      expect(s.problem, contains('Bildirishnomalar'));
    });

    test('a lowered channel is reported even though it still shows', () {
      // Importance 3 still posts a notification, but it does not take over the
      // screen -- which, for a sleeping phone on a ward desk, is the same as
      // not arriving. This is the case most likely to be missed.
      final s = _state(channelImportance: 3);
      expect(s.willAlert, isFalse);
      expect(s.problem, contains('pasaytirilgan'));
    });

    test('a muted channel is reported as off, not as lowered', () {
      final s = _state(channelImportance: 0);
      expect(s.problem, contains('o‘chirilgan'));
      expect(s.problem, isNot(contains('pasaytirilgan')));
    });

    test('Do Not Disturb counts only when this app cannot bypass it', () {
      expect(_state(dndActive: true, canBypassDnd: true).willAlert, isTrue);
      final blocked = _state(dndActive: true, canBypassDnd: false);
      expect(blocked.willAlert, isFalse);
      expect(blocked.problem, contains('Bezovta'));
    });

    test('the app being off outranks every other fault', () {
      // Order matters: fixing DND first would leave the nurse still deaf.
      final s = _state(
        appEnabled: false,
        channelImportance: 0,
        dndActive: true,
        canBypassDnd: false,
      );
      expect(s.problem, contains('Bildirishnomalar'));
    });

    test('a channel not yet created is not treated as a fault', () {
      // Before the first call the channel does not exist; importance -1 must
      // not be read as "somebody turned it down".
      final s = _state(channelExists: false, channelImportance: -1);
      expect(s.willAlert, isTrue);
      expect(s.problem, isNull);
    });

    test('the unknown default assumes the phone will ring', () {
      expect(NotificationState.unknown.willAlert, isTrue);
      expect(NotificationState.unknown.problem, isNull);
    });
  });

  group('SettingsStore', () {
    // No secure-storage plugin is registered under the test binding, so every
    // read and write throws MissingPluginException. That is exactly the case
    // the store has to survive: a handset whose keystore will not answer.
    TestWidgetsFlutterBinding.ensureInitialized();

    test(
      'unreadable storage leaves the safe defaults and still loads',
      () async {
        final s = SettingsStore();
        await s.load();
        expect(s.loaded, isTrue);
        expect(s.themeMode, ThemeMode.system);
        expect(
          s.pushEnabled,
          isTrue,
          reason: 'silence must never be a default',
        );
      },
    );

    test('a failed write does not lose the choice in this session', () async {
      final s = SettingsStore();
      var notified = 0;
      s.addListener(() => notified++);

      await s.setThemeMode(ThemeMode.light);
      expect(s.themeMode, ThemeMode.light);
      await s.setPushEnabled(false);
      expect(s.pushEnabled, isFalse);
      expect(notified, 2);
    });

    test('setting the value already held notifies nobody', () async {
      final s = SettingsStore();
      var notified = 0;
      s.addListener(() => notified++);
      await s.setThemeMode(ThemeMode.system);
      await s.setPushEnabled(true);
      expect(notified, 0);
    });
  });
}
