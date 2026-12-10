// ignore_for_file: cascade_invocations, use_is_even_rather_than_modulo, curly_braces_in_flow_control_structures
// The parameter sweep. Every configuration runs on the same link traces and
// video lists (common random numbers), so two configurations are compared
// seed by seed: a difference is "beyond noise" when the mean of the per-seed
// differences is more than twice its standard error.
//
//   dart run tool/sim/sweep.dart <mode> [out.json]
//
// Modes: base (today's rules, with and without reuse), oat (one parameter
// at a time around today's), descent (coordinate descent on the robust
// objective), validate (named configurations on fresh seeds).

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'link.dart';
import 'session.dart';

const metricNames = [
  'score',
  'strict',
  'stall%',
  'stalls/h',
  'util',
  'changes/h',
  'waste',
  'start s',
  'breaks/h',
];

List<double> _row(Metrics m) => [
  m.score,
  m.scoreStrict,
  100 * m.stallShare,
  m.stalls * m.perHour,
  m.util,
  m.changes * m.perHour,
  m.waste,
  m.startWait / max(1, m.videos),
  m.breaks * m.perHour,
];

/// Per scenario, per seed, the metric rows of [c].
typedef Result = Map<String, List<List<double>>>;

final _traces = <String, Float64List>{};

Result evaluate(Config c, List<Scenario> scen, List<int> seeds) {
  final out = <String, List<List<double>>>{};
  for (final s in scen) {
    final rows = <List<double>>[];
    for (final seed in seeds) {
      final rate = _traces.putIfAbsent(
        '${s.name}$seed',
        () => makeLink(s, seed, 3610).rate,
      );
      rows.add(
        _row(
          simulate(c, rate, videoLengths(seed), openDelay: s.openDelay),
        ),
      );
    }
    out[s.name] = rows;
  }
  return out;
}

/// Runs [configs] on [workers] isolates.
Future<List<Result>> runAll(
  List<Config> configs,
  List<Scenario> scen,
  List<int> seeds, {
  int workers = 3,
}) async {
  final chunks = List.generate(workers, (_) => <int>[]);
  for (var i = 0; i < configs.length; i++) {
    chunks[i % workers].add(i);
  }
  final parts = await Future.wait([
    for (final chunk in chunks)
      if (chunk.isNotEmpty)
        Isolate.run(() {
          return [
            for (final i in chunk) (i, evaluate(configs[i], scen, seeds)),
          ];
        }),
  ]);
  final results = List<Result?>.filled(configs.length, null);
  for (final part in parts) {
    for (final (i, r) in part) {
      results[i] = r;
    }
  }
  return results.cast<Result>();
}

double mean(List<double> x) => x.reduce((a, b) => a + b) / x.length;
double sd(List<double> x) {
  final m = mean(x);
  return sqrt(
    x.map((v) => (v - m) * (v - m)).reduce((a, b) => a + b) /
        max(1, x.length - 1),
  );
}

double pct(List<double> x, double p) {
  final s = [...x]..sort();
  return s[(p * (s.length - 1)).round()];
}

/// Paired difference of metric [k] of [a] over [b] in scenario [s]:
/// (mean, standard error).
({double d, double se}) paired(Result a, Result b, String s, {int k = 0}) {
  final d = [
    for (var i = 0; i < a[s]!.length; i++) a[s]![i][k] - b[s]![i][k],
  ];
  return (d: mean(d), se: sd(d) / sqrt(d.length));
}

/// The robust objective: the mean score over A-D, with a heavy penalty for
/// any scenario (E included) that is worse than [base] beyond noise.
double objective(Result r, Result base, {int k = 0}) {
  var sum = 0.0;
  for (final s in ['A', 'B', 'C', 'D']) {
    sum += mean([for (final row in r[s]!) row[k]]);
  }
  var pen = 0.0;
  for (final s in ['A', 'B', 'C', 'D', 'E']) {
    final p = paired(r, base, s, k: k);
    // Differences under 0.01 are not worth anything even where the seeds
    // agree on them (D and E have almost no noise).
    const slack = 0.01;
    if (p.d < -2 * p.se - slack) pen += 1 + (-p.d);
  }
  return sum / 4 - pen;
}

