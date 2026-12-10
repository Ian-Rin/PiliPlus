// A slow link's settings, set by what the link is doing.
//
// RipperDownloadSettings.slowLink's figures (how long to wait for a first
// byte, when to ask a second node, how many connections) and the app's ten
// minutes of download ahead were set from two passengers' reports of an
// airliner's satellite Wi-Fi. The link the viewer is on may be another
// operator's, another satellite's, or the same one on a worse day, and the
// app cannot be changed in the air. So the figures follow three things the
// proxy sees anyway (BtrRangeProxy feeds them in):
//
// 1. How long a piece waits for its first byte. The timings are multiples
//    of the slowest tenth ([_timings]), within bounds: when a second node
//    is asked follows it both ways, the two timeouts only upwards from the
//    ones first set. The tenth is quick to rise and slow to fall
//    ([firstByteP90]). One guard: a timeout that is too short cuts off the
//    slow answers, which then are never measured. Where many requests time
//    out while others are answered, no timing goes below the one first
//    set, and with still more, half as much again.
// 2. How long the link was gone while pieces were asked for. The download
//    ahead is twice the longest of the last hour and two minutes, ten
//    minutes at least and twenty at most ([bufferSeconds]).
// 3. What the video track downloaded at with 4, 6 and 2 connections
//    ([noteSpeed]). The link's speed moves more from one minute to the next
//    than the connections can change it, so the counts are tried in turns,
//    two measurements at a time, until each has six, and compared by their
//    medians; a count replaces the one in use only when its median is a
//    fifth better. Trying is done only while the player is not waiting on
//    the download, and what was measured is kept for three hours.
// 4. The same first bytes set how long a piece is to take
//    ([pieceMsFor]), and with it how much is asked for in one request.
//
// Everything is kept in memory, for as long as the app runs, and shared by
// the proxies of the videos played (each video has its own proxy).

import 'dart:math';

import 'package:thread_ripper/btr/downloader.dart';

/// See the head of this file.
class RipperLinkTuner {
  RipperLinkTuner({DateTime Function()? now, this.onChange})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Told what changed, in a line for a log.
  void Function(String what)? onChange;

  // -------------------------------------------------------------------
  // 1. The timings.

  /// Ten minutes of them: a phone's first flight record had 77 requests a
  /// minute, and the 60 kept until then were its last 47 seconds.
  static const _firstByteKept = 900;
  static const _firstByteFor = Duration(minutes: 10);
  static const _firstByteLeast = 10;

  /// The last of them, for a link that has just slowed (see [firstByteP90]).
  static const _firstByteRecent = 60;

  /// Timeouts are counted against the answers of this long.
  static const _timeoutFor = Duration(minutes: 2);

  /// Not more often than this: every change is a new settings object.
  static const _retimeEvery = Duration(seconds: 20);

  final _firstBytes = <({int ms, DateTime at})>[];
  final _timeouts = <DateTime>[];
  DateTime _retimedAt = DateTime(0);

  var _settings = const RipperDownloadSettings.slowLink();

  /// A piece's first byte came [ms] after it was asked for.
  void noteFirstByte(int ms) {
    if (ms < 0) return;
    _firstBytes.add((ms: ms, at: _now()));
    if (_firstBytes.length > _firstByteKept) _firstBytes.removeAt(0);
  }

  /// A piece timed out (no first byte in time, or none for a while midway).
  void noteTimeout() {
    _timeouts.add(_now());
    if (_timeouts.length > _firstByteKept) _timeouts.removeAt(0);
  }

  /// The slowest tenth of the first bytes, in milliseconds: of the last
  /// ten minutes' or of the last sixty requests', whichever is slower;
  /// null with too few of them.
  ///
  /// Quick to lengthen and slow to shorten: a link that has just slowed
  /// shows in its last requests at once, and one that was slow a few
  /// minutes ago will be again (an airliner's goes from one to the other
  /// by the minute).
  int? get firstByteP90 {
    final since = _now().subtract(_firstByteFor);
    final all = [
      for (final sample in _firstBytes)
        if (sample.at.isAfter(since)) sample.ms,
    ];
    if (all.length < _firstByteLeast) return null;
    int tenth(List<int> of) =>
        (of..sort())[((of.length - 1) * 0.9).round()];
    final last = all.length > _firstByteRecent
        ? all.sublist(all.length - _firstByteRecent)
        : List.of(all);
    return max(tenth(last), tenth(all));
  }

