import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../api/client.dart';
import '../settings/settings_store.dart';

/// Must match CallChannel.ID in android/.../CallAlarm.kt, which creates the
/// same channel natively at startup. Whichever side runs first wins, so the two
/// definitions must agree.
///
/// v2 because a channel's sound is frozen at creation: the first channel used
/// the system default sound, and existing installs only get the new default
/// chime under a new id. The old channel is deleted on init.
const String callsChannelId = 'nursecall_calls_v2';
const String _legacyCallsChannelId = 'nursecall_calls';

/// Android channel settings are fixed at creation. Changing them later has no
/// effect on phones where the channel already exists — the only way to raise
/// anything is a new channel id. So this starts where it needs to end up.
///
/// `audioAttributesUsage: alarm` is the important line. It routes the sound
/// through the alarm stream, which is the one stream Android still plays when
/// the phone is on silent or vibrate. A ward phone spends its shift in a pocket
/// on silent, and the nurse with the worst response times in production is the
/// one whose only channel was a device nobody was holding. A notification she
/// cannot hear is the same as no notification.
const AndroidNotificationChannel _callsChannel = AndroidNotificationChannel(
  callsChannelId,
  'Bemor chaqiruvlari',
  description: 'Palatadan kelgan chaqiruvlar',
  importance: Importance.max,
  playSound: true,
  // The default: a chime, not the system alarm ringtone. The nurse picks any
  // other sound in Android's settings for this channel, and the in-app alarm
  // (CallAlarmService) plays the same choice.
  sound: RawResourceAndroidNotificationSound('nursecall_chime'),
  enableVibration: true,
  audioAttributesUsage: AudioAttributesUsage.alarm,
);

/// Shared by the foreground and background paths so an alert looks and sounds
/// the same however it arrived.
///
/// `fullScreenIntent` is what turns a notification into something that wakes the
/// screen and shows over the lock screen, the way an incoming call does. It only
/// works for a notification this app posts itself, which is why the server sends
/// data-only messages: a `notification` payload is rendered by the system, and
/// the system does not know to do this.
///
/// [silent] is for a notification posted while the app is open: the alarm
/// service is already ringing for that call, and a second sound on top of it
/// would only be noise.
NotificationDetails _callDetails({bool silent = false}) => NotificationDetails(
  android: AndroidNotificationDetails(
    _callsChannel.id,
    _callsChannel.name,
    channelDescription: _callsChannel.description,
    importance: Importance.max,
    priority: Priority.max,
    category: AndroidNotificationCategory.alarm,
    audioAttributesUsage: AudioAttributesUsage.alarm,
    silent: silent,
    // Wakes the screen and shows the call over the lock screen. Not for the
    // quiet copy posted while the app is already open and ringing by itself.
    fullScreenIntent: !silent,
    // Flag 4 = Notification.FLAG_INSISTENT: loops sound & vibration continuously like an alarm clock
    additionalFlags: silent ? null : Int32List.fromList(<int>[4]),
    // Stays until the call is dealt with rather than being swiped away in a
    // pocket. The alert should end because somebody answered, not because a
    // phone brushed against a uniform.
    ongoing: true,
    autoCancel: false,
    visibility: NotificationVisibility.public,
  ),
);

/// Whether a push is for the nurse signed in on this phone, given what the
/// keystore holds.
///
/// Says no only when it *knows*: notifications switched off, nobody signed in,
/// another clinic, another nurse. Anything it cannot read -- a session that
/// does not parse, a token with no readable subject -- counts as yes. The two
/// mistakes are not the same size: a stray alert for the previous nurse is a
/// nuisance, a real call dropped because a JSON field moved is a patient
/// nobody goes to, and it would be dropped without a trace.
bool pushBelongsToSession(
  Map<String, dynamic> data, {
  required String? pushSetting,
  required String? rawSession,
}) {
  if (pushSetting == 'off') return false;
  if (rawSession == null) return false;
  try {
    final session = jsonDecode(rawSession) as Map<String, dynamic>;
    if (data['clinic_id'] != null &&
        data['clinic_id'].toString() != session['clinic_id'].toString()) {
      return false;
    }
    final staff = data['staff_id'];
    if (staff == null) return true;
    final token = session['access_token'] as String;
    final claims =
        jsonDecode(
              utf8.decode(
                base64Url.decode(base64Url.normalize(token.split('.')[1])),
              ),
            )
            as Map;
    final subject = claims['sub'];
    return subject == null || staff.toString() == subject.toString();
  } catch (_) {
    return true; // when unsure, ring
  }
}

