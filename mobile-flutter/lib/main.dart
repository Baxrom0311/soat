import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api/client.dart';
import 'auth/welcome_screen.dart';
import 'auth/session_store.dart';
import 'calls/calls_feed.dart';
import 'calls/alarm_service.dart';
import 'calls/calls_screen.dart';
import 'desktop/desktop.dart';
import 'desktop/desktop_alarm.dart';
import 'desktop/desktop_window.dart';
import 'settings/settings_store.dart';
import 'update/app_identity.dart';
import 'update/update_screen.dart';
import 'update/update_service.dart';
import 'wear/wear_service.dart';
import 'push/push_service.dart';
import 'splash/video_splash_screen.dart';
import 'theme/app_icons.dart';
import 'theme/tokens.dart';

/// Lets the desk builds' close button show its dialog over whatever screen is
/// open.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (isDesktop) {
    // Set up before the first frame, but never *awaited* before it.
    //
    // The Linux runner shows its window on Flutter's first frame
    // (linux/runner/my_application.cc), so anything awaited ahead of runApp()
    // holds the window back entirely. That is not theoretical: on a ward PC
    // with no sound card, GStreamer never returns from loading the chime, and
    // the app ran for minutes with no window and nothing in the log. macOS had
    // the same shape of problem with its notification-permission dialog.
    //
    // The backend is registered synchronously, so a call arriving in the first
    // seconds still reaches the alarm; DesktopAlarm.start waits for the sound
    // itself.
    final alarm = DesktopAlarm();
    AlarmService.instance.backend = alarm;
    desktopAlarm = alarm;
    unawaited(alarm.init());
    unawaited(DesktopWindow(navigatorKey).init());
  }
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(statusBarColor: Colors.transparent),
  );
  runApp(const NurseCallApp());
}

class NurseCallApp extends StatefulWidget {
  const NurseCallApp({super.key});

  @override
  State<NurseCallApp> createState() => _NurseCallAppState();
}

class _NurseCallAppState extends State<NurseCallApp> {
  late final ApiClient _api;
  late final SessionStore _sessions;
  late final CallsFeed _feed;
  late final PushService _push;
  late final SettingsStore _settings;
  late final WearService _wear;
  late final UpdateService _update;
  String? _watchToken;
  Timer? _watchRetry;
  bool _wasSignedIn = false;

  /// What the watch should hold for the current session; null for the demo
  /// and for nobody. See [watchTokenFor].
  String? get _tokenForWatch {
    final session = _sessions.session;
    return watchTokenFor(
      accessToken: session?.accessToken,
      isGuest: session?.isGuest ?? false,
    );
  }

  bool _splashDone = false;

  /// Asks the native side who we are, tells the API client so every request
  /// carries it, then asks the server what it thinks of this version.
  /// Lets the nurse past the blocking screen to the calls list. The server
  /// still refuses this build everything except the alerting path, so what
  /// she reaches is a working calls list and a warning line -- see
  /// UpdateScreen.onShowCalls.
  bool _blockDismissed = false;

  /// The session restore, held so the update check can wait for it.
  Future<void>? _restoring;

  Future<void> _startUpdateCheck() async {
    final identity = await AppIdentity.detect();
    _api.setIdentity(identity);
    _update.identity = identity;
    // The confirmation probe needs the stored session; asking before it is
    // restored can only produce a 401, and then nothing would ask again for
    // six hours.
    await _restoring;
    await _update.check();
  }

  @override
  void initState() {
    super.initState();
    _api = ApiClient();
    _sessions = SessionStore(_api);
    // Signing out on a 401 lives here rather than in the feed so there is one
    // owner of "who is signed in". The feed reports the fact; it does not decide
    // what to do about it.
    _settings = SettingsStore()..addListener(_onSession);
    _settings.load();
    _push = PushService(_api);
    _wear = WearService();
    _update = UpdateService(
      api: _api,
      settings: _settings,
      identity: AppIdentity.unknown,
    )..addListener(_onSession);
    // The 426 the server answers to an outdated build, routed into the update
    // state from the one place every response passes through.
    _api.onUpgradeRequired = _update.noteUpgradeRequired;

    _feed = CallsFeed(
      _api,
      onUnauthorized: _sessions.signOut,
      onAcknowledged: _push.clearCall,
      onSnapshot: _push.reconcile,
    );
    _sessions.beforeSignOut = () async {
      // Read before anything is cleared: only a real session was ever handed
      // to the watch, so only a real session is taken back from it. Leaving
      // the demo must not sign out a watch a nurse is wearing.
      final watchHadSession = _tokenForWatch != null && !isDesktop;
      _watchToken = null;
      _feed.reset();
      await Future.wait([
        _push.unregister(),
        if (watchHadSession) _wear.signOutWatch(),
      ]);
    };
    _watchRetry = Timer.periodic(const Duration(minutes: 1), (_) {
      if (isDesktop) return;
      final token = _tokenForWatch;
      if (token != null && !_wear.state.tokenSent) _wear.sendToken(token);
    });
    _push.onCallTapped = (_) => _feed.refresh();
    // The alert posted while the app is open is silent; the feed is what
    // rings, so it is told at once rather than at its next poll.
    _push.onForegroundCall = _feed.refresh;
    _sessions.addListener(_onSession);
    _restoring = _sessions.restore()
      ..then((_) {
        if (_sessions.isSignedIn && !_feed.isRunning) {
          _feed.start(token: _sessions.session?.accessToken);
        }
      });
    // After _restoring is assigned, because the check waits on it. Not
    // awaited: nothing on the path to the first frame may wait on the network
    // -- on Linux the window is only mapped once Flutter paints, and on any
    // platform a slow answer here would be a slow launch for a nurse who
    // needs the calls list.
    unawaited(_startUpdateCheck());
  }