  /// Of the last two minutes' requests that either got a first byte or
  /// timed out, the share that timed out.
  double get timeoutShare {
    final since = _now().subtract(_timeoutFor);
    final timedOut = _timeouts.where((at) => at.isAfter(since)).length;
    final answered = _firstBytes.where((s) => s.at.isAfter(since)).length;
    return answered < 5 ? 0 : timedOut / (timedOut + answered);
  }

  static int _round(double ms) => (ms / 500).round() * 500;

  /// The timings for a slowest tenth of [p90] ms, each within its bounds;
  /// no lower than [floor] times the ones first set.
  ///
  /// The two timeouts only lengthen. One that is too long costs little: a
  /// piece that waits is asked of a second node long before (the hedge).
  /// One that is too short throws away what was waited for, and on a link
  /// that has just slowed it does so to every piece. On the phone's first
  /// record the link was quick, the timeout went to the 8 s it could then
  /// go to, the link slowed, and a first byte came after 7.6 s.
  static ({
    int firstByte,
    int stall,
    int hedge,
    int hedgeFloor,
    int raceGap,
    int piece,
  })
  _timings(int p90, double floor) {
    int within(double want, int base, int least, int most) =>
        _round(max(want, base * floor)).clamp(least, most);
    return (
      piece: pieceMsFor(p90),
      firstByte: within(
        4.0 * p90 + 2000,
        RipperDownloadSettings.slowFirstByteTimeoutMs,
        RipperDownloadSettings.slowFirstByteTimeoutMs,
        30000,
      ),
      stall: within(
        3.0 * p90 + 3000,
        RipperDownloadSettings.slowStallTimeoutMs,
        RipperDownloadSettings.slowStallTimeoutMs,
        25000,
      ),
      hedge: within(
        3.0 * p90,
        RipperDownloadSettings.slowHedgeDelayMs,
        3000,
        12000,
      ),
      hedgeFloor: within(
        1.5 * p90,
        RipperDownloadSettings.slowHedgeFloorMs,
        2000,
        6000,
      ),
      raceGap: within(
        1.25 * p90,
        RipperDownloadSettings.slowRaceGapMs,
        1500,
        6000,
      ),
    );
  }

  /// How long a piece after a start's is to keep its connection
  /// (RipperDownloadSettings.pieceMs), for a slowest tenth of [p90] ms:
  /// twice that, within four to ten seconds.
  ///
  /// What it weighs. Every piece is a request, and a request waits for its
  /// first byte and then comes in slowly at first, faster by the round trip
  /// (a connection's start, which each request on this link begins anew):
  /// the longer the piece, the less of its time is that. A flight's record
  /// had pieces of 90 KiB take 3.4 s, 1.4 of them the wait, four
  /// connections of them bringing 0.9 Mbit/s; a single request of 1.5 MiB
  /// came at 4.8 once it had begun. Against that: a piece is handed to the player
  /// whole, so this is also how long the player may get nothing while it
  /// waits on the download; and a link that slows to a tenth while a piece
  /// is on its way has that piece run into the minute a request may take.
  ///
  /// At the flight's 3.6 to 4.1 s this is 7 to 8 s, the wait a fifth of it.
  static int pieceMsFor(int p90) => _round(2.0 * p90).clamp(4000, 10000);

  /// The settings in force: the same object until something changes.
  RipperDownloadSettings get settings {
    final now = _now();
    if (now.difference(_retimedAt) >= _retimeEvery) {
      _retimedAt = now;
      _retime();
    }
    if (_settings.concurrency != _concurrency) {
      _settings = _settings.withConcurrency(_concurrency);
    }
    return _settings;
  }