/// Reject delayed notifications for a signed-out or different nurse, even
/// offline -- and ring when the keystore itself cannot be asked.
Future<bool> _belongsToSession(Map<String, dynamic> data) async {
  String? pushSetting;
  String? rawSession;
  try {
    const storage = FlutterSecureStorage();
    pushSetting = await storage.read(key: 'nursecall.push');
    rawSession = await storage.read(key: 'nursecall.session');
  } catch (_) {
    return true;
  }
  return pushBelongsToSession(
    data,
    pushSetting: pushSetting,
    rawSession: rawSession,
  );
}

/// The call notifications that are showing for calls no longer waiting.
///
/// The alarm service's own notification is listed alongside them and is never
/// a call: it used to be "cancelled" on every refresh, and would have been
/// mistaken for a call the day a call id matched its id.
List<int> staleCallNotificationIds(
  Iterable<ActiveNotification> shown,
  Set<int> activeIds,
) => [
  for (final n in shown)
    if (n.id case final id?
        when n.channelId != alarmServiceChannelId && !activeIds.contains(id))
      id,
];

/// Must match SERVICE_CHANNEL_ID in CallAlarm.kt.
const String alarmServiceChannelId = 'nursecall_alarm_service';

/// Whether CallAlarmService is ringing right now, read from the notification
/// it must show while it does.
///
/// The background isolate has no line to the activity's method channel, but it
/// can list this app's notifications, and the service's own sits there exactly
/// while it rings. With the service already ringing, an insistent push on top
/// of it made two alarms sound at once; the service picks the new call up from
/// the feed, so the push only needs to appear, not to ring.
Future<bool> alarmServiceRinging(FlutterLocalNotificationsPlugin local) async {
  try {
    final active =
        await local
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.getActiveNotifications() ??
        const <ActiveNotification>[];
    return active.any((n) => n.channelId == alarmServiceChannelId);
  } catch (_) {
    return false; // when unsure, ring: a duplicate sound beats a silent call
  }
}

/// Runs in its own isolate when a message arrives and the app is not in the
/// foreground. Must be a top-level function — Android looks it up by name.
@pragma('vm:entry-point')
Future<void> handleBackgroundMessage(RemoteMessage message) async {
  if (!await _belongsToSession(message.data)) return;
  final room = message.data['room_number'];
  final floor = message.data['floor'];

  final local = FlutterLocalNotificationsPlugin();
  await local.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('@drawable/ic_notification'),
    ),
  );
  // Created again here on purpose: this isolate does not share state with the
  // one that ran init(), and posting to a channel that does not exist gets the
  // notification silently downgraded to default importance.
  await local
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >()
      ?.createNotificationChannel(_callsChannel);

  if (message.data['type'] == 'ack') {
    final id = int.tryParse(message.data['call_id'] ?? '');
    if (id != null) await local.cancel(id: id);
    return;
  }
  if (room == null) return;
  await local.show(
    id:
        int.tryParse(message.data['call_id']?.toString() ?? '') ??
        room.hashCode,
    title: message.data['title'] ?? 'Xona $room chaqirdi!',
    body: message.data['body'] ?? (floor == null ? null : '$floor-qavat'),
    notificationDetails: _callDetails(silent: await alarmServiceRinging(local)),
    payload: message.data['call_id']?.toString(),
  );
}

