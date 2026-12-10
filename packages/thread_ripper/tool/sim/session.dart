// ignore_for_file: cascade_invocations, use_is_even_rather_than_modulo, curly_braces_in_flow_control_structures
// One viewing session against a synthetic link (link.dart), driving the
// app's own rule classes: RipperQualityWatch (quality while a video plays),
// RipperPace (how far ahead, how long to gather after a stall),
// RipperSpeedMemory (the quality a video starts on) and RipperSpeedMeter
// (how speed samples arise). Around them, the parts of the app the
// simulator has to stand in for, kept to what the app does (file and line
// numbers as of 2026-12-10):
// - mpv's cache: reads while what it holds is under the target, stops at
//   the target in seconds or at the byte cap (cache-secs, demuxer-max-bytes:
//   bitrate x target x 1.25, at most 96 MiB; Pref.initBuffer) and reads
//   again once 30 s under the target (demuxer-hysteresis-secs).
//   The target follows RipperPace.ahead in 30-s steps, looked at every 10 s
//   (PlPlayerController._aheadNow / _setPace).
// - the proxy: windows of 256 KiB at a request's start, then about four
//   seconds of the link each (a piece of 4 s per connection, 4 connections),
//   at most twice the one before and at most 4 MiB (slowWindowBytes);
//   one window ahead while mpv does not read.
// - samples: a window mpv waited on goes to RipperSpeedMeter.window (slow
//   link: 1 MiB, 90 s gap); one that had arrived before mpv took it gives a
//   burst sample (RipperSpeedMeter.burst, 256 KiB least) and resets the run;
//   so does the window mpv was taking when it stopped reading (heldBack).
// - the watch is told every sample except during a change and in a video's
//   last 30 s (VideoDetailController.onRipperSpeed).
// - the backstop (PlPlayerController._watchFlightPicture): every second
//   playback waits adds a second, every second it plays takes a quarter
//   off; a second in which no byte has arrived for 5 s is not counted (the
//   link is gone); at [Config.backstopWait] (+10 s before the video first
//   played since it was opened) the quality is lowered: to the best below
//   that a sustained speed of the last 30 s carries with headroom 2, else
//   one step (FlightMode.lowerFrom), straight to the lowest when the last
//   such lowering was within 3 min (VideoDetailController.flightLower).
// - a change of quality: one second of frozen picture, everything ahead
//   thrown away, the video opened again at the playhead (RipperPace and the
//   backstop start over, as at any open).
// - a stream breaks when mpv reads and no byte has arrived for 180 s (the
//   slow-link piece retry window); it is opened again at once.
// Playback starts, and goes on after a stall, once [Config.startNeed]
// seconds / RipperPace.pauseWait seconds are buffered (cache-pause-wait).

import 'dart:math';
import 'dart:typed_data';

import 'package:thread_ripper/btr/speed_meter.dart';
import 'package:thread_ripper/link_speed.dart';
import 'package:thread_ripper/pace.dart';
import 'package:thread_ripper/quality_watch.dart';
import 'package:thread_ripper/speed_memory.dart';

import 'link.dart';

const kib = 1024;
const mib = 1024 * 1024;

/// Picture bitrates, best first (the quality set is 1080P), and the sound.
const ladder = <({int quality, int bandwidth})>[
  (quality: 80, bandwidth: 3000000),
  (quality: 64, bandwidth: 1800000),
  (quality: 32, bandwidth: 900000),
  (quality: 16, bandwidth: 400000),
];
const audioBps = 64000;
const qualityName = {80: '1080P', 64: '720P', 32: '480P', 16: '360P'};

class Config {
  const Config({
    this.headroom = 1.5,
    this.downAt = 1.2,
    this.upHold = 20,
    this.minGap = 60,
    this.upRest = 600,
    this.least = 120,
    this.growth = 1.0,
    this.most = 600,
    this.waitBase = 4.0,
    this.waitStep = 2.0,
    this.waitMost = 10.0,
    this.backstopWait = 10,
    this.reuse = false,
    this.startNeed = 1.0,
    this.byteCapMiB = 96,
    this.breakAfter = 180,
    this.cacheMiB = 64,
    this.cacheKeep = 300,
    this.downAhead = double.infinity,
    this.linkRule = false,
  });

