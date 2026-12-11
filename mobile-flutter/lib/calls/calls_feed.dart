import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/live_socket.dart';
import '../api/models.dart';
import 'shift_stats.dart';

/// How long to wait before the next poll after [consecutiveFailures] refreshes
/// in a row have failed.
///
/// The poll used to be a flat five seconds whenever the socket was down, with
/// no regard for whether the server was answering at all. On a clinic network
/// that blocks WebSockets outright -- which is exactly when the five-second
/// fallback is in charge -- a phone left open on a desk sent roughly seven
/// hundred requests an hour, forever, each one failing the same way. The watch
/// has backed off in that situation for a while (see PollPolicy.nextDelayMs);
/// this is the same ladder, 5 -> 10 -> 20 -> 30 seconds, so both devices behave
/// alike.
///
/// Nothing is delayed by this that was not already late: the ladder only moves
/// while the server is failing to answer, and the very first success puts it
/// back to [CallsFeed.fallbackPollInterval]. A working-but-socketless phone
/// still asks every five seconds.
Duration pollBackoff(Duration base, int consecutiveFailures) {
  if (consecutiveFailures <= 0) return base;
  final shift = consecutiveFailures.clamp(0, 3);
  final ms = CallsFeed.fallbackPollInterval.inMilliseconds << shift;
  final capped = ms.clamp(0, CallsFeed.pollInterval.inMilliseconds);
  // Never shorter than the interval already in force: a connected socket polls
  // every thirty seconds, and a failing request is no reason to ask faster.
  return capped <= base.inMilliseconds
      ? base
      : Duration(milliseconds: capped);
}

/// The ward's unanswered calls, kept fresh while the app is on screen.
///
/// Three clocks and a socket, deliberately separate:
///
///  - a **socket**, which carries the server's own "somebody just pressed a
///    button" the instant it happens;
///  - a **poll**, now slow, which exists only to heal whatever the socket
///    missed -- a connection that died quietly, a frame lost on a carrier NAT;
///  - a **tick** every second, which only re-renders the waiting counters;
///  - a **statistics refresh** every couple of minutes.
///
/// Folding the first two together is the tempting mistake. A WebSocket that
/// dies silently is the classic way to build a screen that looks live and is
/// not: the phone sleeps, the connection is dropped by something in the middle,
/// the socket object stays open and no error is ever delivered. On a ward that
/// failure mode looks exactly like a quiet night. So the poll stays -- just at
/// thirty seconds instead of five, since it is now a safety net rather than the
/// mechanism.
///
/// The socket never carries the call list itself, only the news that something
/// changed; the list is always re-read over HTTP. A dropped or duplicated event
/// therefore cannot leave the screen disagreeing with the server.
class CallsFeed extends ChangeNotifier {
  CallsFeed(
    this._api, {
    required this.onUnauthorized,
    this.onAcknowledged,
    this.onSnapshot,
    this.socketFactory,
  });

  final LiveSocket Function(void Function(LiveEvent), void Function(bool))?
  socketFactory;
  final void Function(Set<int>)? onSnapshot;
  int _generation = 0;
  int _refreshSequence = 0;

  /// The sequence of the newest refresh that came back with a list. A failure
  /// is believed unless a refresh started after it has already succeeded.
  int _lastSuccessSequence = 0;

  /// Requests for the call list that have not come back yet. The poll skips a
  /// turn while one is out: at five seconds a turn against a ten-second
  /// timeout, each new poll used to supersede the one before it, so on a slow
  /// network no answer was ever accepted and the board froze looking healthy.
  int _inFlight = 0;

  /// Bumped by [reset] only. An acknowledgement that outlives a stop/start of
  /// the feed still belongs to this nurse; one that outlives a reset does not.
  int _session = 0;
  bool _stopped = false;
  bool _disposed = false;
  bool _started = false;
  final Set<int> _pendingAcks = {};

  bool get isRunning => _started && !_stopped;

  final ApiClient _api;

  /// Called when the server stops recognising this session, so the app can send
  /// the nurse back to the login screen rather than showing a board that has
  /// quietly stopped updating. A stale board is worse than an empty one: it
  /// looks like a quiet ward.
  final VoidCallback onUnauthorized;