/// Registers this phone for call notifications and keeps the server's copy of
/// its token current.
class PushService extends ChangeNotifier {
  PushService(
    this._api, {
    this.attemptTimeout = const Duration(seconds: 45),
    @visibleForTesting Future<void> Function()? initializer,
  }) : _initializer = initializer;

  /// How long one attempt to register may take before it is counted as
  /// failed. Generous, because the permission prompt is part of it and a
  /// nurse may be reading it -- but finite: an attempt stuck inside Play
  /// Services used to stay "in progress" for ever, so nothing ever said this
  /// phone would not ring, and every later sign-in waited on the same stuck
  /// attempt instead of making its own.
  final Duration attemptTimeout;

  /// Stands in for [init] in tests, where there is no Firebase to start.
  final Future<void> Function()? _initializer;

  final ApiClient _api;
  final _local = FlutterLocalNotificationsPlugin();

  String? _token;
  StreamSubscription<String>? _refreshSub;
  StreamSubscription<RemoteMessage>? _foregroundSub;

  /// Called when the nurse taps a notification, with the call id it carried, so
  /// the app can open on that call rather than wherever it was left.
  void Function(int callId)? onCallTapped;

  /// Called when a call (or its cancellation) arrives while the app is open.
  /// The copy of the alert posted then is silent, because the feed is the
  /// thing that rings in the foreground -- so the feed has to be told now
  /// rather than find out at its next poll.
  void Function()? onForegroundCall;

  bool _ready = false;
  bool _wanted = false;
  int _generation = 0;
  Timer? _retry;
  Future<void>? _registration;
  Future<void>? _initializing;
  StreamSubscription<RemoteMessage>? _openedSub;

  bool _failed = false;
  bool _disposed = false;
  DateTime? _registeredAt;

  /// The server's copy is refreshed this often even when nothing has changed
  /// here. It is an upsert, so it costs one small request, and it is the only
  /// thing that puts a registration back after the server has lost it.
  static const Duration reRegisterEvery = Duration(minutes: 30);

  /// True once a token has been handed to the server. Exposed so the UI can say
  /// "this phone will not ring" rather than letting a nurse assume it will.
  bool get registered => _token != null;

  bool get wanted => _wanted;

  /// True when this phone is meant to ring, an attempt to register it has
  /// finished, and it did not work. False while the first attempt is still
  /// out, so the warning does not flash on every launch.
  bool get registrationFailed => _wanted && _token == null && _failed;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> init() =>
      _initializing ??= _init().whenComplete(() => _initializing = null);

