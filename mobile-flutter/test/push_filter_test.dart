// Which pushes are shown, which are dropped, and what happens when the phone
// cannot tell. The rule throughout: say no only when certain.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nursecall/api/client.dart';
import 'package:nursecall/push/push_service.dart';

String jwt(Map<String, Object?> claims) {
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part(claims)}.sig';
}

String session({int? clinic = 1, String? token}) => jsonEncode({
  'access_token': token ?? jwt({'sub': '7'}),
  'role': 'nurse',
  'name': 'Nurse',
  'clinic_id': clinic,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pushBelongsToSession', () {
    const call = {'call_id': '5', 'clinic_id': '1', 'staff_id': '7'};

    bool belongs(Map<String, dynamic> data, {String? push, String? raw}) =>
        pushBelongsToSession(data, pushSetting: push, rawSession: raw);

    test('the signed-in nurse hears her own call', () {
      expect(belongs(call, raw: session()), isTrue);
    });

    test('nobody signed in means nobody to ring for', () {
      expect(belongs(call, raw: null), isFalse);
    });

    test('notifications switched off are off', () {
      expect(belongs(call, push: 'off', raw: session()), isFalse);
    });

    test('another clinic or another nurse is refused', () {
      expect(belongs(call, raw: session(clinic: 2)), isFalse);
      expect(belongs(call, raw: session(token: jwt({'sub': '8'}))), isFalse);
    });

    test('a session that cannot be read rings rather than drops', () {
      // The old filter answered "no" to every one of these, and a real call
      // disappeared without a notification or a log line.
      expect(belongs(call, raw: 'not json'), isTrue);
      expect(belongs(call, raw: session(token: 'opaque-token')), isTrue);
      expect(belongs(call, raw: session(token: jwt({'name': 'x'}))), isTrue);
    });

    test('a push that names nobody is for whoever is signed in', () {
      expect(belongs({'call_id': '5'}, raw: session()), isTrue);
    });
  });

  group('staleCallNotificationIds', () {
    test('answered calls go, waiting ones stay', () {
      expect(
        staleCallNotificationIds(
          const [
            ActiveNotification(id: 1, channelId: callsChannelId),
            ActiveNotification(id: 2, channelId: callsChannelId),
          ],
          {2},
        ),
        [1],
      );
    });

    test('the alarm service notification is never treated as a call', () {
      expect(
        staleCallNotificationIds(const [
          ActiveNotification(id: -7301, channelId: alarmServiceChannelId),
          ActiveNotification(id: 7301, channelId: alarmServiceChannelId),
        ], const {}),
        isEmpty,
      );
    });
  });

  group('registering this phone', () {
    PushService service(Future<void> Function() initializer) => PushService(
      ApiClient()..setToken('account-token'),
      attemptTimeout: const Duration(milliseconds: 30),
      initializer: initializer,
    );

    test('an attempt that fails says the phone will not ring', () async {
      final push = service(() async => throw StateError('no play services'));
      var notified = 0;
      push.addListener(() => notified++);
      expect(push.registrationFailed, isFalse);
      await push.register();
      expect(push.registrationFailed, isTrue);
      expect(push.registered, isFalse);
      expect(notified, greaterThan(0));
      push.dispose();
    });

    test(
      'an attempt that never comes back fails too, and is not reused',
      () async {
        // getToken or the permission prompt hanging: the attempt used to stay
        // "in progress" for ever, the banner stayed silent, and every retry
        // waited on the same stuck future.
        var attempts = 0;
        final push = service(() {
          attempts++;
          return Completer<void>().future;
        });
        final first = push.register();
        expect(push.registrationFailed, isFalse); // still out: no warning yet
        await first;
        expect(push.registrationFailed, isTrue);
        await push.register();
        expect(attempts, 2);
        push.dispose();
      },
    );

    test('switching notifications off clears the failure', () async {
      final push = service(() async => throw StateError('no play services'));
      await push.register();
      expect(push.registrationFailed, isTrue);
      push.setWanted(false);
      expect(push.registrationFailed, isFalse);
      push.dispose();
    });
  });

  group('a push while the app is open', () {
    late PushService push;
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({
        'nursecall.session': session(),
      });
      push = PushService(ApiClient())..setWanted(true);
    });
    tearDown(() => push.dispose());

    test(
      'tells the feed at once, because the alert itself is silent',
      () async {
        var refreshed = 0;
        push.onForegroundCall = () => refreshed++;
        await push.handleForeground({
          'call_id': '5',
          'room_number': '101',
          'floor': '1',
          'clinic_id': '1',
          'staff_id': '7',
        });
        expect(refreshed, 1);
      },
    );

    test('a cancellation refreshes too, so the card goes', () async {
      var refreshed = 0;
      push.onForegroundCall = () => refreshed++;
      await push.handleForeground({'type': 'ack', 'call_id': '5'});
      expect(refreshed, 1);
    });

    test('another nurse\'s push does not', () async {
      var refreshed = 0;
      push.onForegroundCall = () => refreshed++;
      await push.handleForeground({
        'call_id': '5',
        'room_number': '101',
        'clinic_id': '1',
        'staff_id': '8',
      });
      expect(refreshed, 0);
    });

    test('a phone that was never asked to register has not failed', () {
      // No account token, so no attempt has been made: nothing to warn about.
      expect(push.registrationFailed, isFalse);
      expect(push.wanted, isTrue);
    });
  });
}