  void _retime() {
    final p90 = firstByteP90;
    if (p90 == null) return;
    final share = timeoutShare;
    final floor = share > 0.4
        ? 1.5
        : share > 0.15
        ? 1.0
        : 0.0;
    final t = _timings(p90, floor);
    final before = _settings;
    if (t.firstByte == before.firstByteTimeoutMs &&
        t.stall == before.stallTimeoutMs &&
        t.hedge == before.hedgeDelayMs &&
        t.hedgeFloor == before.hedgeFloorMs &&
        t.raceGap == before.raceGapMs &&
        t.piece == before.pieceMs) {
      return;
    }
    _settings = RipperDownloadSettings.slowLink(
      concurrency: _concurrency,
      firstByteTimeoutMs: t.firstByte,
      stallTimeoutMs: t.stall,
      hedgeDelayMs: t.hedge,
      pieceMs: t.piece,
      hedgeFloorMs: t.hedgeFloor,
      raceGapMs: t.raceGap,
    );
    onChange?.call(
      'time p90=$p90 to=${(share * 100).round()} '
      'fb=${t.firstByte} stall=${t.stall} hedge=${t.hedge}'
      '/${t.hedgeFloor} gap=${t.raceGap} piece=${t.piece}',
    );
  }

  // -------------------------------------------------------------------
  // 2. The download ahead.

  static const leastBufferSeconds = 600;
  static const mostBufferSeconds = 1200;

  /// Shorter than this is a slow moment, not the link gone.
  static const _outageLeast = Duration(seconds: 10);
  static const _outageFor = Duration(minutes: 60);

  final _outages = <({int seconds, DateTime at})>[];
  int _bufferSaid = leastBufferSeconds;

  /// Pieces were asked for and nothing came for [length], until now.
  void noteOutage(Duration length) {
    if (length < _outageLeast) return;
    _outages.add((seconds: length.inSeconds, at: _now()));
    if (_outages.length > 32) _outages.removeAt(0);
    final seconds = bufferSeconds;
    if (seconds != _bufferSaid) {
      _bufferSaid = seconds;
      onChange?.call('buffer out=${length.inSeconds} secs=$seconds');
    }
  }

  /// The longest the link was gone in the last hour, in seconds; 0 if it
  /// was not.
  int get longestOutageSeconds {
    final since = _now().subtract(_outageFor);
    var longest = 0;
    for (final outage in _outages) {
      if (outage.at.isAfter(since)) longest = max(longest, outage.seconds);
    }
    return longest;
  }

  /// How far ahead the player is to download: twice the last hour's
  /// longest outage and two minutes, to the minute, within ten to twenty.
  int get bufferSeconds => bufferSecondsFrom(leastBufferSeconds);

  /// The same from another [least]: a link of outages of seconds, and of
  /// megabytes that are paid for, has less ahead until a longer outage
  /// was seen.
  int bufferSecondsFrom(int least) {
    final longest = longestOutageSeconds;
    if (longest == 0) return least;
    final want = ((2 * longest + 120) / 60).ceil() * 60;
    return want.clamp(least, mostBufferSeconds);
  }

  // -------------------------------------------------------------------
  // 3. The connections.

  /// The counts tried, the one first set first, then in the order they
  /// are tried: a flight's record had 0.55 Mbit/s come in with 2
  /// connections, 0.93 with 4 and 1.15 with 6 (every ten seconds of
  /// download, over a hundred of each).
  static const counts = [4, 6, 2];

  /// That record is also why these are what they are. A measurement came
  /// every minute and a half of playback, in bursts seconds apart, and a
  /// count's ranged from 270 to 2370 kbit/s. With three needed of each
  /// count and twenty minutes kept, the first were forgotten before the
  /// last were in: the counts were tried in turn for the whole flight, a
  /// third of it on the slowest, and the medians of three seconds apart
  /// said nothing (2113, 1231 and 907 for 4, 2 and 6, all within fifteen
  /// seconds).
  static const _speedKept = 12;
  static const _speedFor = Duration(hours: 3);
  static const _speedLeast = 6;

  /// A count being tried is given this many measurements at a time.
  static const _turn = 2;

  /// A count replaces the one in use when its median is this much better.
  static const _better = 1.2;

  final _speeds = <int, List<({int kbps, DateTime at})>>{
    for (final count in counts) count: [],
  };
  int _concurrency = counts.first;

  /// The count settled on: the one first set, until another is measured to
  /// be better ([_pick]). [_concurrency] is this one, or one being tried.
  int _settled = counts.first;

  /// The measurements kept since the count was last changed, and whether
  /// the next one is still to be passed over (see [noteSpeed]).
  int _sinceChange = 0;
  bool _settling = false;

  /// The connections in use.
  int get concurrency => _concurrency;

