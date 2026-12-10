// The update flow, from the wire up.
//
// The one rule everything here serves: an answer the app cannot understand --
// no network, a timeout, broken JSON, a field the server never sent -- means
// "all fine", never "you are blocked". A nurse locked out of the calls screen
// by a flaky ward wifi is a worse outcome than a nurse running a stale build.

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nursecall/api/client.dart';
import 'package:nursecall/api/models.dart';
import 'package:nursecall/update/app_identity.dart';

void main() {
  group('what the client tells the server about itself', () {
    test('the phone identifies itself on every request', () async {
      late Map<String, String> seen;
      final api = ApiClient(
        httpClient: MockClient((req) async {
          seen = req.headers;
          return http.Response('{"min_mobile_version":1}', 200);
        }),
      )..setIdentity(const AppIdentity(client: 'mobile-flutter', versionCode: 20));
      await api.versionInfo();
      expect(seen['X-Client'], 'mobile-flutter');
      expect(seen['X-App-Version'], '20');
    });

    test('a desk build sends no version at all', () async {
      // The server only gates mobile-flutter, and only when it can read a
      // version. Sending neither is how the desk clients stay out of it.
      late Map<String, String> seen;
      final api = ApiClient(
        httpClient: MockClient((req) async {
          seen = req.headers;
          return http.Response('{"min_mobile_version":1}', 200);
        }),
      )..setIdentity(AppIdentity.unknown);
      await api.versionInfo();
      expect(seen['X-Client'], 'desktop-flutter');
      expect(seen.containsKey('X-App-Version'), isFalse);
    });

    test('a 426 is announced once, and still throws', () async {
      // Announced so the update state can flip; still thrown so no caller
      // mistakes the error body for data.
      var announced = 0;
      final api = ApiClient(
        httpClient: MockClient(
          (_) async => http.Response('{"detail":"update_required"}', 426),
        ),
      )..onUpgradeRequired = () => announced++;
      await expectLater(api.clinic(), throwsA(isA<ApiException>()));
      expect(announced, 1);
    });

    test('an ordinary error is not mistaken for an upgrade demand', () async {
      var announced = 0;
      final api = ApiClient(
        httpClient: MockClient(
          (_) async => http.Response('{"detail":"Clinic not found"}', 403),
        ),
      )..onUpgradeRequired = () => announced++;
      await expectLater(api.clinic(), throwsA(isA<ApiException>()));
      expect(announced, 0);
    });
  });

  group('VersionInfo', () {
    test('an old server that sends only the minimum still parses', () {
      // Backward compatibility in the other direction: a client newer than
      // its server. Every new field defaults to "nothing to say".
      final v = VersionInfo.fromJson({'min_mobile_version': 20});
      expect(v.minMobileVersion, 20);
      expect(v.latestMobileVersion, 0);
      expect(v.playMigration, isFalse);
      expect(v.updateUrl, isEmpty);
    });

    test('a full answer is read whole', () {
      final v = VersionInfo.fromJson({
        'min_mobile_version': 20,
        'latest_mobile_version': 21,
        'mobile_update_note': 'Tuzatish',
        'mobile_update_url': 'https://example.test/app',
        'play_listing_url': 'https://play.example/app',
        'play_migration': true,
      });
      expect(v.latestMobileVersion, 21);
      expect(v.updateNote, 'Tuzatish');
      expect(v.updateUrl, 'https://example.test/app');
      expect(v.playListingUrl, 'https://play.example/app');
      expect(v.playMigration, isTrue);
    });
  });
}
