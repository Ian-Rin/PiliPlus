// ignore_for_file: cascade_invocations, use_is_even_rather_than_modulo, curly_braces_in_flow_control_structures
// A synthetic mobile link for the playback simulator: the download capacity
// in bit/s for every tick of [tick] seconds.
//
// Built from published high-speed-rail measurements (see RESULTS.md for the
// sources and which parts are assumptions):
// - throughput: a log-normal level made of a slow drift (Ornstein-Uhlenbeck,
//   [Scenario.tauTrend]), a per-cell level drawn anew at every handover, and
//   a fast term redrawn every 0.2 s ([Scenario.sFast], sized so that about a
//   quarter of 0.2 s intervals differ from the second before by 2x or more);
// - successful handovers: a short gap ([Scenario.hoGap]) every
//   [Scenario.hoEvery] seconds (+-30 %);
// - failed handovers (radio-link failure / NAS recovery): Poisson, the radio
//   gone for a log-normal time around the measured mean (clipped to 1..10 s),
//   plus 0..3 s more for the download (TCP stuck until the app opens a
//   second connection);
// - tunnels (assumption, no measurement found): Poisson, 30..180 s each,
//   plus 0..3 s.

import 'dart:math';
import 'dart:typed_data';

/// The simulator's time step, seconds.
const tick = 0.1;

class Scenario {
  const Scenario({
    required this.name,
    required this.what,
    required this.medianMbps,
    this.sTrend = 0,
    this.tauTrend = 60,
    this.sCell = 0,
    this.sFast = 0,
    this.hoEvery = 0,
    this.hoGap = 0.16,
    this.failPerSec = 0,
    this.rlfShare = 0.5,
    this.rlfMean = 2.0,
    this.nasMean = 4.0,
    this.tunnelsPerHour = 0,
    this.tunnelMin = 30,
    this.tunnelMax = 180,
    this.outagesPerHour = 0,
    this.outageMin = 2,
    this.outageMax = 8,
    this.mu = 0,
    this.openDelay = 0,
  });

  /// Seconds from an open (a start, a change, a reopening) to its first
  /// byte: the requests the player makes in a row before data flows.
  final double openDelay;

  final String name;
  final String what;

  /// Target median of 1-s average throughput (Mbit/s), for the record.
  final double medianMbps;

  /// Log-space location, set by calibration so that the median of 1-s
  /// averages (outages included) is [medianMbps].
  final double mu;

  final double sTrend;
  final double tauTrend;
  final double sCell;
  final double sFast;

  /// Mean seconds between successful handovers (0: none), and the gap each
  /// makes.
  final double hoEvery;
  final double hoGap;

  /// Failed handovers per second; the share that are radio-link failures
  /// (the rest NAS recoveries) and the mean radio outage of each kind.
  final double failPerSec;
  final double rlfShare;
  final double rlfMean;
  final double nasMean;

  final double tunnelsPerHour;
  final double tunnelMin;
  final double tunnelMax;

  /// Other outages (scenario D): Poisson, uniform in [outageMin, outageMax].
  final double outagesPerHour;
  final double outageMin;
  final double outageMax;

  Scenario withMu(double mu) => Scenario(
    name: name,
    what: what,
    medianMbps: medianMbps,
    sTrend: sTrend,
    tauTrend: tauTrend,
    sCell: sCell,
    sFast: sFast,
    hoEvery: hoEvery,
    hoGap: hoGap,
    failPerSec: failPerSec,
    rlfShare: rlfShare,
    rlfMean: rlfMean,
    nasMean: nasMean,
    tunnelsPerHour: tunnelsPerHour,
    tunnelMin: tunnelMin,
    tunnelMax: tunnelMax,
    outagesPerHour: outagesPerHour,
    outageMin: outageMin,
    outageMax: outageMax,
    mu: mu,
    openDelay: openDelay,
  );
}

double _gauss(Random r) {
  final u1 = 1 - r.nextDouble();
  final u2 = r.nextDouble();
  return sqrt(-2 * log(u1)) * cos(2 * pi * u2);
}

double _exp(Random r, double rate) => -log(1 - r.nextDouble()) / rate;

/// Outage marks: a list of (start, end) seconds.
class Outages {
  final starts = <double>[];
  final ends = <double>[];
  int failed = 0;
  int tunnels = 0;
  int other = 0;
  int handovers = 0;
}

