// ignore_for_file: cascade_invocations, use_is_even_rather_than_modulo, curly_braces_in_flow_control_structures
// ignore_for_file: avoid_print
// Prints one session's events: dart run tool/sim/trace.dart <scenario> <seed> [reuse]
import 'link.dart';
import 'session.dart';

void main(List<String> args) {
  final s = [
    ...scenarios,
    ...airliner,
    ...altScenarios,
  ].firstWhere((x) => x.name == args[0]);
  final seed = int.parse(args[1]);
  var c = const Config();
  if (args.contains('reuse')) c = c.copy(reuse: true);
  if (args.contains('long'))
    c = c.copy(linkRule: true).set('least', 600).set('most', 1200);
  final link = makeLink(s, seed, 3700);
  final log = <String>[];
  final m = simulate(
    c,
    link.rate,
    videoLengths(seed),
    log: log,
    verbose: args.contains('v'),
    openDelay: s.openDelay,
  );
  log.forEach(print);
  print(
    'played ${m.played.toStringAsFixed(0)} s, waiting ${m.waiting.toStringAsFixed(0)} s '
    '(starts ${m.startWait.toStringAsFixed(0)}), stalls ${m.stalls}, changes ${m.changes} '
    '(down ${m.downs} up ${m.ups} backstop ${m.backstops}), breaks ${m.breaks}, '
    'util ${m.util.toStringAsFixed(3)}, waste ${m.waste.toStringAsFixed(2)}, '
    'score ${m.score.toStringAsFixed(3)}',
  );
  print({
    for (final e in m.timeAt.entries) qualityName[e.key]: e.value.round(),
  });
}
