// Smaller fixes, each with the scenario that used to go wrong.

import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nursecall/admin/staff_screen.dart';
import 'package:nursecall/api/client.dart';
import 'package:nursecall/api/live_socket.dart';
import 'package:nursecall/api/models.dart';
import 'package:nursecall/auth/session_store.dart';
import 'package:nursecall/calls/alarm_service.dart';
import 'package:nursecall/settings/settings_store.dart';
import 'package:nursecall/wear/wear_service.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Backend implements AlarmBackend, AlarmProbe {
  bool refuse = false;
  bool ringing = true;
  final starts = <Set<int>>[];

  @override
  Future<void> start(Set<int> callIds, List<Call> arrived) async {
    starts.add(callIds);
    if (refuse) throw const AlarmRefused();
  }

  @override
  Future<void> stop() async {}

  @override
  Future<bool> isRinging() async => ringing;
}

class _CountingBackend implements AlarmBackend {
  int stops = 0;
  final arrived = <List<int>>[];

  @override
  Future<void> start(Set<int> callIds, List<Call> arrived) async =>
      this.arrived.add([for (final c in arrived) c.callId]);

  @override
  Future<void> stop() async => stops++;
}

class _Channel implements WebSocketChannel {
  final readiness = Completer<void>();
  final controller = StreamController<dynamic>();
  @override
  Future<void> get ready => readiness.future;
  @override
  Stream<dynamic> get stream => controller.stream;
  @override
  int? closeCode;
  @override
  WebSocketSink get sink => _Sink(controller);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sink implements WebSocketSink {
  _Sink(this.controller);
  final StreamController<dynamic> controller;
  @override
  Future<void> close([int? code, String? reason]) async {
    if (!controller.isClosed) controller.close();
  }

  @override
  void add(dynamic data) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _notifOk = NotificationState(
  appEnabled: true,
  channelExists: true,
  channelImportance: 4,
  dndActive: false,
  canBypassDnd: false,
  alarmVolume: 5,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the watch and the demo', () {
    test('a real session is handed to the watch', () {
      expect(watchTokenFor(accessToken: 'jwt', isGuest: false), 'jwt');
    });

    test('the demo token never is, and nobody means nothing', () {
      // The watch stores whatever arrives. The demo's placeholder used to
      // overwrite the session of a watch a nurse was wearing.
      expect(
        watchTokenFor(accessToken: 'demo_guest_token', isGuest: true),
        isNull,
      );
      expect(watchTokenFor(accessToken: null, isGuest: false), isNull);
      expect(watchTokenFor(accessToken: '', isGuest: false), isNull);
    });
  });

  group('alarm state', () {
    late _Backend backend;
    setUp(() {
      backend = _Backend();
      AlarmService.instance.backend = backend;
    });
    tearDown(() => AlarmService.instance.stopAlarm());

    test('a refused start is not reported as ringing', () async {
      backend.refuse = true;
      await AlarmService.instance.sync({1});
      expect(AlarmService.instance.isPlaying, isFalse);
    });

    test('coming back to the app sends the same calls again', () async {
      // Refused in the background, unchanged set on return: it used to be
      // skipped as "already told", and nothing rang in the foreground.
      backend.refuse = true;
      await AlarmService.instance.sync({1});
      await AlarmService.instance.sync({1});
      expect(backend.starts.length, 1);
      backend.refuse = false;
      AlarmService.instance.invalidate();
      await AlarmService.instance.sync({1});
      expect(backend.starts.length, 2);
      expect(AlarmService.instance.isPlaying, isTrue);
    });

    test('coming back with nothing waiting still sends a stop', () async {
      // The service may be ringing for a set this side has lost track of.
      // "Nothing was ringing" used to be taken at its word and no stop sent.
      final stopping = _CountingBackend();
      AlarmService.instance.backend = stopping;
      await AlarmService.instance.sync({});
      expect(stopping.stops, 0);
      AlarmService.instance.invalidate();
      await AlarmService.instance.sync({});
      expect(stopping.stops, 1);
      await AlarmService.instance.sync({});
      expect(stopping.stops, 1);
    });

    test(
      'a resend does not announce calls that were already ringing',
      () async {
        final a = Call(
          callId: 1,
          roomNumber: '101',
          floor: 1,
          createdAt: DateTime.utc(2026, 10, 1, 12),
          status: 'active',
        );
        final counting = _CountingBackend();
        AlarmService.instance.backend = counting;
        await AlarmService.instance.sync({1}, calls: [a]);
        AlarmService.instance.invalidate();
        await AlarmService.instance.sync({1}, calls: [a]);
        expect(counting.arrived, [
          [1],
          <int>[],
        ]);
      },
    );

    test('an alarm muted behind its back is found out when asked', () async {
      await AlarmService.instance.sync({1});
      expect(AlarmService.instance.isPlaying, isTrue);
      backend.ringing = false; // "Ovozni o‘chirish" on the notification
      expect(await AlarmService.instance.confirmPlaying(), isFalse);
      expect(AlarmService.instance.isPlaying, isFalse);
    });
  });