  /// Called once a call is no longer waiting, so its notification can be taken
  /// off the lock screen. An `ongoing` alert for a call somebody has already
  /// been to is worse than none: the next one is easy to mistake for it.
  final void Function(int callId)? onAcknowledged;

  /// The safety net, not the mechanism -- see the class comment. Still frequent
  /// enough that a nurse whose socket has died never waits more than this.
  static const Duration pollInterval = Duration(seconds: 30);

  /// Used while the socket is down, so a phone with no live connection is no
  /// worse off than it was before the socket existed.
  static const Duration fallbackPollInterval = Duration(seconds: 5);

  Timer? _poll;

  /// The interval the poll would use if the server were answering: thirty
  /// seconds with a live socket, five without one.
  Duration _pollBase = fallbackPollInterval;

  /// The interval actually in force, so the timer is only torn down and rebuilt
  /// when the number changes rather than on every refresh.
  Duration? _pollEvery;

  /// The interval the poll is running at right now, or null while it is not
  /// running. Exposed so the backoff can be asserted on from a test without
  /// waiting out real seconds.
  @visibleForTesting
  Duration? get pollEvery => _pollEvery;

  /// Refreshes that have failed in a row. Reset by the first success.
  int _consecutiveFailures = 0;

  Timer? _tick;
  Timer? _stats2;
  LiveSocket? _socket;
  bool _live = false;

  /// True when the server can reach this phone the instant a button is pressed.
  bool get live => _live;

  List<Call> _calls = const [];
  DateTime _now = DateTime.now();
  bool _loading = true;
  bool _reachable = true;
  BillingNotice? _notice;
  ShiftStats _stats = ShiftStats.empty;
  String? _clinicName;

  List<Call> get calls => _calls;
  DateTime get now => _now;
  bool get loading => _loading;
  BillingNotice? get notice => _notice;
  ShiftStats get stats => _stats;
  String? get clinicName => _clinicName;

  /// False once a refresh has failed. Surfaced in the UI because a phone that
  /// cannot reach the server shows an empty list, which is indistinguishable
  /// from a ward where nobody needs anything.
  bool get reachable => _reachable;

  bool _isDemo = false;
  bool get isDemo => _isDemo;
  int _nextDemoId = 200;

  void addSimulatedCall({String? roomNumber, int? floor}) {
    if (!_isDemo) return;
    final id = _nextDemoId++;
    final rooms = [
      '304-XONA (Palata A)',
      '102-XONA (Reanimatsiya)',
      '208-XONA (Kardiologiya)',
      '415-XONA (Muolaja)',
      '105-XONA (Tug‘ruqxona)',
    ];
    final room = roomNumber ?? rooms[id % rooms.length];
    final fl = floor ?? ((id % 4) + 1);
    final newCall = Call(
      callId: id,
      roomNumber: room,
      floor: fl,
      createdAt: DateTime.now(),
      status: 'active',
    );
    _calls = [newCall, ..._calls];
    onSnapshot?.call(_calls.map((c) => c.callId).toSet());
    notifyListeners();
  }

