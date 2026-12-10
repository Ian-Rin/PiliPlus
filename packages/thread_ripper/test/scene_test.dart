// What kind of weak link it is, from its delay's floor, the network and
// its outages (RipperScene).
import 'package:test/test.dart';
import 'package:thread_ripper/scene.dart';

void main() {
  late DateTime clock;
  late RipperScene scene;

  void answers(List<int> ms) {
    for (final each in ms) {
      scene.answered(each);
      clock = clock.add(const Duration(seconds: 2));
    }
  }

  setUp(() {
    clock = DateTime(2026, 12, 10, 12);
    scene = RipperScene(now: () => clock);
  });

  // An airliner's: none under half a second. A train's: most quick, some
  // very slow.
  const satellite = [640, 700, 980, 610, 1500, 720, 690, 2400, 660, 810];
  const train = [120, 180, 2600, 150, 340, 90, 4100, 210, 160, 1900];

  test('nothing known, nothing said', () {
    expect(scene.floorMs, isNull);
    expect(scene.evidence().score, 0);
    expect(scene.longGaps(), isFalse);
  });

  test('the floor is of the quickest tenth, with eight answers at least', () {
    answers(satellite.sublist(0, 7));
    expect(scene.floorMs, isNull);
    answers(satellite.sublist(7));
    expect(scene.floorMs, 610);
  });

  test('Wi-Fi with a floor of half a second is a link of long outages', () {
    scene.net = RipperNet.wifi;
    answers(satellite);
    expect(scene.evidence().score, 3);
    expect(scene.longGaps(), isTrue);
  });

  test('neither alone is', () {
    // A train's own Wi-Fi.
    scene.net = RipperNet.wifi;
    answers(train);
    expect(scene.evidence().score, -1);
    expect(scene.longGaps(), isFalse);
    // A slow, far server over a phone's own data.
    scene = RipperScene(now: () => clock)..net = RipperNet.cellular;
    answers(satellite);
    expect(scene.evidence().score, 1);
    expect(scene.longGaps(), isFalse);
  });

  test('a long outage counts too, and is not enough on a train', () {
    scene.net = RipperNet.unknown;
    answers(satellite);
    expect(scene.longGaps(), isFalse);
    expect(scene.longGaps(longestOutage: 45), isTrue);
    scene = RipperScene(now: () => clock)..net = RipperNet.cellular;
    answers(train);
    // A tunnel: the buffer grows by the outage itself, not by this.
    expect(scene.longGaps(longestOutage: 90), isFalse);
  });

  test('answers older than five minutes are not of now', () {
    scene.net = RipperNet.wifi;
    answers(satellite);
    clock = clock.add(const Duration(minutes: 6));
    expect(scene.floorMs, isNull);
    expect(scene.evidence().score, 1);
  });

  test('once taken for one it stays, until the network changes', () {
    scene.net = RipperNet.wifi;
    answers(satellite);
    expect(scene.longGaps(), isTrue);
    clock = clock.add(const Duration(minutes: 30));
    expect(scene.longGaps(), isTrue);
    scene.net = RipperNet.cellular;
    expect(scene.longGaps(), isFalse);
    expect(scene.floorMs, isNull);
  });
}
