// How far ahead a video is downloaded and how long playback gathers after
// it ran dry, set as it plays from what it has done lately, where both
// were figures fixed for a whole video (the app's 弱网模式).
//
// - Ahead. mpv drops what it has downloaded at every change of quality, so
//   much ahead is worth having only where the quality stays: [ahead] starts
//   at the least and grows by a second for every second played since the
//   quality last changed (or the video was opened), up to the most. A link
//   whose speed keeps changing keeps little ahead and its quality close to
//   the speed; one that holds a quality for minutes ends up with minutes
//   ahead, which is what plays through a tunnel.
// - The wait after a dry spell. One dry spell is a moment's bad luck; on a
//   train they come in runs, a handover every 8 to 14 s at speed, and
//   playing on after four seconds gathered means standing still again
//   seconds later. [pauseWait] is [leastWait], and [waitStep] more for
//   every further dry spell in the last [stallWindow], up to [mostWait]:
//   fewer, longer pauses, back to the least once they have stopped.

/// See the head of this file. One for a player, told what playback does.
class RipperPace {
  RipperPace({
    DateTime Function()? now,
    this.growth = 1.0,
    this.stallWindow = const Duration(minutes: 2),
    this.leastWait = 4.0,
    this.mostWait = 10.0,
    this.waitStep = 2.0,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Seconds [ahead] grows by for every second played on the same quality.
  final double growth;

  final Duration stallWindow;
  final double leastWait;
  final double mostWait;
  final double waitStep;

  int _stable = 0;
  final _stalls = <DateTime>[];

  /// The quality changed, or the video was opened (again): what is ahead
  /// starts over.
  void changed() => _stable = 0;

  /// A second of the video played.
  void played() => _stable++;

  /// Playback ran dry (not a start's wait, nor a seek's).
  void stalled() {
    _stalls.add(_now());
    if (_stalls.length > 32) _stalls.removeAt(0);
  }

  /// Seconds to download ahead, within [least] and [most].
  int ahead({required int least, required int most}) => most <= least
      ? least
      : (least + (_stable * growth).round()).clamp(least, most);

  /// Seconds to gather before playing on after a dry spell.
  double get pauseWait {
    final since = _now().subtract(stallWindow);
    _stalls.removeWhere((at) => at.isBefore(since));
    final further = _stalls.length > 1 ? _stalls.length - 1 : 0;
    return (leastWait + waitStep * further).clamp(leastWait, mostWait);
  }
}
