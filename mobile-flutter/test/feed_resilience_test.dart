// The ways the board used to go quiet without saying so: a call hidden by an
// acknowledgement that never landed, a poll that superseded itself for ever,
// a floor filter with no pills left to undo it.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nursecall/api/client.dart';
import 'package:nursecall/api/live_socket.dart';
import 'package:nursecall/api/models.dart';
import 'package:nursecall/calls/calls_feed.dart';
import 'package:nursecall/calls/calls_screen.dart';

String calls(List<int> ids) =>
    '[${ids.map((id) => '{"call_id":$id,"room_number":"10$id","floor":1,"created_at":"2026-10-01T12:0$id:00Z","status":"active"}').join(',')}]';

Call onFloor(int id, int floor) => Call(
  callId: id,
  roomNumber: '${floor}0$id',
  floor: floor,
  createdAt: DateTime.utc(2026, 10, 1, 12),
  status: 'active',
);

class _QuietSocket extends LiveSocket {
  _QuietSocket({required super.onEvent, required super.onStateChanged});
  @override
  void connect(String token) {}
  @override
  void dispose() {}
}

void main() {
  group('an answer that fails after the feed was stopped', () {
    test('brings the call back when the feed starts again', () async {
      // Tap, pocket the phone, and the request times out: the feed has been
      // stopped in between. The id used to stay in the pending set for good,
      // and every later refresh filtered a waiting patient off the board.
      final post = Completer<http.Response>();
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient(
            (req) async => req.method == 'POST'
                ? post.future
                : http.Response(
                    req.url.path == '/api/v1/calls/active' ? calls([1]) : '{}',
                    200,
                  ),
          ),
        ),
        onUnauthorized: () {},
      );
      await feed.refresh();
      expect(feed.calls.single.callId, 1);

      final answering = feed.acknowledge(1);
      expect(feed.calls, isEmpty);
      feed.stop();
      post.complete(http.Response('{"detail":"boom"}', 500));
      await expectLater(answering, throwsA(anything));
      // Back at once, even stopped: a hidden call is the worse error.
      expect(feed.calls.single.callId, 1);

      feed.start();
      await feed.refresh();
      expect(feed.calls.single.callId, 1);
      feed.dispose();
    });

    test('does not hand the call to the next nurse after a reset', () async {
      final post = Completer<http.Response>();
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient(
            (req) async => req.method == 'POST'
                ? post.future
                : http.Response(calls([1]), 200),
          ),
        ),
        onUnauthorized: () {},
      );
      await feed.refresh();
      final answering = feed.acknowledge(1);
      feed.reset();
      post.complete(http.Response('{"detail":"boom"}', 500));
      await answering;
      expect(feed.calls, isEmpty);
      feed.dispose();
    });
  });

  test('a list read before the answer landed cannot put the card back', () async {
    // Answer, stop, start again: the restart's own read of the list was taken
    // while the call was still waiting on the server. Once the answer lands
    // the id is no longer pending, so that read has to be thrown away.
    final post = Completer<http.Response>();
    final stale = Completer<http.Response>();
    var reads = 0;
    final feed = CallsFeed(
      ApiClient(
        httpClient: MockClient((req) async {
          if (req.method == 'POST') return post.future;
          if (req.url.path != '/api/v1/calls/active') {
            return http.Response('{}', 200);
          }
          return switch (++reads) {
            1 => http.Response(calls([1]), 200),
            2 => stale.future,
            _ => http.Response('[]', 200),
          };
        }),
      ),
      onUnauthorized: () {},
    );
    await feed.refresh();
    final answering = feed.acknowledge(1);
    feed.stop();
    feed.start();
    await pumpEventQueue(); // the restart's read is out
    expect(reads, 2);

    post.complete(
      http.Response(
        '{"call_id":1,"status":"acknowledged","acknowledged_at":"2026-10-01T12:05:00Z"}',
        200,
      ),
    );
    await answering;
    stale.complete(http.Response(calls([1]), 200));
    await pumpEventQueue();
    expect(feed.calls, isEmpty);
    // ...and the list was asked for again rather than left to the next poll.
    expect(reads, 3);
    feed.dispose();
  });

  test(
    'a failed answer on a restarted feed is checked against the server',
    () async {
      final post = Completer<http.Response>();
      var reads = 0;
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient((req) async {
            if (req.method == 'POST') return post.future;
            if (req.url.path != '/api/v1/calls/active') {
              return http.Response('{}', 200);
            }
            reads++;
            return http.Response(calls([1]), 200);
          }),
        ),
        onUnauthorized: () {},
      );
      await feed.refresh();
      final answering = feed.acknowledge(1);
      feed.stop();
      feed.start();
      await pumpEventQueue();
      final before = reads;
      post.complete(http.Response('{"detail":"boom"}', 500));
      await expectLater(answering, throwsA(anything));
      expect(reads, greaterThan(before));
      expect(feed.calls.single.callId, 1);
      feed.dispose();
    },
  );

  test(
    'a failed answer after dispose does not touch a dead notifier',
    () async {
      final post = Completer<http.Response>();
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient(
            (req) async => req.method == 'POST'
                ? post.future
                : http.Response(calls([1]), 200),
          ),
        ),
        onUnauthorized: () {},
      );
      await feed.refresh();
      final answering = feed.acknowledge(1);
      feed.dispose();
      post.complete(http.Response('{"detail":"boom"}', 500));
      // The original error, not "used after being disposed".
      await expectLater(answering, throwsA(isA<ApiException>()));
    },
  );

  group('coming back to the app', () {
    ({CallsFeed feed, List<int> sockets, List<int> reads}) build() {
      final sockets = <int>[];
      final reads = <int>[];
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient((req) async {
            if (req.url.path == '/api/v1/calls/active') reads.add(1);
            return http.Response(
              req.url.path == '/api/v1/calls/active' ? '[]' : '{}',
              200,
            );
          }),
        ),
        onUnauthorized: () {},
        socketFactory: (event, state) {
          sockets.add(1);
          return _QuietSocket(onEvent: event, onStateChanged: state);
        },
      );
      return (feed: feed, sockets: sockets, reads: reads);
    }

    testWidgets('a running feed is asked for the list, not torn down', (
      tester,
    ) async {
      final h = build();
      h.feed.start(token: 't');
      await tester.pump();
      expect(h.sockets.length, 1);
      final before = h.reads.length;
      h.feed.resume(token: 't');
      await tester.pump();
      expect(h.sockets.length, 1); // the same socket, still connected
      expect(h.reads.length, before + 1);
      expect(h.feed.isRunning, isTrue);
      h.feed.dispose();
    });

    testWidgets('a stopped feed is started', (tester) async {
      final h = build();
      h.feed.start(token: 't');
      await tester.pump();
      h.feed.stop();
      expect(h.feed.isRunning, isFalse);
      h.feed.resume(token: 't');
      await tester.pump();
      expect(h.feed.isRunning, isTrue);
      expect(h.sockets.length, 2);
      h.feed.dispose();
    });
  });

  group('a slow or dead network', () {
    testWidgets('the poll waits for the request that is already out', (
      tester,
    ) async {
      var asked = 0;
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient((req) {
            if (req.url.path != '/api/v1/calls/active') {
              return Future.value(http.Response('{}', 200));
            }
            asked++;
            return Completer<http.Response>().future; // never answers
          }),
        ),
        onUnauthorized: () {},
      );
      feed.start();
      await tester.pump();
      expect(asked, 1);
      // A five-second poll against a ten-second timeout: the second poll used
      // to supersede the first, the third the second, and nothing ever landed.
      await tester.pump(const Duration(seconds: 6));
      expect(asked, 1);
      expect(feed.reachable, isTrue);
      // The timeout is believed, and says so on screen.
      await tester.pump(const Duration(seconds: 5));
      expect(feed.reachable, isFalse);
      // That timeout is also the first failure, so the poll steps up to ten
      // seconds (see pollBackoff): a server that is not answering is not asked
      // again every five seconds for the rest of the shift. The request still
      // goes out -- the stuck one never blocks the next one forever, which is
      // what this test is here for -- just one rung later.
      await tester.pump(const Duration(seconds: 10));
      expect(asked, greaterThan(1));
      feed.dispose();
      // Let the last request's own timeout run out.
      await tester.pump(const Duration(seconds: 11));
    });

    test('a failure counts even when a newer request is still out', () async {
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      var count = 0;
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient(
            (_) async => ++count == 1 ? first.future : second.future,
          ),
        ),
        onUnauthorized: () {},
      );
      final a = feed.refresh();
      final b = feed.refresh();
      await pumpEventQueue(); // both requests have reached the server
      first.completeError(http.ClientException('no net'));
      await a;
      expect(feed.reachable, isFalse);
      second.complete(http.Response(calls([2]), 200));
      await b;
      expect(feed.reachable, isTrue);
      feed.dispose();
    });

    test('an old failure cannot contradict a newer success', () async {
      final first = Completer<http.Response>();
      var count = 0;
      final feed = CallsFeed(
        ApiClient(
          httpClient: MockClient(
            (_) async =>
                ++count == 1 ? first.future : http.Response(calls([2]), 200),
          ),
        ),
        onUnauthorized: () {},
      );
      final a = feed.refresh();
      await feed.refresh();
      first.completeError(http.ClientException('no net'));
      await a;
      expect(feed.reachable, isTrue);
      expect(feed.calls.single.callId, 2);
      feed.dispose();
    });
  });

  test('refreshing the demo never asks a server, so never signs out', () async {
    var asked = 0;
    final events = <String>[];
    final feed = CallsFeed(
      ApiClient(
        httpClient: MockClient((_) async {
          asked++;
          return http.Response('{"detail":"Missing bearer token"}', 401);
        }),
      ),
      onUnauthorized: () => events.add('signed-out'),
    );
    feed.start(token: 'demo_guest_token');
    await feed.refresh();
    expect(asked, 0);
    expect(events, isEmpty);
    expect(feed.calls, isNotEmpty);
    feed.dispose();
  });

  group('liveFloorFilter', () {
    test('keeps a floor that still has calls among several', () {
      expect(liveFloorFilter(2, [onFloor(1, 2), onFloor(2, 3)]), 2);
    });

    test('drops a floor whose last call was answered', () {
      // Floor 2 answered, floor 3 still waiting: the pills are gone, so the
      // filter must go with them or the list reads "no active calls".
      expect(liveFloorFilter(2, [onFloor(2, 3)]), isNull);
      expect(liveFloorFilter(2, [onFloor(2, 3), onFloor(3, 4)]), isNull);
    });

    test('drops the filter when only one floor is left, even its own', () {
      expect(liveFloorFilter(2, [onFloor(1, 2)]), isNull);
    });

    test('nothing selected stays nothing selected', () {
      expect(liveFloorFilter(null, [onFloor(1, 2), onFloor(2, 3)]), isNull);
      expect(liveFloorFilter(2, const []), isNull);
    });
  });

  group('error bodies', () {
    test('a known English sentence is translated, never shown as it came', () {
      // The server answers its API in English. The nurse's app is Uzbek, and
      // used to print the server's sentence verbatim into a snackbar.
      expect(
        ApiClient.errorDetail({'detail': 'Call not found'}, 404),
        'Chaqiruv topilmadi',
      );
      expect(
        ApiClient.errorDetail({
          'detail': 'This room number already exists in this clinic',
        }, 409),
        'Bunday xona bu klinikada allaqachon bor',
      );
      expect(
        ApiClient.errorDetail({'detail': 'Email already registered'}, 409),
        'Bu email allaqachon ro‘yxatdan o‘tgan',
      );
    });

    test('an unknown sentence is passed through', () {
      // Some routes already answer in Uzbek; those must not be swallowed.
      expect(
        ApiClient.errorDetail({'detail': 'So‘rov topilmadi'}, 404),
        'So‘rov topilmadi',
      );
    });

    test('a validation list is read, not cast', () {
      expect(
        ApiClient.errorDetail({
          'detail': [
            {
              'loc': ['body', 'expo_push_token'],
              'msg': 'Field required',
              'type': 'missing',
            },
          ],
        }, 422),
        'Kiritilgan ma’lumot noto‘g‘ri',
      );
    });

    test('a 422 folded into a string names the field too', () {
      // What this server actually sends: its validation handler joins
      // pydantic's errors into "field: message" text under `detail`.
      expect(
        ApiClient.errorDetail({
          'detail':
              'email: value is not a valid email address: An email address '
              'must have an @-sign.',
        }, 422),
        'Email manzili noto‘g‘ri',
      );
      expect(
        ApiClient.errorDetail({
          'detail': 'room_number: String should have at most 16 characters',
        }, 422),
        'Xona raqami noto‘g‘ri',
      );
    });

    test('a 422 names the field rather than quoting pydantic', () {
      // "value is not a valid email address: An email address must have an
      // @-sign." was being printed under the login form.
      expect(
        ApiClient.errorDetail({
          'detail': [
            {
              'loc': ['body', 'email'],
              'msg':
                  'value is not a valid email address: An email address must '
                  'have an @-sign.',
              'type': 'value_error',
            },
          ],
        }, 422),
        'Email manzili noto‘g‘ri',
      );
    });

    test('anything else falls back to the status', () {
      expect(ApiClient.errorDetail(null, 502), 'Server xatosi (502)');
      expect(ApiClient.errorDetail({'detail': 7}, 500), 'Server xatosi (500)');
      expect(ApiClient.errorDetail({'detail': []}, 422), 'Server xatosi (422)');
    });

    test('a proxy error page keeps its status', () async {
      final api = ApiClient(
        httpClient: MockClient(
          (_) async => http.Response('<html>Bad Gateway</html>', 502),
        ),
      );
      await expectLater(
        api.activeCalls(),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 502)),
      );
    });
  });
}
