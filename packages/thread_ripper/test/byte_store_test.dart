// What the proxy keeps of what it downloaded (RipperByteStore).
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:thread_ripper/btr/byte_store.dart';

Uint8List bytes(int start, int length) =>
    Uint8List.fromList(List.generate(length, (i) => (start + i) % 251));

List<int> flat(List<Uint8List>? chunks) => [...?chunks?.expand((c) => c)];

void main() {
  test('what was put is taken, across pieces, from anywhere in it', () {
    final store = RipperByteStore()
      ..put('a', 1000, 100, bytes(100, 50))
      ..put('a', 1000, 150, bytes(150, 50));
    expect(flat(store.take('a', 1000, 100, 999, most: 1000)), bytes(100, 100));
    expect(flat(store.take('a', 1000, 120, 999, most: 1000)), bytes(120, 80));
    expect(flat(store.take('a', 1000, 120, 139, most: 1000)), bytes(120, 20));
    expect(flat(store.take('a', 1000, 120, 999, most: 40)), bytes(120, 40));
    expect(store.take('a', 1000, 200, 999, most: 1000), isNull);
    expect(store.take('a', 1000, 99, 999, most: 1000), isNull);
  });

  test('a gap ends what is taken', () {
    final store = RipperByteStore()
      ..put('a', 1000, 0, bytes(0, 10))
      ..put('a', 1000, 20, bytes(20, 10));
    expect(flat(store.take('a', 1000, 0, 999, most: 1000)), bytes(0, 10));
    expect(store.nextAt('a', 0), 20);
    expect(store.nextAt('a', 20), isNull);
    expect(store.has('a', 9), isTrue);
    expect(store.has('a', 10), isFalse);
  });

  test('bytes put twice are kept once', () {
    final store = RipperByteStore()
      ..put('a', 1000, 10, bytes(10, 10))
      ..put('a', 1000, 30, bytes(30, 10))
      // Over the first, the gap, the second and beyond.
      ..put('a', 1000, 5, bytes(5, 45));
    expect(store.bytes, 45);
    expect(flat(store.take('a', 1000, 5, 999, most: 1000)), bytes(5, 45));
  });

  test('another length is another file', () {
    final store = RipperByteStore()..put('a', 1000, 0, bytes(0, 10));
    expect(store.take('a', 2000, 0, 9, most: 100), isNull);
    store.put('a', 2000, 50, bytes(50, 10));
    expect(store.bytes, 10);
    expect(store.take('a', 1000, 0, 9, most: 100), isNull);
    expect(flat(store.take('a', 2000, 50, 59, most: 100)), bytes(50, 10));
  });

  test('a file without a name is not kept', () {
    final store = RipperByteStore()..put('', 1000, 0, bytes(0, 10));
    expect(store.bytes, 0);
  });

  test('what playback is past goes', () {
    final store = RipperByteStore()
      ..put('a', 1000, 0, bytes(0, 10))
      ..put('a', 1000, 10, bytes(10, 10))
      ..put('a', 1000, 20, bytes(20, 10))
      ..played('a', 15);
    expect(store.bytes, 20);
    expect(store.has('a', 9), isFalse);
    expect(flat(store.take('a', 1000, 12, 999, most: 100)), bytes(12, 18));
  });

  test('over the most, the file used longest ago gives its furthest', () {
    final store = RipperByteStore(maxBytes: 100)
      ..put('old', 1000, 0, bytes(0, 30))
      ..put('old', 1000, 30, bytes(30, 30))
      ..put('new', 1000, 0, bytes(0, 30))
      ..put('new', 1000, 30, bytes(30, 30));
    expect(store.bytes, 90);
    expect(store.has('old', 0), isTrue);
    expect(store.has('old', 30), isFalse);
    expect(store.has('new', 59), isTrue);
  });

  test('alone, a file keeps what is nearest and not the furthest', () {
    final store = RipperByteStore(maxBytes: 100);
    for (var at = 0; at < 300; at += 30) {
      store.put('a', 1000, at, bytes(at, 30));
    }
    expect(store.bytes, 90);
    expect(store.has('a', 0), isTrue);
    expect(store.has('a', 89), isTrue);
    expect(store.has('a', 90), isFalse);
    // Once playback has moved on there is room again.
    store
      ..played('a', 60)
      ..put('a', 1000, 90, bytes(90, 30));
    expect(store.has('a', 119), isTrue);
  });

  test('a head is kept apart, and goes with its file', () {
    final store = RipperByteStore(maxBytes: 100)
      ..putHead('old', 1000, bytes(0, 20))
      ..put('old', 1000, 20, bytes(20, 20))
      ..played('old', 1000);
    expect(store.head('old')?.bytes, bytes(0, 20));
    expect(store.head('old')?.total, 1000);
    store.put('new', 1000, 0, bytes(0, 90));
    expect(store.head('old'), isNull);
    expect(store.bytes, 90);
  });
}