  @override
  void dispose() {
    _sessions.removeListener(_onSession);
    _settings.removeListener(_onSession);
    _update.removeListener(_onSession);
    _watchRetry?.cancel();
    _push.dispose();
    _feed.dispose();
    _sessions.dispose();
    _settings.dispose();
    _update.dispose();
    _api.close();
    super.dispose();
  }

  /// Push registration follows the session, in both directions.
  ///
  /// Registering only after sign-in is what keeps a token from being attached to
  /// the wrong clinic; dropping it on sign-out is what stops a shared ward phone
  /// ringing for the nurse who used it before. Both run without awaiting, so a
  /// slow network never delays the screen the nurse is waiting for.
  void _onSession() {
    final token = _sessions.session?.accessToken;
    final isGuest = _sessions.session?.isGuest ?? false;
    final forWatch = _tokenForWatch;
    if (forWatch != _watchToken) {
      _watchToken = forWatch;
      if (forWatch != null && !isDesktop) _wear.sendToken(forWatch);
    }
    if (token != null && !_feed.isRunning) {
      _feed.start(token: token);
    }
    // No push on a desk. Firebase Messaging exists on none of Windows, macOS
    // or Linux, so the desk build hears calls over the live socket and rings
    // itself; there is no Firebase token to register. None for the demo
    // either: there is no account to register a phone under.
    _push.setWanted(
      !isDesktop &&
          token != null &&
          !isGuest &&
          _settings.loaded &&
          _settings.pushEnabled,
    );
    // A session that ends -- signed out, or rejected by the server -- must
    // not leave the history or the clinic settings sitting on top of the
    // welcome screen, still showing the last nurse's data.
    final signedIn = _sessions.isSignedIn;
    if (_wasSignedIn && !signedIn) {
      navigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
    // A fresh sign-in is the first moment the version check can be confirmed:
    // the confirmation probe is authenticated, so before this it could only
    // answer 401 and left the question open.
    if (!_wasSignedIn && signedIn && _update.needsRecheck) {
      unawaited(_update.check(force: true));
    }
    _wasSignedIn = signedIn;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      title: 'NurseCall',
      debugShowCheckedModeBanner: false,
      theme: T.theme(Brightness.light),
      darkTheme: T.theme(Brightness.dark),
      // Follows the handset rather than adding a switch. These are shared ward
      // phones; a per-app preference is one more thing two nurses can disagree
      // about, and the phone's own auto mode already turns dark at night, which
      // is exactly the behaviour wanted.
      // The nurse's choice when she has made one, the handset's otherwise.
      themeMode: _settings.themeMode,
      // The device's font scale is honoured up to a point and no further. A
      // nurse who has set her phone to the largest text should get larger text;
      // at 2x, the room number stops fitting and the card is worse than useless.
      builder: (context, child) {
        final scale = MediaQuery.textScalerOf(
          context,
        ).clamp(minScaleFactor: 0.9, maxScaleFactor: 1.3);
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: scale),
          child: child!,
        );
      },
      home: !_splashDone
          ? VideoSplashScreen(
              onFinished: () {
                if (mounted) setState(() => _splashDone = true);
              },
            )
          : !_sessions.restored
          ? const _Splash()
          // Only when the server said so on this cold start. A 426 that
          // arrives later sets the same state but not this flag, so a nurse
          // already watching a waiting call keeps watching it and gets a
          // warning line on the calls screen instead of losing it.
          : _update.blockedAtStartup && !_blockDismissed
          ? UpdateScreen(
              status: _update.status,
              onAction: () => AppIdentity.openUrl(_update.status.actionUrl),
              onShowCalls: _sessions.isSignedIn
                  ? () => setState(() => _blockDismissed = true)
                  : null,
            )
          : _sessions.isSignedIn
          ? CallsScreen(
              feed: _feed,
              sessions: _sessions,
              settings: _settings,
              push: _push,
              api: _api,
              wear: _wear,
              update: _update,
            )
          : WelcomeScreen(sessions: _sessions),
    );
  }
}

/// Shown only while the stored session is being read — a few frames. It exists
/// so a signed-in nurse never sees the login form flash past on a cold start,
/// which reads as "it logged me out again".
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) => const Scaffold(
    backgroundColor: T.page,
    body: Center(child: AppLogo(size: 64, withGlow: true)),
  );
}
