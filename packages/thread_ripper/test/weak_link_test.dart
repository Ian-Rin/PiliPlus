import 'package:test/test.dart';
import 'package:thread_ripper/weak_link.dart';

void main() {
  group('RipperWeakLink', () {
    late DateTime clock;
    late RipperWeakLink link;
    late List<bool> changes;

    void pass(int seconds) => clock = clock.add(Duration(seconds: seconds));

    /// [seconds] of playback, a tick a second.
    void play(int seconds) {
      for (var i = 0; i < seconds; i++) {
        pass(1);
        link.played();
      }
    }

    void wait(int seconds) {
      for (var i = 0; i < seconds; i++) {
        pass(1);
        link.waited();
      }
    }

    setUp(() {
      clock = DateTime(2026, 12, 10, 9);
      changes = [];
      link = RipperWeakLink(now: () => clock, onChange: changes.add);
    });

    test('a good link is left alone', () {
      // A spinner of a second or two now and then is every link's.
      for (var i = 0; i < 10; i++) {
        play(170);
        wait(2);
      }
      for (var i = 0; i < 40; i++) {
        pass(5);
        link.request(ms: 180, answered: true);
      }
      expect(link.weak, isFalse);
      expect(changes, isEmpty);
    });

    test('eight seconds of waiting in three minutes', () {
      play(60);
      wait(4);
      play(30);
      wait(3);
      expect(link.weak, isFalse);
      play(30);
      wait(1);
      expect(link.weak, isTrue);
      expect(changes, [true]);
    });

    test('the same waiting spread over ten minutes is not', () {
      for (var i = 0; i < 4; i++) {
        play(200);
        wait(2);
      }
      expect(link.weak, isFalse);
    });

    test('three separate waits', () {
      for (var i = 0; i < 3; i++) {
        play(40);
        wait(1);
      }
      expect(link.weak, isTrue);
    });

    test('requests without an answer, where they are a share of all', () {
      for (var i = 0; i < 20; i++) {
        pass(2);
        link.request(ms: 200, answered: true);
      }
      for (var i = 0; i < 3; i++) {
        pass(2);
        link.request(ms: 10000, answered: false);
      }
      // Three of twenty-three: a server's bad moment, not the link.
      expect(link.weak, isFalse);
      for (var i = 0; i < 4; i++) {
        pass(2);
        link.request(ms: 10000, answered: false);
      }
      expect(link.weak, isTrue);
    });

    test('answers that take a satellite round trip and more', () {
      for (var i = 0; i < 7; i++) {
        pass(5);
        link.request(ms: 2200, answered: true);
      }
      expect(link.weak, isFalse);
      pass(5);
      link.request(ms: 1900, answered: true);
      expect(link.weak, isTrue);
    });

    test('a stream that broke off twice', () {
      link.brokeOff();
      play(60);
      expect(link.weak, isFalse);
      link.brokeOff();
      expect(link.weak, isTrue);
    });

    test('off after ten clean minutes in use, not before', () {
      wait(9);
      expect(link.weak, isTrue);
      play(9 * 60);
      expect(link.weak, isTrue);
      play(2 * 60);
      expect(link.weak, isFalse);
      expect(changes, [true, false]);
    });

    test('a quiet app says nothing of the link', () {
      wait(9);
      pass(3600);
      link.request(ms: 150, answered: true);
      expect(link.weak, isTrue);
      play(130);
      expect(link.weak, isFalse);
    });

    test('waiting while it is on keeps it on', () {
      wait(9);
      for (var i = 0; i < 6; i++) {
        play(150);
        wait(3);
      }
      expect(link.weak, isTrue);
    });

    test('weak again soon after: held twice as long, up to an hour', () {
      wait(9);
      play(11 * 60);
      expect(link.weak, isFalse);
      wait(9);
      expect(link.weak, isTrue);
      expect(link.holdFor, const Duration(minutes: 20));
      play(19 * 60);
      expect(link.weak, isTrue);
      play(2 * 60);
      expect(link.weak, isFalse);
      wait(9);
      expect(link.holdFor, const Duration(minutes: 40));
      play(41 * 60);
      wait(9);
      expect(link.holdFor, const Duration(minutes: 60));
      play(61 * 60);
      expect(link.weak, isFalse);
      // Good for long enough since: from the start again.
      play(31 * 60);
      wait(9);
      expect(link.holdFor, const Duration(minutes: 10));
    });

    test('reset forgets, and says so once', () {
      wait(9);
      link.reset();
      expect(link.weak, isFalse);
      expect(changes, [true, false]);
      link.reset();
      expect(changes, [true, false]);
      wait(7);
      expect(link.weak, isFalse);
    });
  });
}