  List<int> _recent(int count) {
    final since = _now().subtract(_speedFor);
    return [
      for (final sample in _speeds[count]!)
        if (sample.at.isAfter(since)) sample.kbps,
    ];
  }

  /// The median speed measured with [count] connections; null with too
  /// few measurements in the last three hours.
  int? medianWith(int count) {
    if (!_speeds.containsKey(count)) return null;
    final recent = _recent(count)..sort();
    if (recent.length < _speedLeast) return null;
    final mid = recent.length ~/ 2;
    return recent.length.isOdd
        ? recent[mid]
        : (recent[mid - 1] + recent[mid]) ~/ 2;
  }

  /// A speed of the video track measured while the player took all that
  /// came (BtrRangeProxy.onSpeed, sustained), with the connections in use.
  /// [mayExplore]: the player is not waiting on the download, so a count
  /// that may be worse can be tried. The count for what comes next is then
  /// [concurrency].
  ///
  /// The first measurement after the count changed is passed over: the
  /// pieces it was taken on were asked for with the count before.
  void noteSpeed(int kbps, {required bool mayExplore}) {
    if (kbps <= 0) return;
    final samples = _speeds[_concurrency];
    if (samples == null) return;
    if (_settling) {
      _settling = false;
    } else {
      samples.add((kbps: kbps, at: _now()));
      if (samples.length > _speedKept) samples.removeAt(0);
      _sinceChange++;
    }
    final next = _pick(mayExplore);
    if (next == _concurrency) return;
    final from = _concurrency;
    _concurrency = next;
    _sinceChange = 0;
    _settling = true;
    onChange?.call(
      'conn $from>$next ${[
        for (final count in counts) '$count=${medianWith(count) ?? '?'}',
      ].join(' ')}',
    );
  }

  int _pick(bool mayExplore) {
    if (mayExplore) {
      // A count that is being tried has its turn out: every change costs a
      // measurement ([noteSpeed]).
      if (_sinceChange < _turn && _recent(_concurrency).length < _speedLeast) {
        return _concurrency;
      }
      // The count measured least, of those not measured enough: in turns,
      // so that each is measured over the same minutes.
      int? least;
      var fewest = _speedLeast;
      for (final count in counts) {
        final have = _recent(count).length;
        if (have < fewest) {
          fewest = have;
          least = count;
        }
      }
      if (least != null) return least;
    }
    // The best of those measured takes the place of the one settled on, if
    // it is better enough, or that one is not measured any more. Then back
    // to the one settled on: a count that was only being tried is not
    // stayed with for having been tried last (which left the flight on 2,
    // its slowest, whenever nothing stood out).
    int? best;
    var bestSpeed = 0;
    for (final count in counts) {
      final speed = medianWith(count);
      if (speed != null && speed > bestSpeed) {
        bestSpeed = speed;
        best = count;
      }
    }
    if (best != null) {
      final settled = medianWith(_settled);
      if (settled == null || bestSpeed >= settled * _better) _settled = best;
    }
    return _settled;
  }

  // -------------------------------------------------------------------

  /// The figures in force, for the viewer to read.
  String describe() {
    final s = settings;
    final p90 = firstByteP90;
    return [
      '首字节九成 ${p90 == null ? '还不知道' : '$p90 毫秒'}'
          '（超时占 ${(timeoutShare * 100).round()}%）',
      '首字节超时 ${s.firstByteTimeoutMs / 1000} 秒，'
          '中途无数据 ${s.stallTimeoutMs / 1000} 秒，'
          '要第二份 ${s.hedgeFloorMs / 1000} 到 ${s.hedgeDelayMs / 1000} 秒，'
          '起播换节点 ${s.raceGapMs / 1000} 秒，'
          '一片下 ${s.pieceMs / 1000} 秒',
      // With how many measurements each: a count without a speed is one
      // with fewer than six, and whether any come in shows here.
      '连接数 $_concurrency（${[
        for (final count in counts)
          '$count 条 ${medianWith(count) ?? '?'}'
              '〔${_recent(count).length} 个〕',
      ].join('，')} kbit/s）',
      '提前缓冲 ${bufferSeconds ~/ 60} 分钟'
          '（一小时内最长断网 $longestOutageSeconds 秒）',
    ].join('\n');
  }
}