  Future<void> _init() async {
    if (_ready) return;
    try {
      await Firebase.initializeApp();
    } catch (e) {
      // A missing or wrong google-services.json is a build-time mistake, not
      // something to crash a running ward over. The app still shows calls when
      // it is open; it just will not wake up.
      debugPrint('Firebase ishga tushmadi: $e');
      return;
    }

    await _local.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_notification'),
      ),
      onDidReceiveNotificationResponse: (r) => _handlePayload(r.payload),
    );
    final android = _local
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await android?.createNotificationChannel(_callsChannel);
    try {
      await android?.deleteNotificationChannel(
        channelId: _legacyCallsChannelId,
      );
    } catch (_) {}

    // Android 13+ refuses to show anything without this, and refuses silently.
    await FirebaseMessaging.instance.requestPermission();
    await _local
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();

    FirebaseMessaging.onBackgroundMessage(handleBackgroundMessage);
    _foregroundSub = FirebaseMessaging.onMessage.listen(_showForeground);
    _openedSub = FirebaseMessaging.onMessageOpenedApp.listen(_handleMessageTap);

    // The notification that launched a terminated app is delivered once, here,
    // and nowhere else.
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial != null) _handleMessageTap(initial);

    _ready = true;
  }

  /// Sends this phone's token to the server. Safe to call on every sign-in: the
  /// backend upserts, so a nurse signing in on a phone she has used before does
  /// not accumulate duplicate registrations.
  void setWanted(bool wanted) {
    if (_wanted == wanted) return;
    _wanted = wanted;
    ++_generation;
    _retry?.cancel();
    if (wanted) {
      _retry = Timer.periodic(const Duration(minutes: 1), (_) => _register());
      _register();
    } else {
      unregister();
    }
    _changed();
  }

  Future<void> register() {
    setWanted(true);
    return _register();
  }

  Future<void> _register() {
    if (!_wanted) return Future.value();
    final at = _registeredAt;
    if (_token != null &&
        at != null &&
        DateTime.now().difference(at) < reRegisterEvery) {
      return Future.value();
    }
    final generation = _generation;
    return _registration ??= _registerOnce()
        .timeout(
          attemptTimeout,
          onTimeout: () {
            debugPrint('Push ro‘yxati: urinish vaqti tugadi');
            if (_wanted && generation == _generation && _token == null) {
              _attemptFailed();
            }
          },
        )
        // Cleared on a timeout as well, so the next minute's retry is a new
        // attempt rather than another wait on this one. If the stuck attempt
        // does come back later it still registers the phone; the server's
        // side is an upsert, so two attempts landing is harmless.
        .whenComplete(() => _registration = null);
  }

  Future<void> _registerOnce() async {
    final generation = _generation;
    final credential = _api.accessToken;
    if (credential == null) return;
    try {
      await (_initializer ?? init)();
      if (!_wanted || generation != _generation) return;
      if (!_ready) return _attemptFailed();
      final token = await FirebaseMessaging.instance.getToken();
      if (!_wanted || generation != _generation) return;
      if (token == null) return _attemptFailed();
      await _api.registerPushToken(token);
      if (!_wanted || generation != _generation) {
        await _api.unregisterPushToken(token, accessToken: credential);
        return;
      }
      _token = token;
      _registeredAt = DateTime.now();
      _failed = false;
      _changed();
      await _refreshSub?.cancel();
      _refreshSub = FirebaseMessaging.instance.onTokenRefresh.listen((_) {
        _token = null;
        _register();
      });
    } catch (e) {
      debugPrint('Push ro‘yxati yangilanmadi: $e');
      // A timer retries while this session still wants notifications.
      if (_wanted && generation == _generation) _attemptFailed();
    }
  }

  void _attemptFailed() {
    _failed = true;
    _changed();
  }

  Future<void> unregister() async {
    _wanted = false;
    ++_generation;
    _retry?.cancel();
    _retry = null;
    await _refreshSub?.cancel();
    _refreshSub = null;
    // Bounded: a registration stuck inside Play Services must not hold a
    // sign-out open. One that finishes later sees the generation has moved on
    // and withdraws its own token.
    try {
      await _registration?.timeout(const Duration(seconds: 5));
    } catch (_) {}
    final token = _token;
    _token = null;
    _registeredAt = null;
    _failed = false;
    _changed();
    if (token != null) {
      try {
        await _api.unregisterPushToken(token);
      } catch (_) {
        // Retire the FCM address as well if the API is unavailable.
        try {
          await FirebaseMessaging.instance.deleteToken();
        } catch (_) {}
      }
    }
    try {
      await _local.cancelAll();
    } catch (_) {}
  }

  Future<void> reconcile(Set<int> activeIds) async {
    if (!_ready || !_wanted) return;
    try {
      final shown = await _local.getActiveNotifications();
      final stale = staleCallNotificationIds(shown, activeIds);
      for (final id in stale) {
        await _local.cancel(id: id);
      }
      if (stale.isNotEmpty) await _syncLockScreen();
    } catch (_) {}
  }

  /// Android does not display FCM notifications while the app is in the
  /// foreground, so it is posted by hand. Without this, a nurse looking at
  /// another screen in this same app would get nothing at all.
  Future<void> _showForeground(RemoteMessage m) =>
      handleForeground(m.data, fallbackId: m.hashCode);

  @visibleForTesting
  Future<void> handleForeground(
    Map<String, dynamic> data, {
    int? fallbackId,
  }) async {
    if (!_wanted || !await _belongsToSession(data)) return;
    // Before anything else: what is posted below is silent, so the sound for
    // this call depends on the feed hearing about it.
    onForegroundCall?.call();
    if (data['type'] == 'ack') {
      final id = int.tryParse(data['call_id']?.toString() ?? '');
      if (id != null) await clearCall(id);
      return;
    }
    final room = data['room_number'];
    if (room == null) return;
    final floor = data['floor'];
    try {
      await _local.show(
        id:
            int.tryParse(data['call_id']?.toString() ?? '') ??
            fallbackId ??
            room.hashCode,
        title: data['title'] ?? 'Xona $room chaqirdi!',
        body: data['body'] ?? (floor == null ? null : '$floor-qavat'),
        notificationDetails: _callDetails(silent: true),
        payload: data['call_id']?.toString(),
      );
    } catch (e) {
      debugPrint('Bildirishnoma ko‘rsatilmadi: $e');
    }
  }

  void _handleMessageTap(RemoteMessage m) =>
      _handlePayload(m.data['call_id']?.toString());

  void _handlePayload(String? raw) {
    final id = int.tryParse(raw ?? '');
    if (id != null) onCallTapped?.call(id);
  }

  /// Clears a call's notification once it has been answered. Without this an
  /// `ongoing` alert would sit on the lock screen after the nurse has already
  /// been to the room, and the next one would be easy to mistake for it.
  Future<void> clearCall(int callId) async {
    try {
      await _local.cancel(id: callId);
    } catch (_) {}
    await _syncLockScreen();
  }

  static const _alarmPlatform = MethodChannel('uz.boos.nursecall/alarm');

  /// The activity shows over the lock screen only while a call is ringing,
  /// and a ringing notification counts. Taking one down is therefore a moment
  /// to tell it, or a phone answered from the lock screen would stay open
  /// until it was next resumed.
  Future<void> _syncLockScreen() async {
    try {
      await _alarmPlatform.invokeMethod('syncLockScreen');
    } catch (_) {
      // A desk build, tests, or a native side older than this call.
    }
  }

  static const _platform = MethodChannel('uz.boos.nursecall/settings');

  /// Asks Android what it will actually do with an alert on this handset.
  ///
  /// Not what the app configured -- what the system reports now. The channel is
  /// the user's once created, and Do Not Disturb silences even an alarm channel
  /// unless this app has been let through. A nurse who believes the phone will
  /// ring when it will not is worse off than one who knows it will not.
  Future<NotificationState> notificationState() async {
    try {
      final m = await _platform.invokeMapMethod<String, dynamic>(
        'notificationState',
      );
      return m == null
          ? NotificationState.unknown
          : NotificationState.fromMap(m);
    } catch (_) {
      return NotificationState.unknown;
    }
  }

  /// Opens the system screen where the call channel's sound and importance live.
  Future<void> openSystemSettings() async {
    try {
      await _platform.invokeMethod('openChannelSettings', {
        'channelId': callsChannelId,
      });
    } catch (_) {}
  }

  /// Opens the screen where [state]'s problem is actually fixed: the volume
  /// sliders for a silenced alarm stream, the app's own page for a battery
  /// restriction, the call channel for everything else.
  Future<void> openFixFor(NotificationState state) async {
    final method = !state.appEnabled
        ? null
        : state.alarmVolume == 0
        ? 'openSoundSettings'
        : state.backgroundRestricted
        ? 'openAppSettings'
        // Last, matching the order in NotificationState.problem: this one is
        // only ever the reported problem once nothing above it is wrong.
        : !state.fullScreenAllowed
        ? 'openFullScreenSettings'
        : null;
    if (method == null) return openSystemSettings();
    try {
      await _platform.invokeMethod(method);
    } catch (_) {
      await openSystemSettings();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _wanted = false;
    ++_generation;
    _retry?.cancel();
    _openedSub?.cancel();
    _refreshSub?.cancel();
    _foregroundSub?.cancel();
    super.dispose();
  }
}
