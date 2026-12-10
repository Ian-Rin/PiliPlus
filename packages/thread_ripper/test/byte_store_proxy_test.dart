// BtrRangeProxy with a RipperByteStore: what was downloaded once is not
// downloaded again, by the same proxy or by the next one.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:thread_ripper/btr/byte_store.dart';
import 'package:thread_ripper/btr/range_proxy.dart';

import 'btr_range_proxy_test.dart' show mp4Head;

void main() {
  late HttpServer cdn;
  late HttpClient client;
  late Uint8List source;
  late int total;
  late List<(String, int, int)> requests;
  late RipperByteStore store;
  final proxies = <BtrRangeProxy>[];

  setUp(() async {
    source = Uint8List.fromList(List.generate(3000000, (i) => (i * 37) % 251));
    total = source.length;
    requests = [];
    store = RipperByteStore();
    cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      ..listen((request) async {
        final response = request.response;
        try {
          final length = request.uri.path == '/longer' ? total + 100 : total;
          final (start, end) = BtrRangeProxy.parseRange(
            request.headers.value('range'),
            length,
          );
          requests.add((request.uri.path, start, end));
          response
            ..statusCode = 206
            ..headers.set('Content-Range', 'bytes $start-$end/$length')
            ..add(
              Uint8List.fromList(
                List.generate(
                  end - start + 1,
                  (i) => source[(start + i) % total],
                ),
              ),
            );
          await response.close();
        } catch (_) {
          try {
            await response.close();
          } catch (_) {}
        }
      });
    client = HttpClient();
  });

  tearDown(() async {
    for (final proxy in proxies) {
      proxy.close();
    }
    proxies.clear();
    client.close(force: true);
    await cdn.close(force: true);
  });

  Future<BtrRangeProxy> newProxy({
    bool keep = true,
    void Function(int kbps, {required bool sustained})? onSpeed,
  }) async {
    final proxy = BtrRangeProxy(
      concurrency: 4,
      userAgent: 'test',
      prefetchHeads: false,
      store: keep ? store : null,
    )..onSpeed = onSpeed;
    proxies.add(proxy);
    await proxy.start();
    return proxy;
  }

  // Two nodes' addresses for one file: the name is the last segment.
  String register(BtrRangeProxy proxy, String path, {bool lazy = false}) =>
      proxy.registerCandidates([
        Uri.parse('http://127.0.0.1:${cdn.port}$path'),
      ], lazy: lazy);

  Future<List<int>> fetch(String url, {String? range}) async {
    final req = await client.getUrl(Uri.parse(url));
    if (range != null) req.headers.set('range', range);
    final res = await req.close();
    return res.fold<List<int>>([], (a, b) => a..addAll(b));
  }

  test('the next proxy gives what the one before downloaded', () async {
    final first = await newProxy();
    expect(await fetch(register(first, '/a/file.m4s')), source);
    expect(requests, isNotEmpty);
    first.close();
    requests.clear();

    final speeds = <int>[];
    final second = await newProxy(
      onSpeed: (kbps, {required sustained}) => speeds.add(kbps),
    );
    // Another node's address for the same file, read from the middle.
    final url = register(second, '/b/file.m4s');
    expect(
      await fetch(url, range: 'bytes=1000000-'),
      source.sublist(1000000),
    );
    expect(await fetch(url), source);
    // Nothing asked of the CDN, the file's length and head neither, and
    // no speed taken from bytes that were in memory.
    expect(requests, isEmpty);
    expect(speeds, isEmpty);
    expect(second.reusedBytes, greaterThanOrEqualTo(total - 1000000));
  });

  test('where what is kept ends, the download goes on from there', () async {
    final first = await newProxy();
    expect(
      await fetch(register(first, '/file.m4s'), range: 'bytes=0-1299999'),
      source.sublist(0, 1300000),
    );
    first.close();
    requests.clear();

    final second = await newProxy();
    expect(await fetch(register(second, '/file.m4s')), source);
    expect(requests, isNotEmpty);
    expect(requests.every((r) => r.$2 >= 1300000), isTrue);
  });

  test('a download stops short of what is kept further on', () async {
    final first = await newProxy();
    expect(
      await fetch(
        register(first, '/file.m4s'),
        range: 'bytes=2000000-2499999',
      ),
      source.sublist(2000000, 2500000),
    );
    first.close();
    requests.clear();

    final second = await newProxy();
    expect(await fetch(register(second, '/file.m4s')), source);
    // No piece of the second run covers what the first brought.
    expect(
      requests.where((r) => r.$3 >= 2000000 && r.$2 < 2500000 && r.$3 > r.$2),
      isEmpty,
    );
  });

  test(
    'a file of the same name and another length is not what was kept',
    () async {
      final first = await newProxy();
      expect(await fetch(register(first, '/file.m4s')), source);
      first.close();
      requests.clear();
      // The store's length for it is now wrong.
      store
        ..drop('file.m4s')
        ..putHead('longer', total, source.sublist(0, 65536))
        ..put('longer', total, 65536, source.sublist(65536, 200000));

      final second = await newProxy();
      final url = register(second, '/longer');
      // The first read fails on the length the nodes give, and lets go of
      // what was kept; a proxy made after it reads the file as it is.
      await fetch(
        url,
        range: 'bytes=200000-',
      ).catchError((Object _) => <int>[]);
      expect(store.head('longer'), isNull);
      second.close();
      final third = await newProxy();
      final bytes = await fetch(register(third, '/longer'));
      expect(bytes.length, total + 100);
    },
  );

  test('what playback is past is let go', () async {
    // Fragments of 100 000 bytes and a second each, after a head of 200.
    final head = mp4Head(List.filled(20, 100000), List.filled(20, 1000));
    source.setRange(0, head.length, head);
    final first = await newProxy();
    final url = register(first, '/file.m4s');
    expect(await fetch(url), source);
    // The first 64 KiB are its head, kept apart; the rest in pieces.
    expect(store.has('file.m4s', 65536), isTrue);
    final all = store.bytes;
    // At 18 s: kept from the fragment at 3 s on (pieces that end before
    // it go, whole).
    first.played(const Duration(seconds: 18));
    expect(store.has('file.m4s', head.length + 300000), isTrue);
    // Past the end of the index: from the last fragment on.
    first.played(const Duration(seconds: 100));
    expect(store.has('file.m4s', 65536), isFalse);
    expect(store.has('file.m4s', head.length + 1900000), isTrue);
    expect(store.bytes, lessThan(all - 1000000));
    expect(store.head('file.m4s'), isNotNull);
  });

  test('without a store every request downloads', () async {
    final first = await newProxy(keep: false);
    expect(await fetch(register(first, '/file.m4s')), source);
    first.close();
    requests.clear();
    final second = await newProxy(keep: false);
    expect(await fetch(register(second, '/file.m4s')), source);
    expect(requests, isNotEmpty);
    expect(store.bytes, 0);
  });
}
