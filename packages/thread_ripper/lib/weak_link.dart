// Whether the link is a weak one, told from what the app sees anyway, so
// that the app's 弱网模式 can switch itself on and off.
//
// The mode was a switch the viewer set before a flight. On a train the
// link is good at one station and gone in the next cutting, and nobody
// sets a switch for that. What the app has without asking the network for
// anything:
// - Playback waiting on the download ([waited]): the seconds of it, and
//   how many separate waits.
// - Its own requests ([request]): the ones that got no answer, and how
//   long the answered ones took.
// - A stream that broke off ([brokeOff]).
//
// On, when the last [onWindow] holds enough of any of these. Off again
// only after it has been on for [hold] and the last [offWindow] was clean
// while the app was in use (a quiet app says nothing of the link). A link
// that turns weak again soon after it was taken for good doubles the hold,
// up to [mostHold]: the mode itself is what makes a weak link look clean
// (a lower quality, minutes downloaded ahead), and a train's link is good
// and bad by turns for hours.
//
// What the figures stand on (docs/thread-ripper.md, 2026-12-10, has the
// sources): on a train at 300 to 350 km/h a handover fails every 43 to 83
// s and takes the link away for 1 to 10 s, while the round trip stays at
// 150 to 350 ms in the middle. So a train is told by the waits, the
// requests without an answer and the streams broken off, never by
// [slowMs]; that one is a satellite link's, and near where Chromium's
// estimator puts 2G (an HTTP round trip of 1420 ms). Four failed of the
// last ten is what WeChat's mars takes for a bad link. Ten minutes of
// [hold] and of [offWindow] are longer than a stop at a station, where
// the link is a good one for a few minutes. None of it was tried on a
// train.

/// See the head of this file. Times are the caller's ([now]) in tests.
class RipperWeakLink {
  RipperWeakLink({DateTime Function()? now, this.onChange})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Told when [weak] changes.
  void Function(bool weak)? onChange;

  static const onWindow = Duration(minutes: 3);
  static const offWindow = Duration(minutes: 10);
  static const hold = Duration(minutes: 10);
  static const mostHold = Duration(minutes: 60);

  /// A link taken for good that is weak again within this was not good.
  static const _againWithin = Duration(minutes: 30);

  /// Seconds of waiting, separate waits, requests without an answer (and
  /// their share of all), and streams broken off, in [onWindow].
  static const waitedSeconds = 8;
  static const waits = 3;
  static const failures = 3;
  static const failureShare = 0.25;
  static const breaks = 2;

  /// The median of the answered requests, with [slowLeast] of them at
  /// least: a satellite link's round trip and more.
  static const slowMs = 1500;
  static const slowLeast = 8;

  /// What a clean [offWindow] may still hold, and what shows that the app
  /// was in use meanwhile.
  static const cleanWaited = 2;
  static const cleanFailures = 1;
  static const usedPlayed = 120;
  static const usedRequests = 10;

  static const _kept = 600;

  final _waited = <DateTime>[];
  final _waitStarts = <DateTime>[];
  final _played = <DateTime>[];
  final _breaks = <DateTime>[];
  final _requests = <({DateTime at, int ms, bool answered})>[];

  bool _weak = false;
  DateTime? _since;
  DateTime? _clearedAt;
  Duration _hold = hold;

  bool get weak => _weak;

  /// How long it stays on at least, as it is now.
  Duration get holdFor => _hold;

  static void _add<T>(List<T> to, T value) {
    to.add(value);
    if (to.length > _kept) to.removeAt(0);
  }

  /// A second of playback waiting on the download. Not the first seconds
  /// of a start or of a seek, which every link has: the caller's to leave
  /// out.
  void waited() {
    final now = _now();
    if (_waited.isEmpty ||
        now.difference(_waited.last) > const Duration(seconds: 2)) {
      _add(_waitStarts, now);
    }
    _add(_waited, now);
    _judge(now);
  }

  /// A second played.
  void played() {
    final now = _now();
    _add(_played, now);
    _judge(now);
  }

  /// A request of the app's own: answered after [ms], or left without an
  /// answer (a timeout, a connection that failed).
  void request({required int ms, required bool answered}) {
    final now = _now();
    _add(_requests, (at: now, ms: ms, answered: answered));
    _judge(now);
  }

  /// A stream broke off and had to be opened again.
  void brokeOff() {
    final now = _now();
    _add(_breaks, now);
    _judge(now);
  }

  /// Nothing is known, and the link is not weak: the network changed, or
  /// the setting was switched.
  void reset() {
    _waited.clear();
    _waitStarts.clear();
    _played.clear();
    _breaks.clear();
    _requests.clear();
    _since = null;
    _clearedAt = null;
    _hold = hold;
    if (_weak) {
      _weak = false;
      onChange?.call(false);
    }
  }

  static int _in(List<DateTime> of, DateTime since) =>
      of.where((at) => at.isAfter(since)).length;

  /// What the last [onWindow] holds that says the link is weak; null if
  /// nothing does. For a log.
  String? why({DateTime? now}) {
    final since = (now ?? _now()).subtract(onWindow);
    final waitedFor = _in(_waited, since);
    if (waitedFor >= waitedSeconds) return 'waited ${waitedFor}s';
    final starts = _in(_waitStarts, since);
    if (starts >= waits) return 'waits $starts';
    final broke = _in(_breaks, since);
    if (broke >= breaks) return 'breaks $broke';
    final recent = _requests.where((r) => r.at.isAfter(since)).toList();
    final failed = recent.where((r) => !r.answered).length;
    if (failed >= failures && failed >= recent.length * failureShare) {
      return 'failed $failed/${recent.length}';
    }
    final took = [
      for (final r in recent)
        if (r.answered) r.ms,
    ]..sort();
    if (took.length >= slowLeast && took[took.length ~/ 2] >= slowMs) {
      return 'slow ${took[took.length ~/ 2]}ms';
    }
    return null;
  }

  bool _clean(DateTime now) {
    final since = now.subtract(offWindow);
    if (_in(_waited, since) > cleanWaited || _in(_breaks, since) > 0) {
      return false;
    }
    final recent = _requests.where((r) => r.at.isAfter(since)).toList();
    if (recent.where((r) => !r.answered).length > cleanFailures) return false;
    return _in(_played, since) >= usedPlayed ||
        recent.where((r) => r.answered).length >= usedRequests;
  }

  void _judge(DateTime now) {
    if (!_weak) {
      if (why(now: now) == null) return;
      // Weak again soon after it was taken for good: it was not.
      final cleared = _clearedAt;
      _hold = cleared != null && now.difference(cleared) < _againWithin
          ? (_hold * 2 > mostHold ? mostHold : _hold * 2)
          : hold;
      _weak = true;
      _since = now;
      onChange?.call(true);
      return;
    }
    if (now.difference(_since!) < _hold) return;
    if (why(now: now) != null || !_clean(now)) return;
    _weak = false;
    _clearedAt = now;
    onChange?.call(false);
  }
}