  /// The long profile's quality rule (弱网模式 set by hand or on a
  /// satellite link) instead of RipperQualityWatch: RipperLinkSpeed with
  /// headroom 2 picks the start and the raises (20 s buffered, a minute
  /// left, 3 min since the last change); only the backstop lowers.
  final bool linkRule;

  /// Simulator-only, not in the app: a sustained speed that would lower
  /// the quality is not passed to the watch while more than this many
  /// seconds are buffered ahead (infinity: today's rules).
  final double downAhead;

  // RipperQualityWatch.
  final double headroom;
  final double downAt;
  final double upHold; // s
  final double minGap; // s
  final double upRest; // s

  // RipperPace and the cache target.
  final int least; // s
  final double growth;
  final int most; // s
  final double waitBase;
  final double waitStep;
  final double waitMost;

  // The backstop.
  final double backstopWait;

  /// The proxy's byte cache (quality goes back, a broken stream reopened).
  final bool reuse;

  // Fixed parts of the model.
  final double startNeed;
  final int byteCapMiB;
  final double breakAfter;
  final int cacheMiB;
  final double cacheKeep;

  static const names = [
    'headroom',
    'downAt',
    'upHold',
    'minGap',
    'upRest',
    'least',
    'growth',
    'most',
    'waitBase',
    'waitStep',
    'waitMost',
    'backstopWait',
    'downAhead',
  ];

  num get(String name) => switch (name) {
    'headroom' => headroom,
    'downAt' => downAt,
    'upHold' => upHold,
    'minGap' => minGap,
    'upRest' => upRest,
    'least' => least,
    'growth' => growth,
    'most' => most,
    'waitBase' => waitBase,
    'waitStep' => waitStep,
    'waitMost' => waitMost,
    'backstopWait' => backstopWait,
    'downAhead' => downAhead,
    _ => throw ArgumentError(name),
  };

  Config set(String name, num v) => copy(
    headroom: name == 'headroom' ? v.toDouble() : null,
    downAt: name == 'downAt' ? v.toDouble() : null,
    upHold: name == 'upHold' ? v.toDouble() : null,
    minGap: name == 'minGap' ? v.toDouble() : null,
    upRest: name == 'upRest' ? v.toDouble() : null,
    least: name == 'least' ? v.toInt() : null,
    growth: name == 'growth' ? v.toDouble() : null,
    most: name == 'most' ? v.toInt() : null,
    waitBase: name == 'waitBase' ? v.toDouble() : null,
    waitStep: name == 'waitStep' ? v.toDouble() : null,
    waitMost: name == 'waitMost' ? v.toDouble() : null,
    backstopWait: name == 'backstopWait' ? v.toDouble() : null,
    downAhead: name == 'downAhead' ? v.toDouble() : null,
  );

  Config copy({
    double? headroom,
    double? downAt,
    double? upHold,
    double? minGap,
    double? upRest,
    int? least,
    double? growth,
    int? most,
    double? waitBase,
    double? waitStep,
    double? waitMost,
    double? backstopWait,
    bool? reuse,
    double? breakAfter,
    double? downAhead,
    bool? linkRule,
  }) => Config(
    headroom: headroom ?? this.headroom,
    downAt: downAt ?? this.downAt,
    upHold: upHold ?? this.upHold,
    minGap: minGap ?? this.minGap,
    upRest: upRest ?? this.upRest,
    least: least ?? this.least,
    growth: growth ?? this.growth,
    most: most ?? this.most,
    waitBase: waitBase ?? this.waitBase,
    waitStep: waitStep ?? this.waitStep,
    waitMost: waitMost ?? this.waitMost,
    backstopWait: backstopWait ?? this.backstopWait,
    reuse: reuse ?? this.reuse,
    startNeed: startNeed,
    byteCapMiB: byteCapMiB,
    breakAfter: breakAfter ?? this.breakAfter,
    cacheMiB: cacheMiB,
    cacheKeep: cacheKeep,
    downAhead: downAhead ?? this.downAhead,
    linkRule: linkRule ?? this.linkRule,
  );