  void start({String? token}) {
    stop();
    _started = true;
    _stopped = false;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      _now = DateTime.now();
      notifyListeners();
    });

    if (token == 'demo_guest_token') {
      _isDemo = true;
      _clinicName = 'NurseCall Demo Markazi';
      _live = true;
      _reachable = true;
      _loading = false;
      _calls = [
        Call(
          callId: 101,
          roomNumber: '304-Palata (Koyka A)',
          floor: 3,
          createdAt: DateTime.now().subtract(const Duration(seconds: 16)),
          status: 'active',
        ),
        Call(
          callId: 102,
          roomNumber: '102-Palata (Reanimatsiya)',
          floor: 1,
          createdAt: DateTime.now().subtract(const Duration(seconds: 5)),
          status: 'active',
        ),
      ];
      _stats = const ShiftStats(
        answeredToday: 18,
        typicalAnswer: Duration(seconds: 12),
      );
      onSnapshot?.call(_calls.map((c) => c.callId).toSet());
      notifyListeners();
      return;
    }

    _isDemo = false;
    _consecutiveFailures = 0;
    _pollBase = fallbackPollInterval;
    _applyPollInterval();
    if (token != null) _connectSocket(token);
    refresh();
    _refreshNotice();
    _refreshStats();
    if (_clinicName == null) _refreshClinic();
    // Far less often than the call list: the strip is context for the shift, and
    // history is a heavier query that must never compete with finding out that
    // somebody is waiting.
    _stats2 = Timer.periodic(
      const Duration(minutes: 2),
      (_) => _refreshStats(),
    );
  }

  /// The app has come back to the front. A feed that is still running is only
  /// asked for the list again -- its socket reconnects by itself if it dropped
  /// -- and one that was stopped is started. "Resumed" also follows a
  /// pulled-down notification shade, a system dialog and, on the desk build,
  /// every click back into the window; restarting each time tore the socket
  /// down for nothing and stopped the feed under any request that was out.
  void resume({String? token}) {
    if (isRunning) {
      refresh();
    } else {
      start(token: token);
    }
  }

  void _startPolling(Duration every) {
    _poll?.cancel();
    _pollEvery = every;
    _poll = Timer.periodic(every, (_) {
      if (_inFlight == 0) refresh();
    });
  }

  /// Puts the poll on the interval the current base and failure count ask for.
  /// A no-op when that is already the interval running, so a steady stream of
  /// failures does not cancel and recreate the timer every few seconds.
  void _applyPollInterval() {
    final every = pollBackoff(_pollBase, _consecutiveFailures);
    if (_pollEvery == every && _poll != null) return;
    _startPolling(every);
  }

  void _connectSocket(String token) {
    final generation = _generation;
    void event(LiveEvent _) {
      if (!_stopped && generation == _generation) refresh();
    }

    void state(bool connected) {
      if (_stopped || generation != _generation) return;
      _live = connected;
      _pollBase = connected ? pollInterval : fallbackPollInterval;
      _applyPollInterval();
      if (connected) refresh();
      notifyListeners();
    }

    _socket =
        socketFactory?.call(event, state) ??
        LiveSocket(onEvent: event, onStateChanged: state);
    // A reconnect months into a desk PC's uptime must use the renewed token,
    // not the one this socket was first opened with.
    _socket!.tokenProvider = () => _api.accessToken;
    _socket!.connect(token);
  }

  void stop() {
    _started = false;
    _stopped = true;
    ++_generation;
    ++_refreshSequence;
    _socket?.dispose();
    _poll?.cancel();
    _tick?.cancel();
    _stats2?.cancel();
    _poll = null;
    _pollEvery = null;
    _tick = null;
    _stats2 = null;
    _socket = null;
    _live = false;
  }

  /// Never carry a previous nurse's cached clinic or calls into another session.
  void reset() {
    stop();
    ++_session;
    _calls = const [];
    _pendingAcks.clear();
    _clinicName = null;
    _notice = null;
    _stats = ShiftStats.empty;
    _loading = true;
    _reachable = true;
    notifyListeners();
  }

  Future<void> refresh() async {
    // The demo has no server behind it: asking one answers 401, which reads
    // as "signed out" and used to throw the visitor out of the demo.
    if (_stopped || _isDemo) return;
    final generation = _generation;
    final sequence = ++_refreshSequence;
    bool sameRun() => !_stopped && generation == _generation;
    bool current() => sameRun() && sequence == _refreshSequence;
    ++_inFlight;
    try {
      final list = await _api.activeCalls();
      if (sameRun() && sequence > _lastSuccessSequence) {
        _lastSuccessSequence = sequence;
      }
      if (!current()) return;
      // Oldest first, always. The nurse should not have to scan for the person
      // who has been waiting longest — and an arrival-ordered list buries them
      // as the ward gets busy, which is exactly when it matters.
      list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      final activeIds = list.map((c) => c.callId).toSet();
      for (final old in _calls) {
        if (!activeIds.contains(old.callId)) onAcknowledged?.call(old.callId);
      }
      onSnapshot?.call(activeIds);
      _calls = list.where((c) => !_pendingAcks.contains(c.callId)).toList();
      _reachable = true;
      _loading = false;
      // The server answered, so whatever the ladder had climbed to is over
      // with: back to asking as often as this phone is meant to.
      if (_consecutiveFailures != 0) {
        _consecutiveFailures = 0;
        _applyPollInterval();
      }
      notifyListeners();
    } on ApiException catch (e) {
      if (!sameRun()) return;
      if (e.isUnauthorized) {
        stop();
        onUnauthorized();
        return;
      }
      _failed(sequence);
    } catch (_) {
      if (!sameRun()) return;
      _failed(sequence);
    } finally {
      --_inFlight;
    }
  }

  /// A failure counts whether or not a later refresh has been started since:
  /// "superseded" used to swallow every timeout on a dead network, and the
  /// banner that says the list may be stale never appeared. Only a newer
  /// refresh that has already *succeeded* outranks it.
  void _failed(int sequence) {
    if (sequence < _lastSuccessSequence) return;
    _reachable = false;
    _loading = false;
    if (_consecutiveFailures < 3) {
      ++_consecutiveFailures;
      _applyPollInterval();
    }
    notifyListeners();
  }

  Future<void> _refreshClinic() async {
    final generation = _generation;
    try {
      final value = (await _api.clinic()).name;
      if (_stopped || generation != _generation) return;
      _clinicName = value;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _refreshStats() async {
    final generation = _generation;
    try {
      final value = ShiftStats.from(await _api.history(), DateTime.now());
      if (_stopped || generation != _generation) return;
      _stats = value;
      notifyListeners();
    } catch (_) {
      // Billing-gated and non-essential. A blocked clinic simply loses the
      // strip, which is the right thing to lose before an alert ever is.
    }
  }

  Future<void> _refreshNotice() async {
    final generation = _generation;
    try {
      final value = await _api.billingNotice();
      if (_stopped || generation != _generation) return;
      _notice = value;
      notifyListeners();
    } catch (_) {
      // The subscription banner is the least important thing on this screen;
      // failing to fetch it must never disturb the call list.
    }
  }

  /// Acknowledge, and drop the card immediately rather than waiting for the next
  /// poll. Five seconds of a card that is already answered still sitting there
  /// invites a second nurse to walk to the same room.
  Future<void> acknowledge(int callId) async {
    if (_stopped || !_pendingAcks.add(callId)) return;
    if (_isDemo) {
      _calls = _calls.where((c) => c.callId != callId).toList();
      _stats = ShiftStats(
        answeredToday: _stats.answeredToday + 1,
        typicalAnswer: const Duration(seconds: 10),
      );
      _pendingAcks.remove(callId);
      onAcknowledged?.call(callId);
      notifyListeners();
      return;
    }

    final generation = _generation;
    final session = _session;
    ++_refreshSequence;
    final removed = _calls.where((c) => c.callId == callId).toList();
    _calls = _calls.where((c) => c.callId != callId).toList();
    notifyListeners();
    try {
      await _api.acknowledge(callId);
      // Another nurse's feed entirely: nothing of this one is left to tidy.
      if (session != _session) return;
      _pendingAcks.remove(callId);
      onAcknowledged?.call(callId);
      // Whatever happened to the feed meanwhile: a list read taken before the
      // answer landed still names this call, and with the id no longer
      // pending it would put the card straight back.
      ++_refreshSequence;
      if (_stopped) return;
      _refreshStats();
      // Restarted while the answer was out: the read just discarded was the
      // restart's own, so ask again rather than wait for the next poll.
      if (generation != _generation) refresh();
    } catch (e) {
      if (session != _session) return;
      // Always, whatever happened to the feed in the meantime. The nurse who
      // taps and pockets the phone stops the feed while this request is still
      // out; leaving the id here hid a call that was never answered from
      // every later refresh, with no error and no way to answer it.
      _pendingAcks.remove(callId);
      if (e is ApiException && e.isUnauthorized) {
        stop();
        onUnauthorized();
        return;
      }
      // Restore only this call, preserving unrelated arrivals.
      if (!_calls.any((c) => c.callId == callId)) {
        _calls = [..._calls, ...removed]
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      }
      if (!_disposed) notifyListeners();
      // Confirm the restored card against the server, on a feed restarted in
      // the meantime too. A stopped one re-reads the list when it next starts.
      if (!_stopped) await refresh();
      rethrow;
    }
  }

  @override
  void dispose() {
    stop();
    _disposed = true;
    super.dispose();
  }
}
