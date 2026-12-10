import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nursecall/api/client.dart';
import 'package:nursecall/calls/calls_feed.dart';

/// The five-second fallback poll is what runs when the socket cannot connect --
/// which, on a clinic network that blocks WebSockets, is permanent. It used to
/// keep asking every five seconds no matter how long the server had been
/// refusing to answer: a phone left open on a desk sent ~720 failing requests
/// an hour, with no backoff, unlike the watch. These tests pin the ladder and,
/// more importantly, pin the thing that makes it safe -- that one success puts
/// it straight back to five seconds.
void main() {
  group('pollBackoff', () {
    const base = CallsFeed.fallbackPollInterval;

    test('a server that is answering is polled at the plain interval', () {
      expect(pollBackoff(base, 0), base);
      expect(pollBackoff(base, -1), base);
    });

    test('the ladder is the watch ladder: 5 -> 10 -> 20 -> 30 seconds', () {
      expect(pollBackoff(base, 1), const Duration(seconds: 10));
      expect(pollBackoff(base, 2), const Duration(seconds: 20));
      expect(pollBackoff(base, 3), const Duration(seconds: 30));
    });

    test('it never climbs past the safety-net interval', () {
      // However long the outage lasts, the phone still asks every thirty
      // seconds -- a nurse must never wait longer than that to learn the list
      // has changed.
      for (final n in [3, 4, 10, 1000]) {
        expect(pollBackoff(base, n), CallsFeed.pollInterval);
      }
    });

    test('a live socket is not made to poll faster by a failed request', () {
      // With the socket up the poll is already at thirty seconds. A request
      // failing is no reason to start asking more often than that.
      for (final n in [0, 1, 2, 3, 9]) {
        expect(pollBackoff(CallsFeed.pollInterval, n), CallsFeed.pollInterval);
      }
    });
  });

  group('the feed walks the ladder', () {
    CallsFeed feedThatFails(Future<http.Response> Function() answer) {
      final api = ApiClient(httpClient: MockClient((_) => answer()));
      api.setToken('test-token');
      return CallsFeed(api, onUnauthorized: () {});
    }

    test('consecutive failures lengthen the interval, success resets it', () async {
      var fail = true;
      final feed = feedThatFails(
        () async =>
            fail ? http.Response('nope', 500) : http.Response('[]', 200),
      );
      addTearDown(feed.stop);

      await feed.refresh();
      expect(feed.reachable, isFalse);
      expect(feed.pollEvery, const Duration(seconds: 10));

      await feed.refresh();
      expect(feed.pollEvery, const Duration(seconds: 20));

      await feed.refresh();
      expect(feed.pollEvery, const Duration(seconds: 30));

      // Still capped after the ladder is exhausted.
      await feed.refresh();
      expect(feed.pollEvery, const Duration(seconds: 30));

      // The network comes back. The very next answer must put the phone back on
      // five seconds, not walk the ladder down one rung at a time.
      fail = false;
      await feed.refresh();
      expect(feed.reachable, isTrue);
      expect(feed.pollEvery, CallsFeed.fallbackPollInterval);
    });

    test('a single lost request does not slow the next one by much', () async {
      // One timeout is ordinary Wi-Fi. The first rung is ten seconds, so the
      // worst a blip costs is five extra seconds before the list is re-read.
      var calls = 0;
      final feed = feedThatFails(() async {
        calls++;
        return calls == 1
            ? http.Response('nope', 503)
            : http.Response('[]', 200);
      });
      addTearDown(feed.stop);

      await feed.refresh();
      expect(feed.pollEvery, const Duration(seconds: 10));
      await feed.refresh();
      expect(feed.pollEvery, CallsFeed.fallbackPollInterval);
    });
  });
}
