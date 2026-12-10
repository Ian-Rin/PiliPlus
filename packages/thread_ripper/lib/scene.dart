// What kind of weak link this is, as far as it can be told before the link
// has shown it (the app's 弱网模式, where it switched itself on).
//
// The mode follows what it measures: what is ahead grows while a quality
// holds, and after an outage that was long. That takes minutes, and the
// first long outage is met with what a link of short ones has ahead. An
// airliner's satellite link can be told sooner, by two things that are
// there from its first request:
// - Its delay has a floor. A satellite in geostationary orbit is 36 000 km
//   up: no round trip is under half a second (536 to 682 ms at the least
//   on the flights measured, medians 667 to 839 ms, docs/thread-ripper.md).
//   A phone's own data on a train has a median of 149 to 345 ms with a long
//   tail, and its quickest answers are quick. So it is the quickest tenth
//   of the answers that is looked at, not the median.
// - It is Wi-Fi. A train's own Wi-Fi is too, which is why this alone says
//   little, and why none of this is more than evidence: each thing counts
//   for or against, and only together do they change anything.
//
// What it changes is where the buffer starts (as if the mode had been set
// by hand), nothing else; a wrong guess costs megabytes downloaded ahead,
// not playback.

enum RipperNet { wifi, cellular, unknown }

class RipperScene {
  RipperScene({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  static const window = Duration(minutes: 5);

  /// This many answers in [window] before their delay says anything.
  static const leastAnswers = 8;

  /// The quickest tenth at or above this: a satellite's floor. At or below
  /// [groundFloorMs]: a link on the ground.
  static const satelliteFloorMs = 450;
  static const groundFloorMs = 250;

  /// The link gone for this long in the last hour: one of long outages.
  static const longOutageSeconds = 30;

  /// At this much evidence the link is taken for one of long outages.
  static const enough = 3;

  final _answers = <({DateTime at, int ms})>[];
  RipperNet _net = RipperNet.unknown;
  bool _long = false;

  RipperNet get net => _net;

  /// Another network is another link: what was known of the last one goes.
  set net(RipperNet value) {
    if (value == _net) return;
    _net = value;
    _answers.clear();
    _long = false;
  }

  /// A request of the app's was answered after [ms].
  void answered(int ms) {
    _answers.add((at: _now(), ms: ms));
    if (_answers.length > 256) _answers.removeAt(0);
  }

  /// The delay the quickest tenth of the answers in [window] came within;
  /// null with fewer than [leastAnswers].
  int? get floorMs {
    final since = _now().subtract(window);
    final recent = [
      for (final answer in _answers)
        if (answer.at.isAfter(since)) answer.ms,
    ]..sort();
    if (recent.length < leastAnswers) return null;
    return recent[(recent.length - 1) ~/ 10];
  }

  /// The evidence for a link of long outages, each thing with what it
  /// counts: a floor of delay (2 for, 2 against), Wi-Fi (1 for; a phone's
  /// own data 1 against), an outage that was long (1 for).
  /// [longestOutage]: the longest in the last hour, in seconds.
  ({int score, String why}) evidence({int longestOutage = 0}) {
    var score = 0;
    final why = <String>[];
    final floor = floorMs;
    if (floor != null && floor >= satelliteFloorMs) {
      score += 2;
      why.add('floor=$floor');
    } else if (floor != null && floor <= groundFloorMs) {
      score -= 2;
      why.add('floor=$floor');
    }
    if (_net == RipperNet.wifi) {
      score += 1;
      why.add('wifi');
    } else if (_net == RipperNet.cellular) {
      score -= 1;
      why.add('cell');
    }
    if (longestOutage >= longOutageSeconds) {
      score += 1;
      why.add('out=$longestOutage');
    }
    return (score: score, why: why.join(' '));
  }

  /// Whether the link is taken for one of long outages. Once it is, it
  /// stays so until the network changes or [reset]: the evidence of five
  /// minutes ago is still of this link.
  bool longGaps({int longestOutage = 0}) {
    if (_long) return true;
    return _long = evidence(longestOutage: longestOutage).score >= enough;
  }

  void reset() {
    _answers.clear();
    _long = false;
  }
}
