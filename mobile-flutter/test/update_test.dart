// The update flow, from the wire up.
//
// The one rule everything here serves: an answer the app cannot understand --
// no network, a timeout, broken JSON, a field the server never sent -- means
// "all fine", never "you are blocked". A nurse locked out of the calls screen
// by a flaky ward wifi is a worse outcome than a nurse running a stale build.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nursecall/api/client.dart';
import 'package:nursecall/api/models.dart';
import 'package:nursecall/settings/settings_store.dart';
import 'package:nursecall/update/app_identity.dart';
import 'package:nursecall/update/update_service.dart';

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

  stateMachineTests();
}

// --- The state machine -----------------------------------------------------

UpdateService svc(
  String body, {
  int code = 200,
  int? version = 20,
  bool fromPlay = false,
  Duration recheckAfter = const Duration(hours: 6),
  int probeStatus = 426,
}) {
  // meta/version answers `body`; any other route is the confirmation probe,
  // and a server that has raised its minimum refuses it with 426. Tests that
  // need the opposite -- an exempted clinic -- pass probeStatus: 200.
  final api = ApiClient(
    httpClient: MockClient((req) async => req.url.path.contains('/meta/version')
        ? http.Response(body, code)
        : http.Response(
            probeStatus == 426 ? '{"detail":"update_required"}' : '[]',
            probeStatus,
          )),
  )
    // A signed-in nurse: the confirmation probe is authenticated, and without
    // a session there is nothing to confirm against.
    ..setToken('t');
  // Bare SettingsStore, as every other test in this repo builds it: the real
  // secure storage throws with no platform, the store swallows that, and the
  // values live in memory for the session. That is the failure path a ward
  // phone with locked-down storage actually takes.
  return UpdateService(
    api: api,
    settings: SettingsStore(),
    identity: AppIdentity(
      client: version == null ? 'desktop-flutter' : 'mobile-flutter',
      versionCode: version,
      fromPlay: fromPlay,
    ),
    recheckAfter: recheckAfter,
  );
}

const _fine = '{"min_mobile_version":1,"latest_mobile_version":20}';

