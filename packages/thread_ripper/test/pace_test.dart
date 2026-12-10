// What is downloaded ahead and gathered after a dry spell, as a video
// plays.
import 'package:test/test.dart';
import 'package:thread_ripper/pace.dart';

void main() {
  late DateTime clock;
  late RipperPace pace;

  void pass(Duration time) => clock = clock.add(time);

  setUp(() {
    clock = DateTime(2026, 12, 10, 12);
    pace = RipperPace(now: () => clock);
  });

  group('ahead', () {
    test('the least at first, a second more for every second played', () {
      expect(pace.ahead(least: 120, most: 600), 120);
      for (var i = 0; i < 90; i++) {
        pace.played();
      }
      expect(pace.ahead(least: 120, most: 600), 210);
    });

    test('no more than the most', () {
      for (var i = 0; i < 900; i++) {
        pace.played();
      }
      expect(pace.ahead(least: 120, most: 600), 600);
      // Where the least is the most already (a long outage was seen).
      expect(pace.ahead(least: 720, most: 600), 720);
    });

    test('a change of quality starts it over', () {
      for (var i = 0; i < 300; i++) {
        pace.played();
      }
      expect(pace.ahead(least: 120, most: 600), 420);
      pace.changed();
      expect(pace.ahead(least: 120, most: 600), 120);
      pace.played();
      expect(pace.ahead(least: 120, most: 600), 121);
    });
  });

  group('the wait after a dry spell', () {
    test('four seconds with none, or one', () {
      expect(pace.pauseWait, 4.0);
      pace.stalled();
      expect(pace.pauseWait, 4.0);
    });

    test('two more for every further one in two minutes, to ten', () {
      pace.stalled();
      pass(const Duration(seconds: 15));
      pace.stalled();
      expect(pace.pauseWait, 6.0);
      pass(const Duration(seconds: 15));
      pace.stalled();
      expect(pace.pauseWait, 8.0);
      for (var i = 0; i < 5; i++) {
        pass(const Duration(seconds: 5));
        pace.stalled();
      }
      expect(pace.pauseWait, 10.0);
    });

    test('back to four once they have stopped', () {
      pace.stalled();
      pass(const Duration(seconds: 20));
      pace.stalled();
      pass(const Duration(seconds: 20));
      pace.stalled();
      expect(pace.pauseWait, 8.0);
      // The first is two minutes old.
      pass(const Duration(seconds: 81));
      expect(pace.pauseWait, 6.0);
      pass(const Duration(seconds: 60));
      expect(pace.pauseWait, 4.0);
    });
  });
}
