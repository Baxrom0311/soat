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

  /// Open until the first attempt, successful or not.
  ///
  /// Named for what it is, because the obvious alternative -- "has a check
  /// ever succeeded" -- is a different thing and reads the same. A phone that
  /// launched with no signal and found out four hours later, mid-shift, that
  /// it is blocked must NOT have the blocking screen appear over the call it
  /// is showing. The window closes on the attempt, so it cannot.
  bool _startupWindowOpen = true;

  /// True when the last attempt could not reach a verdict -- no network, or a
  /// confirmation probe with no session to make it with. The caller may ask
  /// again immediately rather than waiting out [recheckAfter].
  bool get needsRecheck => _lastChecked == null;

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
      case UpdateState.moveToPlay:
        return _settings.dismissedPlayVersion < (_identity.versionCode ?? 0);
      case UpdateState.optional:
        return _settings.dismissedUpdateVersion < _latest;
    }
  }

  int _latest = 0;

  Future<void> check({bool force = false}) async {
    final since = _lastChecked;
    if (!force && since != null &&
        DateTime.now().difference(since) < recheckAfter) {
      return;
    }
    // Captured before any await. The probe below can answer 426, which fires
    // ApiClient.onUpgradeRequired, which main.dart points back at this
    // service -- so reading the flag afterwards reads a value this very call
    // has already changed. That bug made the blocking screen unreachable.
    final atStartup = _startupWindowOpen;
    _startupWindowOpen = false;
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
      _settle(UpdateStatus.none, firstAnswer: atStartup);
      return;
    }

    _latest = info.latestMobileVersion;
    final UpdateStatus next;
    if (mine < info.minMobileVersion && await _confirmRefused()) {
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
    _settle(next, firstAnswer: atStartup);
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
  Future<bool> _confirmRefused() async {
    // The probe is authenticated. With no session -- before the stored one is
    // restored, or on a fresh install sitting at the login screen -- it can
    // only answer 401, which says nothing about this build's age. Treat that
    // as "ask again later" rather than as either verdict.
    if (_api.accessToken == null) {
      _lastChecked = null;
      return false;
    }
    try {
      await _api.history(limit: 1);
      return false;
    } on ApiException catch (e) {
      if (e.status == 426) return true;
      // 401 here means the session died between the two calls. Same as above.
      if (e.status == 401) _lastChecked = null;
      return false;
    } catch (_) {
      // Unreachable. Do not hold this non-answer for six hours.
      _lastChecked = null;
      return false;
    }
  }

  void _settle(UpdateStatus next, {required bool firstAnswer}) {
    if (firstAnswer && next.state == UpdateState.blocked) {
      _blockedAtStartup = true;
    }
    _status = next;
    notifyListeners();
  }

  static const String _fallbackUpdateUrl = 'https://nurcecall.boos.uz/download/app';

  /// The server answered 426 to an ordinary request: this build is below the
  /// minimum. Flips the state without ever raising the blocking screen over a
  /// session already in progress.
  void noteUpgradeRequired() {
    if (_status.state == UpdateState.blocked) return;
    _status = UpdateStatus(
      UpdateState.blocked,
      note: _status.note,
      actionUrl: _status.actionUrl.isNotEmpty ? _status.actionUrl : _fallbackUpdateUrl,
    );
    notifyListeners();
  }

  Future<void> dismissBanner() async {
    if (_status.state == UpdateState.blocked ||
        _status.state == UpdateState.ok) {
      return;
    }
    if (_status.state == UpdateState.moveToPlay) {
      // Against this phone's own version: the move is not tied to a release.
      await _settings.setDismissedPlayVersion(_identity.versionCode ?? 0);
    } else {
      await _settings.setDismissedUpdateVersion(_latest);
    }
    notifyListeners();
  }
}