void stateMachineTests() {
  group('UpdateService', () {
    test('a current build sees nothing', () async {
      final s = svc(_fine);
      await s.check();
      expect(s.status.state, UpdateState.ok);
      expect(s.bannerVisible, isFalse);
    });

    test('an older build than the latest gets the optional banner', () async {
      final s = svc('{"min_mobile_version":1,"latest_mobile_version":21,'
          '"mobile_update_note":"Tuzatish"}');
      await s.check();
      expect(s.status.state, UpdateState.optional);
      expect(s.status.note, 'Tuzatish');
      expect(s.bannerVisible, isTrue);
    });

    test('an older build than the minimum is blocked', () async {
      final s = svc('{"min_mobile_version":30,"latest_mobile_version":30}');
      await s.check();
      expect(s.status.state, UpdateState.blocked);
      expect(s.blockedAtStartup, isTrue);
    });

    test('blocked outranks the play banner', () async {
      final s = svc('{"min_mobile_version":30,"latest_mobile_version":30,'
          '"play_migration":true,"play_listing_url":"https://play.example/a"}');
      await s.check();
      expect(s.status.state, UpdateState.blocked);
    });

    test('a sideload install is told to move to Play', () async {
      final s = svc('{"min_mobile_version":1,"latest_mobile_version":20,'
          '"play_migration":true,"play_listing_url":"https://play.example/a"}');
      await s.check();
      expect(s.status.state, UpdateState.moveToPlay);
      expect(s.status.actionUrl, 'https://play.example/a');
    });

    test('a Play install is not told to move to Play', () async {
      final s = svc('{"min_mobile_version":1,"latest_mobile_version":20,'
          '"play_migration":true,"play_listing_url":"https://play.example/a"}',
          fromPlay: true);
      await s.check();
      expect(s.status.state, UpdateState.ok);
    });

    test('no answer at cold start never blocks', () async {
      // Offline on a ward with bad wifi must look exactly like "all fine".
      final s = svc('', code: 500);
      await s.check();
      expect(s.status.state, UpdateState.ok);
      expect(s.blockedAtStartup, isFalse);
    });

    test('malformed json is treated as all fine', () async {
      final s = svc('<html>502 Bad Gateway</html>');
      await s.check();
      expect(s.status.state, UpdateState.ok);
    });

    test('a failed recheck leaves the previous state alone', () async {
      // The answer is known to be "blocked"; a later network failure must not
      // quietly promote the phone back to fine, nor demote a fine one.
      var fail = false;
      final api = ApiClient(httpClient: MockClient((_) async => fail
          ? http.Response('', 500)
          : http.Response('{"min_mobile_version":1,"latest_mobile_version":21}', 200)));
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
        recheckAfter: Duration.zero,
      );
      await s.check();
      expect(s.status.state, UpdateState.optional);
      fail = true;
      await s.check(force: true);
      expect(s.status.state, UpdateState.optional);
    });

    test('a latest version older than ours shows no banner', () async {
      // An operator typo or a rollback must not nag every phone in every clinic.
      final s = svc('{"min_mobile_version":1,"latest_mobile_version":15}');
      await s.check();
      expect(s.status.state, UpdateState.ok);
    });

    test('a minimum above the latest still offers a working button', () async {
      final s = svc('{"min_mobile_version":30,"latest_mobile_version":25,'
          '"mobile_update_url":"https://example.test/app"}');
      await s.check();
      expect(s.status.state, UpdateState.blocked);
      expect(s.status.actionUrl, isNotEmpty);
    });

    test('a 426 mid-session blocks the state but not the screen', () async {
      // The blocking screen must never cover a calls screen a nurse is watching.
      final s = svc(_fine);
      await s.check();
      s.noteUpgradeRequired();
      expect(s.status.state, UpdateState.blocked);
      expect(s.blockedAtStartup, isFalse);
    });

    test('a build that does not know its own version shows nothing', () async {
      // The desk clients: same ApiClient, no versionCode to compare.
      final s = svc('{"min_mobile_version":99,"latest_mobile_version":99,'
          '"play_migration":true,"play_listing_url":"https://play.example/a"}',
          version: null);
      await s.check();
      expect(s.status.state, UpdateState.ok);
      expect(s.blockedAtStartup, isFalse);
    });

    test('a clinic the server exempts is not blocked, whatever meta says', () async {
      // The escape hatch, found broken on the stand. meta/version is
      // anonymous, so an exempted clinic is still told the raised minimum --
      // and the app would brick exactly the handset the exemption exists to
      // keep working. The server is the authority: if it still serves us, we
      // are not blocked.
      final api = ApiClient(
        httpClient: MockClient((req) async => req.url.path.contains('/meta/version')
            ? http.Response('{"min_mobile_version":99,"latest_mobile_version":99}', 200)
            : http.Response('[]', 200)),
      )..setToken('t');
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await s.check();
      // Not blocked. Still offered the update, which is right: the clinic is
      // exempt from being stopped, not from being told.
      expect(s.status.state, UpdateState.optional);
      expect(s.blockedAtStartup, isFalse);
    });

    test('a build the server actually refuses is blocked', () async {
      final api = ApiClient(
        httpClient: MockClient((req) async => req.url.path.contains('/meta/version')
            ? http.Response('{"min_mobile_version":99,"latest_mobile_version":99}', 200)
            : http.Response('{"detail":"update_required"}', 426)),
      )..setToken('t');
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await s.check();
      expect(s.status.state, UpdateState.blocked);
      expect(s.blockedAtStartup, isTrue);
    });

    test('an unreachable server never confirms a block', () async {
      // meta answered from a cache or a captive portal, the probe cannot
      // reach anything. Uncertainty resolves to ok, as everywhere else.
      final api = ApiClient(
        httpClient: MockClient((req) async => req.url.path.contains('/meta/version')
            ? http.Response('{"min_mobile_version":99,"latest_mobile_version":99}', 200)
            : http.Response('', 503)),
      )..setToken('t');
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await s.check();
      expect(s.status.state, UpdateState.optional);
      expect(s.blockedAtStartup, isFalse);
    });

    test('wired the way main.dart wires it, a refused build still blocks at startup', () async {
      // The whole class of bug this catches: the tests built the service one
      // way and production built it another. main.dart points
      // ApiClient.onUpgradeRequired at noteUpgradeRequired, so the probe's own
      // 426 fires that callback mid-check -- and the startup flag was being
      // read after that, by which time it had been flipped.
      final api = ApiClient(
        httpClient: MockClient((req) async => req.url.path.contains('/meta/version')
            ? http.Response('{"min_mobile_version":99,"latest_mobile_version":99}', 200)
            : http.Response('{"detail":"update_required"}', 426)),
      )..setToken('t');
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      api.onUpgradeRequired = s.noteUpgradeRequired;
      await s.check();
      expect(s.status.state, UpdateState.blocked);
      expect(s.blockedAtStartup, isTrue);
    });

    test('a block discovered after an offline launch does not seize the screen', () async {
      // Offline at launch, wifi back four hours later, nurse unlocks the phone
      // mid-shift. The check now succeeds and says blocked -- but the startup
      // window closed on the first attempt, so the calls list stays up and she
      // gets the warning line instead.
      var offline = true;
      final api = ApiClient(
        httpClient: MockClient((req) async {
          if (offline) throw const SocketException('no route');
          return req.url.path.contains('/meta/version')
              ? http.Response('{"min_mobile_version":99,"latest_mobile_version":99}', 200)
              : http.Response('{"detail":"update_required"}', 426);
        }),
      )..setToken('t');
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
        recheckAfter: Duration.zero,
      );
      api.onUpgradeRequired = s.noteUpgradeRequired;
      await s.check();
      expect(s.status.state, UpdateState.ok, reason: 'offline says nothing');
      offline = false;
      await s.check();
      expect(s.status.state, UpdateState.blocked);
      expect(s.blockedAtStartup, isFalse,
          reason: 'the startup window closed on the first attempt');
    });

    test('without a session there is nothing to confirm against, so no block', () async {
      // The probe is authenticated. Before the stored session is restored, and
      // on a fresh install at the login screen, it can only 401 -- which must
      // never be read as "this build is fine" OR as "this build is blocked".
      final api = ApiClient(
        httpClient: MockClient((req) async => req.url.path.contains('/meta/version')
            ? http.Response('{"min_mobile_version":99,"latest_mobile_version":99}', 200)
            : http.Response('{"detail":"Missing bearer token"}', 401)),
      );
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await s.check();
      expect(s.blockedAtStartup, isFalse);
      // And it must ask again once there is a session, rather than going quiet
      // for six hours on an answer it could not reach.
      expect(s.needsRecheck, isTrue);
    });

    test('the Play banner and the release banner remember their own dismissals', () async {
      // RUNBOOK says bump LATEST first, then turn on the Play migration later.
      // A phone that waved away release 21 must still be told about Play.
      final settings = SettingsStore();
      final optional = UpdateService(
        api: ApiClient(httpClient: MockClient((_) async =>
            http.Response('{"min_mobile_version":1,"latest_mobile_version":21}', 200))),
        settings: settings,
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await optional.check();
      await optional.dismissBanner();

      final play = UpdateService(
        api: ApiClient(httpClient: MockClient((_) async => http.Response(
            '{"min_mobile_version":1,"latest_mobile_version":21,"play_migration":true,'
            '"play_listing_url":"https://play.example/a"}', 200))),
        settings: settings,
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await play.check();
      expect(play.status.state, UpdateState.moveToPlay);
      expect(play.bannerVisible, isTrue, reason: 'a different banner, a different dismissal');
    });

    test('a dismissed banner stays dismissed for that version only', () async {
      final s = svc('{"min_mobile_version":1,"latest_mobile_version":21}');
      await s.check();
      expect(s.bannerVisible, isTrue);
      await s.dismissBanner();
      expect(s.bannerVisible, isFalse);
      expect(s.status.state, UpdateState.optional, reason: 'state is unchanged');

      final s2 = svc('{"min_mobile_version":1,"latest_mobile_version":22}');
      await s2.check();
      expect(s2.bannerVisible, isTrue, reason: 'a newer release asks again');
    });

    test('a blocked state is never dismissible', () async {
      final s = svc('{"min_mobile_version":30,"latest_mobile_version":30}');
      await s.check();
      await s.dismissBanner();
      expect(s.bannerVisible, isTrue);
    });

    test('a recheck inside the window does not call the server again', () async {
      var hits = 0;
      final api = ApiClient(httpClient: MockClient((_) async {
        hits++;
        return http.Response(_fine, 200);
      }));
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await s.check();
      await s.check();
      expect(hits, 1);
    });

    test('force skips the window', () async {
      var hits = 0;
      final api = ApiClient(httpClient: MockClient((_) async {
        hits++;
        return http.Response(_fine, 200);
      }));
      final s = UpdateService(
        api: api,
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      await s.check();
      await s.check(force: true);
      expect(hits, 2);
    });

    test('426 after an offline startup still provides a fallback update URL', () {
      final s = UpdateService(
        api: ApiClient(httpClient: MockClient((_) async => http.Response('', 500))),
        settings: SettingsStore(),
        identity: const AppIdentity(client: 'mobile-flutter', versionCode: 20),
      );
      s.noteUpgradeRequired();
      expect(s.status.state, UpdateState.blocked);
      expect(s.status.actionUrl, isNotEmpty);
    });
  });
}