Map<String, Object> summary(Result r) => {
  for (final s in r.keys)
    s: {
      for (var k = 0; k < metricNames.length; k++)
        metricNames[k]: {
          'mean': mean([for (final row in r[s]!) row[k]]),
          'sd': sd([for (final row in r[s]!) row[k]]),
          'p10': pct([for (final row in r[s]!) row[k]], 0.1),
          'p90': pct([for (final row in r[s]!) row[k]], 0.9),
        },
    },
};

String f(double v, [int d = 3]) => v.toStringAsFixed(d);

void printTable(String title, List<Config> cs, List<Result> rs) {
  stdout.writeln('### $title');
  for (final s in rs.first.keys) {
    stdout.writeln('\n$s | config | ${metricNames.join(' | ')}');
    for (var i = 0; i < cs.length; i++) {
      final cells = [
        for (var k = 0; k < metricNames.length; k++)
          '${f(mean([for (final row in rs[i][s]!) row[k]]), k == 0 || k == 1 || k == 4 ? 3 : 2)}'
              '±${f(sd([for (final row in rs[i][s]!) row[k]]), 2)}',
      ];
      stdout.writeln('$s | ${cs[i]} | ${cells.join(' | ')}');
    }
  }
}

/// The values tried for each parameter in the coarse grid.
const grid = <String, List<num>>{
  'headroom': [1.2, 1.35, 1.5, 1.75, 2.0, 2.5],
  'downAt': [1.0, 1.1, 1.2, 1.3, 1.5],
  'upHold': [10, 20, 30, 45, 60],
  'minGap': [30, 60, 90, 120, 180],
  'upRest': [120, 300, 600],
  'least': [30, 60, 120, 180, 300],
  'growth': [0.5, 1, 2, 3],
  'most': [300, 600, 900, 1200],
  'waitBase': [2, 3, 4, 5, 6],
  'waitStep': [0, 1, 2, 3],
  'waitMost': [6, 10, 15],
  'backstopWait': [6, 8, 10, 12, 15],
};

