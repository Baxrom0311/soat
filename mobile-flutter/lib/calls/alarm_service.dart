import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../api/models.dart';

/// Calls older than this no longer start the in-app alarm.
///
/// Matches the server's RENOTIFY_MAX_HOURS: past two hours the server stops
/// re-sending pushes, because a call still open by then is almost always one a
/// nurse dealt with and never closed, and an alarm that keeps crying wolf gets
/// silenced for good. The app must not undo that by ringing on every launch
/// until the twelve-hour expiry finally closes the call.
const alarmMaxAge = Duration(hours: 2);

/// The calls the alarm should be ringing for: active, recent, and not ones the
/// nurse has already silenced.
Set<int> ringingIds(Iterable<Call> calls, Set<int> silenced, DateTime now) => {
  for (final c in calls)
    if (c.status == 'active' &&
        !silenced.contains(c.callId) &&
        c.waited(now) < alarmMaxAge)
      c.callId,
};

bool shouldRing(Iterable<Call> calls, Set<int> silenced, DateTime now) =>
    ringingIds(calls, silenced, now).isNotEmpty;

/// Where the sound actually comes from. Android rings through a foreground
/// service; the Windows desk build plays the chime itself (see
/// desktop/desktop_alarm.dart). The screen does not care which.
abstract class AlarmBackend {
  /// Rings for exactly [callIds]. [arrived] are the calls in that set that were
  /// not ringing a moment ago -- what a desktop toast should name.
  Future<void> start(Set<int> callIds, List<Call> arrived);
  Future<void> stop();
}

/// A backend that can be asked whether it is ringing right now. Android can:
/// the service is stopped from its own notification ("Ovozni o‘chirish")
/// without this side ever being told. A backend that does not implement it is
/// taken at its word.
abstract class AlarmProbe {
  Future<bool> isRinging();
}

/// Thrown by a backend that was asked to ring and could not -- on Android,
/// a foreground service refused because the app is in the background.
class AlarmRefused implements Exception {
  const AlarmRefused();
  @override
  String toString() => 'AlarmRefused';
}

class _AndroidAlarm implements AlarmBackend, AlarmProbe {
  static const MethodChannel _channel = MethodChannel(
    'uz.boos.nursecall/alarm',
  );

  @override
  Future<void> start(Set<int> callIds, List<Call> arrived) async {
    final started = await _channel.invokeMethod<bool>('startAlarm', {
      'callIds': callIds.toList(),
    });
    // The native side answers false rather than throwing; the answer used to
    // be dropped, which left this side believing an alarm was ringing.
    if (started == false) throw const AlarmRefused();
  }

  @override
  Future<void> stop() => _channel.invokeMethod('stopAlarm');

  @override
  Future<bool> isRinging() async =>
      await _channel.invokeMethod<bool>('isAlarmPlaying') ?? false;
}

/// Drives the alarm (CallAlarmService on Android, a looping chime on Windows).
///
/// The alarm is a foreground service rather than something the screen owns,
/// so it keeps ringing after the nurse leaves the app, and stops only when the
/// calls are answered, silenced, or too old to matter. The service is told
/// which calls it rings for: muting it from its notification mutes those calls,
/// and a new call starts it again.
class AlarmService {
  AlarmService._();
  static final AlarmService instance = AlarmService._();

  /// Swapped for the desktop backend at startup on Windows, and for a fake in
  /// tests.
  AlarmBackend backend = _AndroidAlarm();

  Set<int> _ids = const {};

  /// False when the backend refused the last start, or was found not to be
  /// ringing after all.
  bool _ringing = false;

  /// Whether an alarm is believed to be sounding. Not merely "was asked to":
  /// the screen keeps the feed alive in the background only while this is
  /// true, and a phone that was refused must fall back to the push path.
  bool get isPlaying => _ids.isNotEmpty && _ringing;

  /// Set by [invalidate]: the next [sync] tells the backend again, whatever
  /// it was told last.
  bool _resend = false;

  /// Makes the next [sync] send its answer to the backend even if nothing has
  /// changed -- a start for a set that is the same, a stop for a set that is
  /// empty. Called when the app comes back to the front: a start refused in
  /// the background, or an alarm muted from its notification, would otherwise
  /// never be retried while the set of waiting calls happened to stay the
  /// same. The native side keeps its own record of which calls were muted, so
  /// re-sending does not un-mute them.
  ///
  /// A flag rather than forgetting the set: with the set emptied, a sync for
  /// no calls took "nothing was ringing" at its word and sent no stop, which
  /// could leave the service ringing with nothing that believed it should not.
  void invalidate() => _resend = true;

  /// Asks the backend, where it can be asked, and corrects [isPlaying].
  Future<bool> confirmPlaying() async {
    final backend = this.backend;
    if (_ids.isEmpty || !_ringing || backend is! AlarmProbe) return isPlaying;
    try {
      final asked = _ids;
      final ringing = await (backend as AlarmProbe).isRinging();
      if (identical(asked, _ids)) _ringing = ringing;
    } catch (_) {}
    return isPlaying;
  }

  /// Rings for exactly [callIds]; an empty set stops it. Cheap to call on every
  /// feed update: the platform is only told when the set changes. [calls] is
  /// the list the ids came from, so a backend can say which room is calling.
  Future<void> sync(Set<int> callIds, {Iterable<Call> calls = const []}) async {
    if (callIds.isEmpty) return stopAlarm();
    if (!_resend && setEquals(callIds, _ids)) return;
    _resend = false;
    final arrived = [
      for (final c in calls)
        if (callIds.contains(c.callId) && !_ids.contains(c.callId)) c,
    ];
    // Recorded before the call, not after: if Android refuses (starting a
    // foreground service from the background), retrying every tick would only
    // repeat the refusal. The next change to the set tries again, and the push
    // notification rings meanwhile.
    final ids = _ids = Set.unmodifiable(callIds);
    _ringing = true;
    try {
      await backend.start(callIds, arrived);
    } catch (e) {
      debugPrint('Alarm start xatosi: $e');
      if (identical(ids, _ids)) _ringing = false;
    }
  }

  /// Stops the sound and vibration now.
  Future<void> stopAlarm() async {
    if (_ids.isEmpty && !_resend) return;
    _resend = false;
    _ids = const {};
    _ringing = false;
    try {
      await backend.stop();
    } catch (e) {
      debugPrint('Alarm stop xatosi: $e');
    }
  }
}