/// The capacity, bit/s, for every tick of [seconds], and its outages.
({Float64List rate, Outages outages}) makeLink(
  Scenario s,
  int seed,
  double seconds,
) {
  final n = (seconds / tick).ceil() + 1;
  final rate = Float64List(n);
  final r = Random(seed * 7919 + s.name.codeUnitAt(0));
  final out = Outages();

  // Outage events first (each its own stream of randomness from r).
  void mark(double from, double len) {
    out.starts.add(from);
    out.ends.add(from + len);
  }

  // Successful handovers: times, used for the per-cell level too.
  final hoTimes = <double>[];
  if (s.hoEvery > 0) {
    var t = r.nextDouble() * s.hoEvery;
    while (t < seconds) {
      hoTimes.add(t);
      mark(t, s.hoGap * (0.8 + 0.4 * r.nextDouble()));
      out.handovers++;
      t += s.hoEvery * (0.7 + 0.6 * r.nextDouble());
    }
  }
  if (s.failPerSec > 0) {
    var t = _exp(r, s.failPerSec);
    while (t < seconds) {
      final rlf = r.nextDouble() < s.rlfShare;
      final mean = rlf ? s.rlfMean : s.nasMean;
      // Log-normal around the mean (sigma 0.5), clipped to 1..10 s.
      final radio = (mean * exp(0.5 * _gauss(r) - 0.125)).clamp(1.0, 10.0);
      final tcp = 3 * r.nextDouble();
      mark(t, radio + tcp);
      hoTimes.add(t);
      out.failed++;
      t += _exp(r, s.failPerSec);
    }
  }
  if (s.tunnelsPerHour > 0) {
    var t = _exp(r, s.tunnelsPerHour / 3600);
    while (t < seconds) {
      final len =
          s.tunnelMin +
          (s.tunnelMax - s.tunnelMin) * r.nextDouble() +
          3 * r.nextDouble();
      mark(t, len);
      out.tunnels++;
      t += len + _exp(r, s.tunnelsPerHour / 3600);
    }
  }
  if (s.outagesPerHour > 0) {
    var t = _exp(r, s.outagesPerHour / 3600);
    while (t < seconds) {
      final len = s.outageMin + (s.outageMax - s.outageMin) * r.nextDouble();
      mark(t, len);
      out.other++;
      t += len + _exp(r, s.outagesPerHour / 3600);
    }
  }
  hoTimes.sort();

  // Throughput level.
  final a = exp(-tick / s.tauTrend);
  final b = sqrt(1 - a * a);
  var trend = s.sTrend * _gauss(r);
  var cell = s.sCell * _gauss(r);
  var fast = s.sFast * _gauss(r);
  var nextHo = 0;
  for (var i = 0; i < n; i++) {
    final t = i * tick;
    trend = a * trend + b * s.sTrend * _gauss(r);
    while (nextHo < hoTimes.length && hoTimes[nextHo] <= t) {
      cell = s.sCell * _gauss(r);
      nextHo++;
    }
    if (i % 2 == 0) fast = s.sFast * _gauss(r);
    rate[i] = min(80e6, exp(s.mu + trend + cell + fast));
  }
  // Outages: nothing arrives.
  for (var k = 0; k < out.starts.length; k++) {
    final from = (out.starts[k] / tick).floor();
    final to = min(n, (out.ends[k] / tick).ceil());
    for (var i = max(0, from); i < to; i++) {
      rate[i] = 0;
    }
  }
  return (rate: rate, outages: out);
}

/// Quartiles (Mbit/s) of 1-s averages over a long trace, outages included,
/// and the share of 0.2-s intervals whose rate is under half or over twice
/// the mean of the 1 s before (outside outages).
({double q1, double q2, double q3, double flip}) linkStats(Float64List rate) {
  final perSec = <double>[];
  final k = (1 / tick).round();
  for (var i = 0; i + k <= rate.length; i += k) {
    var sum = 0.0;
    for (var j = 0; j < k; j++) {
      sum += rate[i + j];
    }
    perSec.add(sum / k / 1e6);
  }
  perSec.sort();
  double q(double p) => perSec[(p * (perSec.length - 1)).round()];
  var flips = 0;
  var count = 0;
  for (var i = 12; i + 1 < rate.length; i += 2) {
    final cur = (rate[i] + rate[i + 1]) / 2;
    var prev = 0.0;
    for (var j = i - 10; j < i; j++) {
      prev += rate[j];
    }
    prev /= 10;
    if (cur <= 0 || prev <= 0) continue;
    count++;
    final ratio = cur / prev;
    if (ratio < 0.5 || ratio > 2) flips++;
  }
  return (q1: q(0.25), q2: q(0.5), q3: q(0.75), flip: flips / count);
}

