import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// See desktop_window.dart for why this is the legacy import.
import 'package:window_manager/legacy.dart';

import '../api/models.dart';
import '../calls/alarm_service.dart';

/// Set at startup on the desk builds only, for the settings screen's sound
/// test.
DesktopAlarm? desktopAlarm;

/// The desk alarm -- Windows, macOS and Linux alike: the same chime the phones
/// use, looped until the call is answered or silenced, a notification naming
/// the room, and the window pulled in front of whatever else the PC is
/// showing.
///
/// A ward PC is used for other things -- charts, the lab system, a browser --
/// and the NurseCall window is behind them most of the shift. A sound alone
/// tells the nurse *that* somebody is calling; the window coming forward tells
/// her *who*, without her having to find it.
class DesktopAlarm implements AlarmBackend {
  DesktopAlarm();

  final AudioPlayer _player = AudioPlayer(playerId: 'nursecall-alarm');
  final FlutterLocalNotificationsPlugin _toasts =
      FlutterLocalNotificationsPlugin();

  /// Resolves to whether notifications can be shown at all. Null until
  /// [init] has started it.
  ///
  /// Deliberately a future that [init] starts and does not await. On macOS the
  /// plugin's initialize() puts up the system permission dialog and does not
  /// return until somebody answers it, and main() awaits init() before
  /// runApp() -- so awaiting this left the first macOS build sitting as a
  /// black window behind a modal dialog, with no way to tell from the window
  /// that anything was wrong. The chime and the window being pulled forward
  /// are the alarm; a notification is a courtesy, and a courtesy is allowed to
  /// arrive a moment late.
  Future<bool>? _toastsReady;
  final Set<int> _toasted = {};

  /// Resolves once the chime has been loaded, or has given up being loaded.
  /// Held so that [start] can wait for it instead of startup waiting for it.
  Future<void>? _sound;

  /// Called once at startup, before the first call can arrive.
  ///
  /// Returns as soon as both halves are *started*. Neither is awaited here,
  /// and neither may be awaited by anything that runs before the first frame:
  /// on Linux the runner maps the window only once Flutter paints (see
  /// linux/runner/my_application.cc), so a step that blocks at startup is not
  /// a slow start, it is a PC with no window on it at all.
  Future<void> init() async {
    _sound = _loadSound();
    // Started here rather than at the first call, so that on macOS the
    // permission dialog is met on a quiet screen instead of over a room that
    // is already ringing. Not awaited: see [_toastsReady].
    _toastsReady = _initToasts();
  }

  Future<void> _loadSound() async {
    try {
      await _player.setReleaseMode(ReleaseMode.loop);
      await _player.setVolume(1.0);
      // Opened now rather than on the first call: the first ring should not
      // wait on a file being decoded.
      //
      // The timeout is not caution, it is a measurement: on a Linux PC with no
      // sound card GStreamer sits on this call for ever, with two live threads
      // (wavparse, typefind) and no error. Ten seconds is far longer than a
      // local wav file needs and far shorter than a shift.
      await _player
          .setSource(AssetSource('sounds/nursecall_chime.wav'))
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('Signal ovozi yuklanmadi: $e');
    }
  }