  @override
  String toString() {
    const base = Config();
    final parts = [
      for (final n in names)
        if (get(n) != base.get(n)) '$n=${_fmt(get(n))}',
      if (reuse) 'reuse',
      if (linkRule) 'linkRule',
      if (breakAfter != base.breakAfter) 'breakAfter=${_fmt(breakAfter)}',
    ];
    return parts.isEmpty ? 'today' : parts.join(' ');
  }
}

String _fmt(num v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();

/// What one session did.
class Metrics {
  double wall = 0;
  double played = 0;
  double waiting = 0; // starts, reopens, stalls, frozen changes
  double startWait = 0; // of those: a new video's start
  int stalls = 0; // playback ran dry mid-video
  int changes = 0; // quality changes mid-video
  int downs = 0;
  int ups = 0;
  int backstops = 0;
  int breaks = 0;
  int videos = 0;
  double sumDq = 0; // sum of |log step| over changes
  double utilSum = 0; // sum over played seconds of log(bitrate / lowest)
  double dlBytes = 0;
  double playedBytes = 0;
  double leftover = 0;
  final timeAt = <int, double>{};

  double get util => played > 0 ? utilSum / played : 0;
  double get stallShare => waiting / wall;
  double get perHour => 3600 / wall;
  double get waste => playedBytes > 0 ? (dlBytes - leftover) / playedBytes : 0;

  /// Pensieve's QoE_log per 4-s chunk of media played (Mao et al.,
  /// SIGCOMM 2017, after Yin et al. 2015): mean log-utility, minus 2.66 for
  /// every second of waiting per chunk, minus the log step of every change
  /// per chunk.
  double get score => played <= 0
      ? -100
      : util - 2.66 * 4 * waiting / played - 4 * sumDq / played;

  /// A stall-averse variant: twice the rebuffer weight, and a change
  /// costs a whole unit on top of its step.
  double get scoreStrict => played <= 0
      ? -100
      : util - 5.32 * 4 * waiting / played - 4 * (sumDq + changes) / played;
}

double _u(int quality) =>
    log(ladder.firstWhere((s) => s.quality == quality).bandwidth / 400000);

int _bps(int quality) =>
    ladder.firstWhere((s) => s.quality == quality).bandwidth + audioBps;

enum _Mode { opening, playing, stalled, frozen }

/// The byte cache of the proxy (reuse): per quality, the media seconds
/// [from, to) downloaded beyond the playhead when the quality was left.
class _Kept {
  _Kept(this.from, this.to, this.at);
  double from;
  double to;
  double at;
}

/// One session of [minutes] of watching, videos of [lengths] (seconds)
/// back to back, on [rate] (bit/s per tick).
Metrics simulate(
  Config c,
  Float64List rate,
  List<double> lengths, {
  double minutes = 60,
  List<String>? log,
  bool verbose = false,
  double openDelay = 0,
}) {
  final m = Metrics();
  final end = minutes * 60;
  final epoch = DateTime.utc(2026, 1, 1);
  var t = 0.0;
  DateTime now() => epoch.add(Duration(microseconds: (t * 1e6).round()));

  final memory = RipperSpeedMemory();
  // The long profile (FlightMode): its link account, the quality that
  // played last and when, and the last change of the video playing.
  final link = RipperLinkSpeed(headroom: 2, rest: Duration.zero);
  final offeredTotal = [
    for (final s in ladder)
      (quality: s.quality, bandwidth: s.bandwidth + audioBps),
  ];
  int? heldQ;
  var heldAt = -1e9;
  double? changedAt;
  var quietUntil = 0.0;
  RipperQualityWatch? watch;
  late RipperPace pace;

  // The video.
  var vi = 0;
  var length = 0.0;
  var q = ladder.first.quality;
  var pos = 0.0; // playhead, media s
  var buf = 0.0; // buffered to, media s (at q)
  var mode = _Mode.opening;
  var modeLeft = 0.0; // frozen time left
  var newVideo = true; // the opening is a video's start
  var resumeNeed = 0.0;

  // mpv's cache.
  var target = c.least;
  var reading = true;

  // The proxy.
  final meter = RipperSpeedMeter(minBytes: 1 * mib, maxGapMs: 90000);
  var winSize = 0.0;
  var winGot = 0.0;
  var winHeld = false; // mpv stopped reading during it
  var windowsInRequest = 0;
  var aheadSize = 0.0; // the window downloaded ahead while mpv does not read
  var aheadGot = 0.0;
  var aheadStart = 0.0;
  var aheadDone = -1.0;
  var heldBytes = 0.0; // of the window mpv stopped on, not yet handed over
  var resumed = false;
  var lastByte = 0.0;
  var rateEst = 1e6; // bit/s, the proxy's sense of the link

  // The backstop.
  var waited = 0.0;
  var asked = false;
  var started = false;
  double? backstopLoweredAt;
  ({int kbps, double at})? lastSustained;

  final kept = <int, _Kept>{};

  void say(String s) => log?.add('${t.toStringAsFixed(1)} $s');

  double keptBytes() {
    var sum = 0.0;
    for (final e in kept.entries) {
      final from = max(e.value.from, pos);
      if (e.value.to > from) sum += (e.value.to - from) * _bps(e.key) / 8;
    }
    return sum;
  }

  void trimKept() {
    kept.removeWhere((_, k) => t - k.at > c.cacheKeep || k.to <= pos);
    var over = keptBytes() - c.cacheMiB * mib;
    if (over <= 0) return;
    // The part nearest the playhead goes first, across qualities.
    while (over > 1) {
      int? nearest;
      for (final e in kept.entries) {
        if (nearest == null || e.value.from < kept[nearest]!.from) {
          nearest = e.key;
        }
      }
      final k = kept[nearest]!;
      k.from = max(k.from, pos);
      final bytesPerSec = _bps(nearest!) / 8;
      final have = (k.to - k.from) * bytesPerSec;
      if (have <= over) {
        kept.remove(nearest);
        over -= have;
      } else {
        k.from += over / bytesPerSec;
        over = 0;
      }
    }
  }

  int windowBytes() {
    // ~4 s of the link, 512 KiB .. 4 MiB, at most twice the one before.
    final want = (rateEst * 4 / 8).clamp(512.0 * kib, 4.0 * mib);
    // (A window cut short by the file's end does not shrink the next.)
    return max(256.0 * kib, min(want, 2 * winSize)).round();
  }

  void nextWindow() {
    winSize = windowBytes().toDouble();
    winGot = 0;
    winHeld = false;
  }

  void newRequest() {
    heldBytes = 0;
    resumed = false;
    winSize = 256.0 * kib;
    winGot = 0;
    winHeld = false;
    windowsInRequest = 0;
    aheadSize = 0;
    aheadGot = 0;
    aheadDone = -1;
    meter.reset();
  }

  void targetNow() {
    final ahead = pace.ahead(least: c.least, most: c.most);
    target = c.least + (ahead - c.least) ~/ 30 * 30;
  }

  double byteCap() =>
      min(_bps(q) / 8 * target * 1.25, c.byteCapMiB * mib.toDouble());

  /// Opens the video playing at [quality] at the playhead: a start, a
  /// change or a reopening after a break ([keep]: what is ahead stays).
  void open(int quality, {bool keep = false}) {
    q = quality;
    if (!keep) buf = pos;
    if (c.reuse && !keep) {
      final k = kept.remove(q);
      if (k != null && k.from <= pos + 0.5 && k.to > pos) buf = k.to;
      if (k != null && k.from > pos + 0.5) kept[q] = k; // reached later
    }
    mode = _Mode.opening;
    started = false;
    waited = 0;
    asked = false;
    pace.changed();
    target = c.least;
    reading = true;
    newRequest();
    quietUntil = t + openDelay;
  }

  void throwAhead() {
    // What mpv held, and the proxy's windows, are lost.
    if (c.reuse && buf > pos) {
      kept[q] = _Kept(pos, buf, t);
      trimKept();
    }
  }

  void change(int to, {required String why}) {
    if (to == q) return;
    m.changes++;
    if (to < q) {
      m.downs++;
    } else {
      m.ups++;
    }
    m.sumDq += (_u(to) - _u(q)).abs();
    changedAt = t;
    say(
      '$why ${qualityName[q]} -> ${qualityName[to]} pos ${pos.toStringAsFixed(0)} '
      'ahead ${(buf - pos).toStringAsFixed(0)}',
    );
    throwAhead();
    open(to);
    // One second of frozen picture before the reopened video plays.
    mode = _Mode.frozen;
    modeLeft = 1.0;
  }

  void startVideo() {
    length = lengths[vi % lengths.length];
    vi++;
    m.videos++;
    pos = 0;
    buf = 0;
    kept.clear();
    newVideo = true;
    // FlightMode: what was lowered and changed is of the video before.
    backstopLoweredAt = null;
    changedAt = null;
    final pick = c.linkRule
        ? link.pick(
            offeredTotal,
            held: t - heldAt < 600 ? heldQ : null,
            now: now(),
          )
        : RipperSpeedMemory.pick(ladder, memory.known(now: now()));
    pace = RipperPace(
      now: now,
      growth: c.growth,
      leastWait: c.waitBase,
      waitStep: c.waitStep,
      mostWait: max(c.waitBase, c.waitMost),
    );
    watch = c.linkRule
        ? null
        : RipperQualityWatch(
            offered: ladder,
            current: pick,
            downAt: c.downAt,
            upHold: Duration(milliseconds: (c.upHold * 1000).round()),
            minGap: Duration(milliseconds: (c.minGap * 1000).round()),
            upRest: Duration(milliseconds: (c.upRest * 1000).round()),
            headroom: c.headroom,
          );
    say(
      'video ${m.videos} ${(length / 60).round()} min at ${qualityName[pick]}',
    );
    open(pick);
  }

  void sample(int kbps, {required bool sustained}) {
    if (verbose) say('sample ${sustained ? 'sus' : 'burst'} $kbps');
    memory.note(kbps, sustained: sustained, now: now());
    if (sustained) lastSustained = (kbps: kbps, at: t);
    if (c.linkRule) {
      link.note(kbps, now: now());
      // VideoDetailController.onFlightSpeed: raises only.
      if (mode != _Mode.playing ||
          length - pos < 60 ||
          buf - pos < 20 ||
          (changedAt != null && t - changedAt! < 180)) {
        return;
      }
      final to = link.pick(offeredTotal, now: now());
      if (to > q) change(to, why: 'link raise ($kbps)');
      return;
    }
    final w = watch;
    if (w == null || mode == _Mode.frozen || length - pos < 30) return;
    if (sustained &&
        buf - pos > c.downAhead &&
        kbps * 1000 <
            ladder.firstWhere((s) => s.quality == q).bandwidth * c.downAt) {
      return;
    }
    final to = w.speed(kbps, sustained: sustained, now: now());
    if (to != null) {
      change(to, why: sustained ? 'watch(sus $kbps)' : 'watch(burst $kbps)');
    }
  }

  /// A window handed over whole to mpv.
  void windowDone(double size, {required bool waited}) {
    final kbps = meter.window(
      size.round(),
      waited: waited,
      now: (t * 1000).round(),
    );
    if (kbps != null) sample(kbps, sustained: true);
  }

  startVideo();
  var nextSecond = 1.0;
  var nextPace = 10.0;
  final ticks = (end / tick).round();
  for (var i = 0; i < ticks; i++) {
    t = i * tick;
    final cap = rate[i];
    final bytesNow = cap * tick / 8;
    if (cap > 0) lastByte = t;
    rateEst = rateEst * 0.98 + cap * 0.02;
    final bps = _bps(q);

    // The download (not during the second a change takes).
    if (mode != _Mode.frozen && buf < length && t >= quietUntil) {
      final changes = m.changes;
      bool changed() => m.changes != changes;
      if (reading && resumed) {
        resumed = false;
        // mpv takes what the proxy held: the rest of the window it was on
        // (held back), and the window downloaded ahead.
        buf = min(length, buf + heldBytes * 8 / bps);
        heldBytes = 0;
        if (winGot >= winSize - 0.5) {
          windowDone(winSize, waited: false);
          windowsInRequest++;
          if (!changed() && aheadSize > 0) {
            buf = min(length, buf + aheadGot * 8 / bps);
            if (aheadDone >= 0) {
              // Arrived before mpv took it: only its own speed is known.
              final kbps = RipperSpeedMeter.burst(
                aheadSize.round(),
                ((aheadDone - aheadStart) * 1000).round(),
                least: 256 * kib,
              );
              windowDone(aheadSize, waited: false);
              windowsInRequest++;
              if (kbps != null && !changed()) sample(kbps, sustained: false);
              if (!changed()) nextWindow();
            } else {
              // Taken before it had all arrived: mpv waits on it.
              winSize = aheadSize;
              winGot = aheadGot;
              winHeld = false;
            }
          } else if (!changed()) {
            nextWindow();
          }
        }
        aheadSize = 0;
        aheadGot = 0;
        aheadDone = -1;
      }
      if (changed()) {
        // A change was made: nothing more this tick.
      } else if (reading) {
        var left = bytesNow;
        while (left > 0 && buf < length) {
          final take = min(
            min(left, winSize - winGot),
            (length - buf) * bps / 8,
          );
          winGot += take;
          left -= take;
          buf = min(length, buf + take * 8 / bps);
          if (length - buf < 1e-6) buf = length;
          m.dlBytes += take;
          // The proxy has the rest of a stretch it kept (reuse).
          final k = kept[q];
          if (k != null && k.from <= buf + 0.5) {
            kept.remove(q);
            if (k.to > buf && t - k.at <= c.cacheKeep) buf = min(length, k.to);
          }
          if (winGot >= winSize - 0.5 || buf >= length) {
            // The last window of a file is as long as what was left of it.
            windowDone(winGot, waited: windowsInRequest > 0 && !winHeld);
            if (changed()) break;
            windowsInRequest++;
            nextWindow();
          }
        }
        // A break: nothing for breakAfter while mpv reads.
        if (!changed() && t - lastByte >= c.breakAfter) {
          m.breaks++;
          say('break');
          if (c.reuse) {
            // The proxy keeps what it had (64 MiB at most).
            kept[q] = _Kept(pos, buf, t);
            trimKept();
            final k = kept.remove(q);
            buf = k != null && k.from <= pos + 0.5 ? k.to : pos;
            open(q, keep: true);
          } else {
            open(q);
          }
          lastByte = t;
        }
        // Full: mpv stops reading.
        if (!changed() &&
            buf < length &&
            (buf - pos >= target || (buf - pos) * bps / 8 >= byteCap())) {
          reading = false;
          winHeld = true;
          heldBytes = 0;
          aheadSize = 0;
          aheadGot = 0;
          aheadDone = -1;
        }
      } else {
        // The proxy finishes the window it was on and downloads one more.
        var left = bytesNow;
        if (winGot < winSize) {
          final take = min(
            min(left, winSize - winGot),
            max(0.0, (length - buf) * bps / 8 - heldBytes),
          );
          winGot += take;
          heldBytes += take;
          left -= take;
          m.dlBytes += take;
          if (take <= 0) winGot = winSize; // the file ended
        }
        if (left > 0 && winGot >= winSize - 0.5 && aheadDone < 0) {
          if (aheadSize == 0) {
            aheadSize = min(
              windowBytes().toDouble(),
              max(0.0, (length - buf) * bps / 8 - heldBytes),
            );
            aheadStart = t;
          }
          if (aheadSize > 0) {
            final take = min(left, aheadSize - aheadGot);
            aheadGot += take;
            m.dlBytes += take;
            if (aheadGot >= aheadSize - 0.5) aheadDone = t;
          }
        }
        if (buf - pos < target - 30) {
          reading = true;
          resumed = true;
        }
      }
    }

    // Playback.
    switch (mode) {
      case _Mode.frozen:
        m.waiting += tick;
        modeLeft -= tick;
        if (modeLeft <= 0) mode = _Mode.opening;
      case _Mode.opening:
        m.waiting += tick;
        if (newVideo) m.startWait += tick;
        if (buf - pos >= c.startNeed || buf >= length) {
          mode = _Mode.playing;
          if (newVideo) say('playing');
          newVideo = false;
        }
      case _Mode.stalled:
        m.waiting += tick;
        if (buf - pos >= resumeNeed || buf >= length) mode = _Mode.playing;
      case _Mode.playing:
        final step = min(tick, buf - pos);
        pos += step;
        m.played += step;
        m.utilSum += step * _u(q);
        m.playedBytes += step * bps / 8;
        m.timeAt[q] = (m.timeAt[q] ?? 0) + step;
        heldQ = q;
        heldAt = t;
        if (pos >= length - 1e-6) {
          // The end: the next video.
          startVideo();
          break;
        }
        if (step < tick - 1e-9) {
          m.waiting += tick - step;
          mode = _Mode.stalled;
          m.stalls++;
          pace.stalled();
          resumeNeed = pace.pauseWait;
        }
    }

    // Once a second: the backstop, and RipperPace's played seconds.
    if (t + tick >= nextSecond) {
      nextSecond += 1;
      if (mode == _Mode.playing) pace.played();
      final waiting = mode == _Mode.opening || mode == _Mode.stalled;
      if (mode == _Mode.playing) started = true;
      final grace = started ? 0 : 10;
      final gone = waiting && t - lastByte >= 5;
      if (!gone && mode != _Mode.frozen) {
        waited = waiting ? waited + 1 : max(0.0, waited - 0.25);
        if (waited >= c.backstopWait + grace && !asked) {
          asked = true;
          final at = ladder.indexWhere((s) => s.quality == q);
          if (at < ladder.length - 1) {
            final again =
                backstopLoweredAt != null && t - backstopLoweredAt! < 180;
            int to;
            final s = lastSustained;
            if (again) {
              to = ladder.last.quality;
            } else if (s != null && t - s.at < 30) {
              to = ladder.last.quality;
              for (final st in ladder.skip(at + 1)) {
                if ((st.bandwidth + (c.linkRule ? audioBps : 0)) * 2 <=
                    s.kbps * 1000) {
                  to = st.quality;
                  break;
                }
              }
            } else {
              to = ladder[at + 1].quality;
            }
            m.backstops++;
            backstopLoweredAt = t;
            watch?.lowered(to, now());
            if (c.linkRule) link.failed(now: now());
            change(to, why: 'backstop(waited ${waited.round()})');
          }
        }
      }
    }
    if (t >= nextPace) {
      nextPace += 10;
      if (mode != _Mode.frozen) targetNow();
    }
  }
  m.wall = end;
  // What was downloaded for the video playing when the session ended and
  // not played: not counted as waste (the viewer stopped, the rules did
  // not throw it away).
  m.leftover = max(0.0, buf - pos) * _bps(q) / 8 + heldBytes + aheadGot;
  return m;
}

/// Videos for a session: 3, 10 and 30 minutes in a random order, repeated.
List<double> videoLengths(int seed) {
  final r = Random(seed * 31 + 5);
  return [
    for (var i = 0; i < 40; i++) [180.0, 600.0, 1800.0][r.nextInt(3)],
  ];
}
