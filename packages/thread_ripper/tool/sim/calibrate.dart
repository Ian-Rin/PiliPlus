// ignore_for_file: avoid_print
// Prints the calibrated link of every scenario: quartiles of 1-s averages,
// the share of 0.2-s intervals off by 2x, and the outages of an hour.
import 'link.dart';

void main() {
  for (final s in scenarios) {
    final l = makeLink(s, 1, 6 * 3600);
    final st = linkStats(l.rate);
    final o = l.outages;
    var down = 0.0;
    for (var i = 0; i < o.starts.length; i++) {
      down += o.ends[i] - o.starts[i];
    }
    print(
      '${s.name} mu=${s.mu.toStringAsFixed(3)} quartiles '
      '${st.q1.toStringAsFixed(2)}/${st.q2.toStringAsFixed(2)}/'
      '${st.q3.toStringAsFixed(2)} Mbit/s, 2x-flips ${(st.flip * 100).toStringAsFixed(1)}%, '
      'per hour: handovers ${(o.handovers / 6).toStringAsFixed(1)}, '
      'failed ${(o.failed / 6).toStringAsFixed(1)}, tunnels ${(o.tunnels / 6).toStringAsFixed(1)}, '
      'other ${(o.other / 6).toStringAsFixed(1)}, outage share ${(down / 6 / 3600 * 100).toStringAsFixed(1)}%',
    );
  }
}