/// The scenarios, before calibration of [Scenario.mu] (see [calibrated]).
const rawScenarios = [
  // A: 300 km/h. Carrier A of the roof-antenna dataset (Polycorn, NSDI 2023:
  // 2.56 / 6.48 / 12.42 Mbit/s); a phone in the car at 300 km/h saw 6.95
  // Mbit/s on average (Wang et al., MobiCom 2019, Table 3), close to it.
  // Handover every 13.7 s (0.16 s), failures 1.8 per 150 s (0.96 RLF of
  // 2.09 s, 0.84 NAS of 3.98 s).
  Scenario(
    name: 'A',
    what: 'train 300 km/h, roof-level throughput',
    medianMbps: 6.48,
    sTrend: 0.85,
    tauTrend: 60,
    sCell: 0.6,
    sFast: 0.5,
    hoEvery: 13.7,
    hoGap: 0.16,
    failPerSec: 1.8 / 150,
    rlfShare: 0.96 / 1.8,
    rlfMean: 2.09,
    nasMean: 3.98,
  ),
  // B: 350 km/h, a phone in the car: 2.22 Mbit/s on average outside
  // handovers (Table 3). Spread an assumption (smaller than A's). Handover
  // every 8.6 s (0.21 s), failures 3.49 per 150 s (2.00 RLF of 1.91 s, 1.49
  // NAS of 5.49 s).
  Scenario(
    name: 'B',
    what: 'train 350 km/h, phone-level throughput',
    medianMbps: 2.2,
    sTrend: 0.55,
    tauTrend: 60,
    sCell: 0.4,
    sFast: 0.5,
    hoEvery: 8.6,
    hoGap: 0.21,
    failPerSec: 3.49 / 150,
    rlfShare: 2.00 / 3.49,
    rlfMean: 1.91,
    nasMean: 5.49,
  ),
  // C: A plus tunnels (assumption: 3 an hour, 30..180 s).
  Scenario(
    name: 'C',
    what: 'A plus invented tunnels (3/h, 30-180 s)',
    medianMbps: 6.48,
    sTrend: 0.85,
    tauTrend: 60,
    sCell: 0.6,
    sFast: 0.5,
    hoEvery: 13.7,
    hoGap: 0.16,
    failPerSec: 1.8 / 150,
    rlfShare: 0.96 / 1.8,
    rlfMean: 2.09,
    nasMean: 3.98,
    tunnelsPerHour: 3,
  ),
  // D: a steady slow link with rare outages (assumption: 1.5 Mbit/s,
  // small drift, one 2..8 s outage per 10 min).
  Scenario(
    name: 'D',
    what: 'steady 1.5 Mbit/s, rare short outages',
    medianMbps: 1.5,
    sTrend: 0.1,
    tauTrend: 60,
    sFast: 0.15,
    outagesPerHour: 6,
  ),
  // E: a steady good link (control).
  Scenario(
    name: 'E',
    what: 'steady 20 Mbit/s (control)',
    medianMbps: 20,
    sTrend: 0.1,
    tauTrend: 60,
    sFast: 0.1,
  ),
];

final _calibrated = <String, Scenario>{};

/// An airliner's satellite Wi-Fi (Panasonic Ku-band, geostationary), from
/// docs/thread-ripper.md (2026-11-24 and 2026-11-29 entries): TCP downlink
/// 0.86-3.66 Mbit/s (2023 Xiamen Airlines 787 iperf3), a 1.5 MiB request at
/// 4.8 Mbit/s and 4 connections at 3.0 on the owner's flight; round trip
/// median 976 ms (heartbeats), first byte median 1.4 s / p90 3.6 s, start
/// median 7.8 s; 7 outages in a 7.6-h record, median 77 s, longest 2 min;
/// heartbeat failures 3 %. Assumptions: the median (2.0 Mbit/s for F, 0.9
/// for F2), the spread (a slow cabin-load drift and a moderate fast term),
/// long outages uniform 30-120 s at 0.92 an hour, short drops of 2-6 s ten
/// an hour (for the 3 % failed heartbeats), and 4 s from an open to its
/// first byte (about three requests in a row at 1.4 s each).
const airScenarios = [
  Scenario(
    name: 'F',
    what: 'airliner GEO satellite Wi-Fi, median 2.0 Mbit/s',
    medianMbps: 2.0,
    sTrend: 0.3,
    tauTrend: 300,
    sFast: 0.35,
    tunnelsPerHour: 7 / 7.6,
    tunnelMin: 30,
    tunnelMax: 120,
    outagesPerHour: 10,
    outageMin: 2,
    outageMax: 6,
    openDelay: 4,
  ),
  Scenario(
    name: 'F2',
    what: 'F at the low end, median 0.9 Mbit/s',
    medianMbps: 0.9,
    sTrend: 0.3,
    tauTrend: 300,
    sFast: 0.35,
    tunnelsPerHour: 7 / 7.6,
    tunnelMin: 30,
    tunnelMax: 120,
    outagesPerHour: 10,
    outageMin: 2,
    outageMax: 6,
    openDelay: 4,
  ),
];

