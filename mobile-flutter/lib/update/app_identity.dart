import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Which NurseCall this is, as far as the server needs to care.
///
/// One codebase ships four clients: the phone, and the Windows, macOS and Linux
/// desk builds. They share this Dart code, the same `ApiClient`, and the same
/// `pubspec.yaml` version number -- but the desk builds have their own
/// installers and their own release pace. If they all called themselves the
/// phone, raising the phone's minimum version to push a ward onto a new build
/// would also lock out the nurses' station PC that nobody had updated.
///
/// So the desk builds say `desktop-flutter` and send no version at all, and the
/// server leaves anything that is not `mobile-flutter` alone.
@immutable
class AppIdentity {
  const AppIdentity({
    required this.client,
    this.versionCode,
    this.fromPlay = false,
  });

  /// `mobile-flutter` or `desktop-flutter`. Matches `MOBILE_CLIENT_ID` on the
  /// server (`app/core/deps.py`); the two have to agree exactly or the gate
  /// silently never fires.
  final String client;

  /// Android's `versionCode`, not `versionName`: the server compares integers.
  /// Null means "this build cannot say", which is never treated as outdated.
  final int? versionCode;

  /// Installed by the Play Store, as opposed to side-loaded from our own
  /// server. Decides where the update button leads, and whether the
  /// move-to-Play banner applies at all.
  final bool fromPlay;

  /// What a build gets when it cannot ask: the desk identity, which no version
  /// rule applies to. Never guess a version here -- a wrong guess is either a
  /// block nobody earned or a nag nobody can act on.
  static const AppIdentity unknown = AppIdentity(client: 'desktop-flutter');

  static const _platform = MethodChannel('uz.boos.nursecall/settings');

  /// Asks the Android side who we are. Anything that goes wrong -- no channel,
  /// an older native half that does not know these methods, a platform that
  /// has none -- yields [unknown] rather than throwing, because this runs on
  /// the path to the first frame.
  static Future<AppIdentity> detect() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return unknown;
    }
    int? versionCode;
    var fromPlay = false;
    try {
      final info = await _platform.invokeMapMethod<String, dynamic>('appInfo');
      versionCode = info?['versionCode'] as int?;
    } catch (_) {
      // Leaves versionCode null: unknown, not outdated.
    }
    try {
      fromPlay = await _platform.invokeMethod<String>('installSource') == 'play';
    } catch (_) {
      // Leaves it false, which routes the update button at our own download
      // page -- correct for every install that exists before Play goes live.
    }
    return AppIdentity(
      client: 'mobile-flutter',
      versionCode: versionCode,
      fromPlay: fromPlay,
    );
  }

  /// Opens [url] in the browser. Never installs anything: a Play-distributed
  /// app that side-loads its own update is removed from the store.
  static Future<bool> openUrl(String url) async {
    if (url.isEmpty) return false;
    try {
      return await _platform.invokeMethod<bool>('openUrl', {'url': url}) ?? false;
    } catch (_) {
      return false;
    }
  }
}
