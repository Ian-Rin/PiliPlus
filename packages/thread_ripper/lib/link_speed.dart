// What a link that comes and goes has carried lately, for one decision:
// which of a video's qualities it may play ([RipperLinkSpeed.pick]; the
// app's 弱网模式, on an airliner's satellite Wi-Fi).
//
// RipperSpeedMemory keeps one speed, the last measured, and a quality is
// carried at half as much again. On such a link one measurement is a
// moment's luck: seconds apart it does 0.9 and 3.7 Mbit/s, and it is gone
// for a minute now and then. So here:
// - The speed is the median of what was measured in the last [window], and
//   there is none until [least] measurements are in: a window that took a
//   minute because the link was gone meanwhile, or one that came in a burst,
//   does not move it.
// - A stream is carried at [headroom] times its bitrate, not 1.5: what plays
//   through the minute without a link is what the minutes with one brought
//   beyond the bitrate.
// - A raise that had to be taken back ([failed]) is not tried again for
//   [rest], and what was measured before it is forgotten.
//
// The speeds are the proxy's (BtrRangeProxy.onSpeed), both kinds: on its
// slow link's small windows a window's own speed is, like the other, of the
// video track alone, with its sound and the next window sharing the link,
// so each is the least the link does.

/// See the head of this file.
class RipperLinkSpeed {
  RipperLinkSpeed({
    this.window = const Duration(minutes: 10),
    this.least = 4,
    this.headroom = 3.0,
    this.rest = const Duration(minutes: 10),
  });

  final Duration window;
  final int least;
  final double headroom;
  final Duration rest;

  static const _kept = 64;

  final _samples = <({int kbps, DateTime at})>[];
  DateTime? _restUntil;

  /// A speed the proxy measured, in kbit/s.
  void note(int kbps, {DateTime? now}) {
    if (kbps <= 0) return;
    _samples.add((kbps: kbps, at: now ?? DateTime.now()));
    if (_samples.length > _kept) _samples.removeAt(0);
  }

  /// The median of the last [window]'s speeds in kbit/s; null with fewer
  /// than [least] of them.
  int? median({DateTime? now}) {
    final at = now ?? DateTime.now();
    final recent = [
      for (final sample in _samples)
        if (!at.isBefore(sample.at) && at.difference(sample.at) <= window)
          sample.kbps,
    ]..sort();
    if (recent.length < least) return null;
    final mid = recent.length ~/ 2;
    return recent.length.isOdd
        ? recent[mid]
        : (recent[mid - 1] + recent[mid]) ~/ 2;
  }

  /// Whether a stream of [bitsPerSecond] (picture and sound together) may
  /// be started on. Not while nothing is known, nor after a raise that
  /// failed, nor for a stream that states no bitrate.
  bool carries(int bitsPerSecond, {DateTime? now}) {
    final at = now ?? DateTime.now();
    final until = _restUntil;
    if (until != null && at.isBefore(until)) return false;
    final kbps = median(now: at);
    return kbps != null &&
        bitsPerSecond > 0 &&
        bitsPerSecond * headroom <= kbps * 1000;
  }

  /// The quality to play of [offered]: the stream of the quality set first,
  /// then those of the qualities below it, best first, each with the
  /// bitrate of its picture and sound together in bits a second (0 if it
  /// states none), played at [rate] (at twice the speed a stream needs twice
  /// its bitrate). The best one [carries]; the lowest if it carries none.
  ///
  /// While nothing is known (too few speeds, or a raise that failed
  /// lately): [held], the quality that played last, or the best offered
  /// below it; the lowest without one. A video before this one played at
  /// it moments ago, which says more of the link than nothing does.
  int pick(
    List<({int quality, int bandwidth})> offered, {
    double rate = 1,
    int? held,
    DateTime? now,
  }) {
    assert(offered.isNotEmpty);
    final at = now ?? DateTime.now();
    final times = rate > 1 ? rate : 1.0;
    final resting = _restUntil != null && at.isBefore(_restUntil!);
    if (resting || median(now: at) == null) {
      if (held != null) {
        for (final stream in offered) {
          if (stream.quality <= held) return stream.quality;
        }
      }
      return offered.last.quality;
    }
    for (final stream in offered) {
      if (carries((stream.bandwidth * times).round(), now: at)) {
        return stream.quality;
      }
    }
    return offered.last.quality;
  }

  /// The quality to go down to from [current], which kept playback waiting
  /// on a link doing [kbps] meanwhile (null if that is not known): the best
  /// of [offered] below it that [kbps] carries with [headroom], played at
  /// [rate]; the lowest if it carries none. With [kbps] not known, the one
  /// below [current]: straight to the lowest was four steps down for a
  /// start that took ten seconds. Null if [current] is the lowest already,
  /// or not one of [offered].
  int? lowerFrom(
    List<({int quality, int bandwidth})> offered,
    int current, {
    int? kbps,
    double rate = 1,
  }) {
    final at = offered.indexWhere((stream) => stream.quality == current);
    if (at < 0 || at == offered.length - 1) return null;
    final times = rate > 1 ? rate : 1.0;
    if (kbps == null || kbps <= 0) return offered[at + 1].quality;
    for (final stream in offered.skip(at + 1)) {
      if (stream.bandwidth > 0 &&
          stream.bandwidth * times * headroom <= kbps * 1000) {
        return stream.quality;
      }
    }
    return offered.last.quality;
  }

  /// The raised quality did not play, or nothing did.
  void failed({DateTime? now}) {
    _restUntil = (now ?? DateTime.now()).add(rest);
    _samples.clear();
  }

  void clear() {
    _samples.clear();
    _restUntil = null;
  }
}