  Future<bool> _initToasts() async {
    try {
      // All three desks are configured in one go. The plugin only reads the
      // block for the OS it is running on, so there is no branch here, and
      // adding a platform later means adding a block rather than finding every
      // `if (Platform.isWindows)` in the file.
      return await _toasts.initialize(
            settings: const InitializationSettings(
              windows: WindowsInitializationSettings(
                appName: 'NurseCall',
                appUserModelId: 'Boos.NurseCall.Desktop',
                // Identifies this app's toast activator to Windows. Fixed for
                // good: changing it orphans toasts from older installs.
                guid: 'b7d5c3a2-4f1e-4c8a-9e6d-2a1f0c3b5d71',
              ),
              macOS: DarwinInitializationSettings(
                // Asked for at startup rather than on the first call: a
                // permission dialog is not something a nurse should meet while
                // a room is already ringing.
                requestAlertPermission: true,
                // The chime below is this app's own, looping. A second sound
                // from Notification Center on top of it is only noise -- and
                // not asking for the permission is one less dialog to dismiss.
                requestSoundPermission: false,
                requestBadgePermission: false,
              ),
              linux: LinuxInitializationSettings(
                // Shown on the notification's click action by desktops that
                // display one at all. Uzbek, like the rest of the UI.
                defaultActionName: 'Ochish',
                // Same reasoning as requestSoundPermission above: this app is
                // already making the noise.
                defaultSuppressSound: true,
              ),
            ),
            onDidReceiveNotificationResponse: (_) => _bringToFront(),
          ) ??
          false;
    } catch (e) {
      // The sound and the window are the alarm; a notification is a courtesy.
      // A PC with notifications turned off -- or a Linux box with no
      // notification daemon running at all, which is normal on a bare desktop
      // -- must still ring.
      debugPrint('Bildirishnoma tizimi ishlamadi: $e');
      return false;
    }
  }

  /// Plays the chime once, for the settings screen's "test the sound" row.
  Future<void> test() async {
    final probe = AudioPlayer();
    try {
      await probe.setVolume(1.0);
      await probe.play(AssetSource('sounds/nursecall_chime.wav'));
      await probe.onPlayerComplete.first.timeout(const Duration(seconds: 6));
    } catch (_) {
    } finally {
      await probe.dispose();
    }
  }

  @override
  Future<void> start(Set<int> callIds, List<Call> arrived) async {
    // Normally finished long ago; awaited here for the case where a call
    // arrives in the first seconds, before the file has finished loading.
    await _sound;
    if (_player.state != PlayerState.playing) {
      try {
        await _player.resume();
      } catch (e) {
        debugPrint('Signal chalinmadi: $e');
      }
    }
    for (final id in _toasted.difference(callIds).toList()) {
      await _cancelToast(id);
    }
    for (final call in arrived) {
      await _toast(call);
    }
    if (arrived.isNotEmpty) await _bringToFront();
    // Kept on top while anything rings, so a click elsewhere does not bury the
    // call again before somebody has answered it.
    await _setOnTop(true);
  }

  @override
  Future<void> stop() async {
    try {
      await _player.stop();
    } catch (_) {}
    for (final id in _toasted.toList()) {
      await _cancelToast(id);
    }
    await _setOnTop(false);
  }

  Future<void> _toast(Call call) async {
    final ready = _toastsReady;
    if (ready == null || !await ready) return;
    try {
      await _toasts.show(
        id: call.callId,
        title: '${call.roomNumber} chaqirmoqda',
        body: '${call.floor}-qavat',
        notificationDetails: NotificationDetails(
          windows: WindowsNotificationDetails(
            // The chime is already looping; the toast's own sound on top of it
            // would only be noise.
            audio: WindowsNotificationAudio.silent(),
            duration: WindowsNotificationDuration.long,
          ),
          macOS: const DarwinNotificationDetails(presentSound: false),
          linux: const LinuxNotificationDetails(
            // critical is the one urgency level that most Linux desktops
            // exempt from both auto-dismissal and Do Not Disturb. A call that
            // faded out after four seconds because the nurse was looking
            // elsewhere is a call nobody answered.
            urgency: LinuxNotificationUrgency.critical,
            timeout: LinuxNotificationTimeout.expiresNever(),
            suppressSound: true,
          ),
        ),
        payload: '${call.callId}',
      );
      _toasted.add(call.callId);
    } catch (e) {
      debugPrint('Bildirishnoma ko‘rsatilmadi: $e');
    }
  }

  Future<void> _cancelToast(int id) async {
    _toasted.remove(id);
    try {
      await _toasts.cancel(id: id);
    } catch (_) {}
  }

  Future<void> _bringToFront() async {
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {}
  }

  Future<void> _setOnTop(bool value) async {
    try {
      await windowManager.setAlwaysOnTop(value);
    } catch (_) {}
  }
}