List<Scenario> get airliner => [for (final s in airScenarios) calibrated(s)];

/// C is A with tunnels: it takes A's level, not one of its own.
Scenario _levelOf(Scenario s) =>
    s.name == 'C' ? rawScenarios.firstWhere((x) => x.name == 'A') : s;

/// [s] with [Scenario.mu] set so that the median of 1-s averages over
/// six hours of trace is its [Scenario.medianMbps] (bisection on mu).
Scenario calibrated(Scenario s) => _calibrated.putIfAbsent(s.name, () {
  if (_levelOf(s) != s) return s.withMu(calibrated(_levelOf(s)).mu);
  var lo = log(s.medianMbps * 1e6) - 3;
  var hi = log(s.medianMbps * 1e6) + 3;
  for (var i = 0; i < 30; i++) {
    final mid = (lo + hi) / 2;
    final perSec = <double>[];
    for (var seed = 0; seed < 4; seed++) {
      final link = makeLink(s.withMu(mid), 999001 + seed, 6 * 3600);
      final k = (1 / tick).round();
      for (var i = 0; i + k <= link.rate.length; i += k) {
        var sum = 0.0;
        for (var j = 0; j < k; j++) {
          sum += link.rate[i + j];
        }
        perSec.add(sum / k / 1e6);
      }
    }
    perSec.sort();
    if (perSec[perSec.length ~/ 2] < s.medianMbps) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return s.withMu((lo + hi) / 2);
});

List<Scenario> get scenarios => [for (final s in rawScenarios) calibrated(s)];

/// Other assumptions, to see whether a configuration's gain holds when the
/// parts of the link model that were guessed are guessed differently.
const altRawScenarios = [
  // A2: carrier B of the roof dataset (4.60 / 10.67 / 19.73 Mbit/s).
  Scenario(
    name: 'A2',
    what: 'A with carrier B roof throughput (median 10.67)',
    medianMbps: 10.67,
    sTrend: 0.8,
    tauTrend: 60,
    sCell: 0.55,
    sFast: 0.5,
    hoEvery: 13.7,
    hoGap: 0.16,
    failPerSec: 1.8 / 150,
    rlfShare: 0.96 / 1.8,
    rlfMean: 2.09,
    nasMean: 3.98,
  ),
  // A3: A with a drift four times as fast (15 s instead of 60 s).
  Scenario(
    name: 'A3',
    what: 'A with a 15-s drift instead of 60 s',
    medianMbps: 6.48,
    sTrend: 0.85,
    tauTrend: 15,
    sCell: 0.6,
    sFast: 0.5,
    hoEvery: 13.7,
    hoGap: 0.16,
    failPerSec: 1.8 / 150,
    rlfShare: 0.96 / 1.8,
    rlfMean: 2.09,
    nasMean: 3.98,
  ),
  // B2: B plus tunnels, 6 an hour.
  Scenario(
    name: 'B2',
    what: 'B plus invented tunnels (6/h, 30-180 s)',
    medianMbps: 2.2,
    sTrend: 0.55,
    tauTrend: 60,
    sCell: 0.4,
    sFast: 0.5,
    hoEvery: 8.6,
    hoGap: 0.21,
    failPerSec: 3.49 / 150,
    rlfShare: 2.00 / 3.49,
    rlfMean: 1.91,
    nasMean: 5.49,
    tunnelsPerHour: 6,
  ),
  // D2: a steady 2.5 Mbit/s link (between 720P and 1080P).
  Scenario(
    name: 'D2',
    what: 'steady 2.5 Mbit/s, rare short outages',
    medianMbps: 2.5,
    sTrend: 0.1,
    tauTrend: 60,
    sFast: 0.15,
    outagesPerHour: 6,
  ),
];

List<Scenario> get altScenarios => [
  for (final s in altRawScenarios)
    s.name == 'B2' ? s.withMu(calibrated(rawScenarios[1]).mu) : calibrated(s),
];