  group('why this phone will not ring', () {
    test('nothing wrong says nothing', () {
      expect(
        ringProblem(
          pushEnabled: true,
          registrationFailed: false,
          notif: _notifOk,
        ),
        isNull,
      );
    });

    test('a phone the server could not register is said to be one', () {
      expect(
        ringProblem(
          pushEnabled: true,
          registrationFailed: true,
          notif: _notifOk,
        ),
        contains('ro‘yxatdan o‘tmadi'),
      );
    });

    test('a switch the nurse turned off herself is not a fault', () {
      // A choice, said next to the switch. The red banner is for a phone that
      // is meant to ring and will not.
      expect(
        ringProblem(
          pushEnabled: false,
          registrationFailed: true,
          notif: NotificationState.fromMap(const {'appEnabled': false}),
        ),
        isNull,
      );
    });

    test('a silenced alarm stream and a battery restriction are faults', () {
      final muted = NotificationState.fromMap(const {
        'appEnabled': true,
        'channelExists': true,
        'channelImportance': 4,
        'alarmVolume': 0,
      });
      expect(muted.willAlert, isFalse);
      expect(muted.problem, contains('nolga'));

      final restricted = NotificationState.fromMap(const {
        'appEnabled': true,
        'channelExists': true,
        'channelImportance': 4,
        'alarmVolume': 4,
        'backgroundRestricted': true,
      });
      expect(restricted.willAlert, isFalse);
      expect(restricted.problem, contains('Batareya'));
    });

    test('an older native side that reports neither is not a fault', () {
      final legacy = NotificationState.fromMap(const {
        'appEnabled': true,
        'channelExists': true,
        'channelImportance': 4,
      });
      expect(legacy.problem, isNull);
    });
  });

  group('session', () {
    const stored =
        '{"access_token":"original","role":"nurse","name":"Nurse","clinic_id":1}';
    setUp(
      () => FlutterSecureStorage.setMockInitialValues({
        'nursecall.session': stored,
      }),
    );

    test('a cleanup that never finishes cannot hold a sign-out open', () async {
      final api = ApiClient();
      final store = SessionStore(
        api,
        cleanupTimeout: const Duration(milliseconds: 20),
      );
      await store.restore();
      store.beforeSignOut = () => Completer<void>().future;
      await store.signOut();
      expect(store.isSignedIn, isFalse);
      expect(api.accessToken, isNull);
      api.close();
    });

    test('the token is not renewed on every return to the app', () async {
      var renewals = 0;
      final api = ApiClient(
        httpClient: MockClient((req) async {
          renewals++;
          return http.Response(stored.replaceFirst('original', 'renewed'), 200);
        }),
      );
      final store = SessionStore(api);
      await store.restore();
      await store.renew();
      await store.renew();
      await store.renew();
      expect(renewals, 1);
      expect(api.accessToken, 'renewed');
    });

    test('a renewal that failed may be tried again', () async {
      var attempts = 0;
      final api = ApiClient(
        httpClient: MockClient((req) async {
          if (++attempts == 1) throw http.ClientException('no net');
          return http.Response(stored.replaceFirst('original', 'renewed'), 200);
        }),
      );
      final store = SessionStore(api);
      await store.restore();
      await store.renew();
      expect(api.accessToken, 'original');
      await store.renew();
      expect(api.accessToken, 'renewed');
    });
  });

  group('live socket', () {
    testWidgets('a 4503 close is a dropped line, and reconnects', (
      tester,
    ) async {
      final channels = <_Channel>[];
      final protocols = <List<String>>[];
      final states = <bool>[];
      var current = 'first';
      final socket = LiveSocket(
        onEvent: (_) {},
        onStateChanged: states.add,
        connector: (_, p) {
          protocols.add(p.toList());
          final c = _Channel();
          channels.add(c);
          return c;
        },
      )..tokenProvider = () => current;
      socket.connect('ignored-once-a-provider-exists');
      channels[0].readiness.complete();
      await tester.pump();
      expect(states, [true]);

      // The server could not check the session and says so with 4503.
      current = 'renewed';
      channels[0].closeCode = 4503;
      await channels[0].controller.close();
      await tester.pump();
      expect(states, [true, false]);
      await tester.pump(const Duration(seconds: 1));
      expect(channels.length, 2);
      // ...and the retry carries the token that is current now.
      expect(protocols[0], ['bearer', 'first']);
      expect(protocols[1], ['bearer', 'renewed']);
      socket.dispose();
      channels[1].readiness.complete();
      await tester.pump();
    });
  });

  test('a floor with no rooms left can still be unticked', () {
    // Rooms on 1 and 2; the nurse is assigned to 5, whose rooms were removed.
    expect(floorChoices([2, 1, 1], [5]), [1, 2, 5]);
    expect(floorChoices([1, 2], const []), [1, 2]);
  });
}
