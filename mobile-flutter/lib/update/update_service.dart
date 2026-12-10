import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/models.dart';
import '../settings/settings_store.dart';
import 'app_identity.dart';

/// What, if anything, the nurse should be told about this build's age.
enum UpdateState {
  /// Nothing to say -- including every case where the answer could not be
  /// read. Silence is the safe default: see [UpdateService.check].
  ok,

  /// A newer build exists. Dismissible; the app works normally.
  optional,

  /// This install came from our own APK and the store copy is live. The move
  /// needs an uninstall, so it is a banner and never a block.
  moveToPlay,

  /// Older than the server will serve. Everything except the alerting path
  /// is refused, and the next cold start shows the blocking screen.
  blocked,
}

@immutable
class UpdateStatus {
  const UpdateStatus(this.state, {this.note = '', this.actionUrl = ''});

  final UpdateState state;

  /// One line from the server on what the release fixes. May be empty.
  final String note;

  /// Where the button goes: the Play listing for [UpdateState.moveToPlay],
  /// our own download page otherwise. May be empty, and the UI must cope.
  final String actionUrl;

  static const none = UpdateStatus(UpdateState.ok);
}

/// Works out whether this build is current, behind, or too old to serve.
///
/// Every uncertainty resolves to [UpdateState.ok]. No network, a timeout, a
/// proxy's HTML error page, a field the server never sent, a build that cannot
/// say what version it is -- all of them mean "say nothing", never "block".
/// A nurse shut out of the calls screen by a flaky ward wifi is a worse
/// outcome than a nurse running a stale build, every time.
class UpdateService extends ChangeNotifier {
  UpdateService({
    required ApiClient api,
    required SettingsStore settings,
    required AppIdentity identity,
    this.recheckAfter = const Duration(hours: 6),
  }) : _api = api,
       _settings = settings,
       _identity = identity;

  final ApiClient _api;
  final SettingsStore _settings;
  AppIdentity _identity;

  /// Replaced once the native side has answered who we are. The service is
  /// built before that call returns -- it has to be, because nothing on the
  /// path to the first frame may wait on a channel -- and until then it holds
  /// the desk identity, which no version rule applies to.
  set identity(AppIdentity value) => _identity = value;

  /// How long an answer is trusted before asking again. The question is about
  /// a release, not a call: asking on every resume would be a request per
  /// pocket-unlock, all shift, for news that changes a few times a year.
  final Duration recheckAfter;

  UpdateStatus _status = UpdateStatus.none;
  DateTime? _lastChecked;
  bool _blockedAtStartup = false;
  bool _everChecked = false;

  UpdateStatus get status => _status;

  /// True only when the very first check of this app run already said the
  /// build is too old -- the one case where the blocking screen may replace
  /// the calls screen. A 426 arriving later sets [status] to
  /// [UpdateState.blocked] but leaves this false, so a nurse watching a
  /// waiting patient's call keeps watching it and gets a warning line instead.
  bool get blockedAtStartup => _blockedAtStartup;

  /// Whether the calls screen should carry a banner. A blocked state is never
  /// dismissible; an optional one is, per release.
  bool get bannerVisible {
    switch (_status.state) {
      case UpdateState.ok:
        return false;
      case UpdateState.blocked:
        return true;
      case UpdateState.optional:
      case UpdateState.moveToPlay:
        return _settings.dismissedUpdateVersion < _dismissKey;
    }
  }

  /// What a dismissal is remembered against. The release being offered, so the
  /// next one asks again on its own.
  int get _dismissKey => _status.state == UpdateState.moveToPlay
      // The move to Play is not tied to a release number, so one dismissal
      // covers it until the version the nurse is running changes.
      ? (_identity.versionCode ?? 0)
      : _latest;

  int _latest = 0;

  Future<void> check({bool force = false}) async {
    final since = _lastChecked;
    if (!force && since != null &&
        DateTime.now().difference(since) < recheckAfter) {
      return;
    }
    final VersionInfo info;
    try {
      // The await covers the request and the parse alike; versionInfo throws
      // on a non-2xx, a timeout, and a body that is not the JSON it expects.
      info = await _api.versionInfo();
    } catch (_) {
      // Unreachable, refused, or unreadable. The previous answer stands; a
      // first run simply stays at ok.
      return;
    }
    _lastChecked = DateTime.now();

    final mine = _identity.versionCode;
    if (mine == null) {
      // A build that cannot say what version it is -- the desk clients. No
      // comparison is possible, so no claim is made.
      _settle(UpdateStatus.none, firstAnswer: !_everChecked);
      return;
    }

    _latest = info.latestMobileVersion;
    final UpdateStatus next;
    if (mine < info.minMobileVersion && await _serverRefusesUs()) {
      next = UpdateStatus(
        UpdateState.blocked,
        note: info.updateNote,
        // Even a misconfigured server (minimum above latest) must leave a
        // button that goes somewhere real.
        actionUrl: _identity.fromPlay && info.playListingUrl.isNotEmpty
            ? info.playListingUrl
            : info.updateUrl,
      );
    } else if (info.playMigration && !_identity.fromPlay) {
      next = UpdateStatus(
        UpdateState.moveToPlay,
        note: info.updateNote,
        actionUrl: info.playListingUrl,
      );
    } else if (mine < info.latestMobileVersion) {
      next = UpdateStatus(
        UpdateState.optional,
        note: info.updateNote,
        actionUrl: _identity.fromPlay && info.playListingUrl.isNotEmpty
            ? info.playListingUrl
            : info.updateUrl,
      );
    } else {
      next = UpdateStatus.none;
    }
    _settle(next, firstAnswer: !_everChecked);
  }

  /// Asks the server whether it actually refuses this build, instead of
  /// trusting the minimum from meta/version.
  ///
  /// meta/version is anonymous: it reports one minimum to everybody, including
  /// a clinic the operator has exempted precisely because its handsets cannot
  /// take the update. Blocking on that number alone bricks exactly the phone
  /// the exemption exists to keep working -- found on the stand, where an
  /// exempted clinic still locked itself out.
  ///
  /// So the server is the authority. A gated route that answers 426 means we
  /// are genuinely refused; one that answers anything else -- served because
  /// we are exempt, or unreachable, or a session that has expired -- means we
  /// do not block. Uncertainty resolves to "keep working", as it does
  /// everywhere else here.
  Future<bool> _serverRefusesUs() async {
    try {
      await _api.history(limit: 1);
      return false;
    } on ApiException catch (e) {
      return e.status == 426;
    } catch (_) {
      return false;
    }
  }

  void _settle(UpdateStatus next, {required bool firstAnswer}) {
    _everChecked = true;
    if (firstAnswer && next.state == UpdateState.blocked) {
      _blockedAtStartup = true;
    }
    _status = next;
    notifyListeners();
  }

  /// The server answered 426 to an ordinary request: this build is below the
  /// minimum. Flips the state without ever raising the blocking screen over a
  /// session already in progress.
  void noteUpgradeRequired() {
    if (_status.state == UpdateState.blocked) return;
    _status = UpdateStatus(UpdateState.blocked, note: _status.note, actionUrl: _status.actionUrl);
    _everChecked = true;
    notifyListeners();
  }

  Future<void> dismissBanner() async {
    if (_status.state == UpdateState.blocked ||
        _status.state == UpdateState.ok) {
      return;
    }
    await _settings.setDismissedUpdateVersion(_dismissKey);
    notifyListeners();
  }
}