Future<void> main(List<String> args) async {
  final mode = args.isEmpty ? 'base' : args[0];
  final outPath = args.length > 1 ? args[1] : null;
  final scen = scenarios;
  final seeds = [for (var i = 1; i <= 40; i++) i];
  final watch = Stopwatch()..start();
  final dump = <String, Object>{};
  const today = Config();
  final todayReuse = today.copy(reuse: true);

  switch (mode) {
    case 'base':
      final cs = [today, todayReuse];
      final rs = await runAll(cs, scen, seeds, workers: 2);
      printTable('today', cs, rs);
      for (final s in ['A', 'B', 'C', 'D', 'E']) {
        final p = paired(rs[1], rs[0], s);
        stdout.writeln('reuse - today, $s: score ${f(p.d)} ± ${f(p.se)}');
      }
      dump['today'] = summary(rs[0]);
      dump['todayReuse'] = summary(rs[1]);
    case 'oat':
      for (final reuse in [false, true]) {
        final base = today.copy(reuse: reuse);
        final cs = <Config>[base];
        for (final e in grid.entries) {
          for (final v in e.value) {
            if (base.get(e.key) == v) continue;
            cs.add(base.set(e.key, v));
          }
        }
        final rs = await runAll(cs, scen, seeds);
        stdout.writeln(
          '\n## one at a time, reuse=$reuse (${cs.length} configs, '
          '${watch.elapsed.inSeconds} s)',
        );
        stdout.writeln(
          'config | objective | ${[
            for (final s in ['A', 'B', 'C', 'D', 'E']) 'd$s ± se',
          ].join(' | ')} | strict dA..dE',
        );
        final rows = <Map<String, Object>>[];
        for (var i = 0; i < cs.length; i++) {
          final cells = <String>[];
          final strict = <String>[];
          final pd = <String, Object>{};
          for (final s in ['A', 'B', 'C', 'D', 'E']) {
            final p = paired(rs[i], rs[0], s);
            final q = paired(rs[i], rs[0], s, k: 1);
            cells.add('${f(p.d)}±${f(p.se)}');
            strict.add(f(q.d));
            pd[s] = {'d': p.d, 'se': p.se, 'dStrict': q.d, 'seStrict': q.se};
          }
          stdout.writeln(
            '${cs[i]} | ${f(objective(rs[i], rs[0]))} | '
            '${cells.join(' | ')} | ${strict.join(' ')}',
          );
          rows.add({
            'config': '${cs[i]}',
            'objective': objective(rs[i], rs[0]),
            'paired': pd,
            'summary': summary(rs[i]),
          });
        }
        dump['oat_reuse_$reuse'] = rows;
      }
    case 'descent':
      final reuse = args.contains('reuse');
      final mech = args.contains('mech');
      var base = today.copy(reuse: reuse);
      if (mech) base = base.copy(downAhead: 30);
      final params = {
        ...grid,
        if (mech) 'downAhead': <num>[10, 20, 30, 60, 120],
      };
      final baseR = (await runAll([today], scen, seeds, workers: 1)).first;
      var best = base;
      var bestR = (await runAll([best], scen, seeds, workers: 1)).first;
      var bestObj = objective(bestR, baseR);
      stdout.writeln('start $best objective ${f(bestObj)}');
      final history = <Object>[];
      for (var round = 1; round <= 3; round++) {
        var moved = false;
        for (final e in params.entries) {
          // The grid, and halfway points next to the value held.
          final values = {...e.value};
          final sorted = [...e.value]..sort();
          final cur = best.get(e.key);
          for (var j = 0; j + 1 < sorted.length; j++) {
            if (sorted[j] == cur || sorted[j + 1] == cur) {
              final mid = (sorted[j] + sorted[j + 1]) / 2;
              values.add(
                e.key == 'least' || e.key == 'most'
                    ? (mid / 30).round() * 30
                    : mid,
              );
            }
          }
          values.remove(cur);
          final cs = [for (final v in values) best.set(e.key, v)];
          final rs = await runAll(cs, scen, seeds);
          for (var i = 0; i < cs.length; i++) {
            final o = objective(rs[i], baseR);
            // A move has to beat the one held beyond noise on A-D together.
            final diffs = <double>[];
            for (var k = 0; k < seeds.length; k++) {
              var d = 0.0;
              for (final s in ['A', 'B', 'C', 'D']) {
                d += rs[i][s]![k][0] - bestR[s]![k][0];
              }
              diffs.add(d / 4);
            }
            final se = sd(diffs) / sqrt(diffs.length);
            if (o > bestObj && mean(diffs) > 2 * se) {
              stdout.writeln(
                'round $round: ${e.key} ${best.get(e.key)} -> '
                '${cs[i].get(e.key)}, objective ${f(bestObj)} -> ${f(o)} '
                '(gain ${f(mean(diffs))} ± ${f(se)})',
              );
              history.add({
                'round': round,
                'param': e.key,
                'to': cs[i].get(e.key),
                'objective': o,
                'gain': mean(diffs),
                'se': se,
              });
              best = cs[i];
              bestR = rs[i];
              bestObj = o;
              moved = true;
            }
          }
        }
        stdout.writeln(
          'after round $round: $best objective ${f(bestObj)} '
          '(${watch.elapsed.inSeconds} s)',
        );
        if (!moved) break;
      }
      dump['descent'] = {
        'reuse': reuse,
        'mech': mech,
        'best': '$best',
        'bestValues': {for (final n in Config.names) n: best.get(n)},
        'history': history,
        'summary': summary(bestR),
      };
      printTable('descent result', [today, best], [baseR, bestR]);
    case 'airoat':
      // One parameter at a time on the airliner (F, F2), around the
      // configuration given (args[2]).
      final air = airliner;
      final base = parseConfigs([args[2]]).first;
      final cs = <Config>[base];
      final airGrid = {
        ...grid,
        'least': <num>[60, 120, 300, 600, 900],
        'most': <num>[300, 600, 900, 1200, 1800],
      };
      for (final e in airGrid.entries) {
        if (base.linkRule &&
            [
              'headroom',
              'downAt',
              'upHold',
              'minGap',
              'upRest',
            ].contains(e.key)) {
          continue;
        }
        for (final v in e.value) {
          if (base.get(e.key) == v) continue;
          if (e.key == 'least' && v > base.most) continue;
          cs.add(base.set(e.key, v));
        }
      }
      final rs = await runAll(cs, air, seeds);
      stdout.writeln('## one at a time on F, F2 around ${cs[0]}');
      stdout.writeln('config | dF ± se | dF2 ± se | strict dF dF2');
      final rows = <Object>[];
      for (var i = 0; i < cs.length; i++) {
        final p1 = paired(rs[i], rs[0], 'F');
        final p2 = paired(rs[i], rs[0], 'F2');
        final q1 = paired(rs[i], rs[0], 'F', k: 1);
        final q2 = paired(rs[i], rs[0], 'F2', k: 1);
        stdout.writeln(
          '${cs[i]} | ${f(p1.d)}±${f(p1.se)} | '
          '${f(p2.d)}±${f(p2.se)} | ${f(q1.d)} ${f(q2.d)}',
        );
        rows.add({'config': '${cs[i]}', 'summary': summary(rs[i])});
      }
      dump['airoat'] = rows;
    case 'validate' || 'alt' || 'air':
      // Named configurations on fresh seeds (101..160), on the scenarios or
      // on the other assumptions (altScenarios).
      final fresh = [for (var i = 101; i <= 160; i++) i];
      final cs = parseConfigs(args.skip(2).toList());
      final which = switch (mode) {
        'alt' => altScenarios,
        'air' => airliner,
        _ => scen,
      };
      final rs = await runAll(cs, which, fresh);
      printTable('$mode on ${fresh.length} fresh seeds', cs, rs);
      for (var i = 1; i < cs.length; i++) {
        for (final s in [for (final x in which) x.name]) {
          final p = paired(rs[i], rs[0], s);
          final q = paired(rs[i], rs[0], s, k: 1);
          stdout.writeln(
            '${cs[i]} - ${cs[0]}, $s: score ${f(p.d)} ± ${f(p.se)}, '
            'strict ${f(q.d)} ± ${f(q.se)}',
          );
        }
      }
      dump['validate'] = {
        for (var i = 0; i < cs.length; i++) '${cs[i]}': summary(rs[i]),
      };
  }
  stdout.writeln('\n(${watch.elapsed.inSeconds} s)');
  if (outPath != null) {
    File(outPath).writeAsStringSync(
      const JsonEncoder.withIndent(' ').convert(dump),
    );
  }
}

/// "today", or space-separated name=value pairs (and "reuse"), one config
/// per argument.
List<Config> parseConfigs(List<String> specs) => [
  for (final spec in specs)
    () {
      var c = const Config();
      for (final part in spec.split(RegExp(r'[ ,]+'))) {
        if (part.isEmpty || part == 'today') continue;
        if (part == 'reuse') {
          c = c.copy(reuse: true);
          continue;
        }
        if (part == 'linkRule') {
          c = c.copy(linkRule: true);
          continue;
        }
        final kv = part.split('=');
        if (kv[0] == 'breakAfter') {
          c = c.copy(breakAfter: double.parse(kv[1]));
        } else if (kv[0] == 'downAhead') {
          c = c.copy(downAhead: double.parse(kv[1]));
        } else {
          c = c.set(kv[0], num.parse(kv[1]));
        }
      }
      return c;
    }(),
];
