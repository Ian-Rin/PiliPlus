// RipperDownloadSettings.slowLink (the app's 机上模式) on scripted networks
// like an airliner's satellite link, beside upstream's settings on the same
// network: what the slow link's timings spare, and what they wait out.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:thread_ripper/btr/downloader.dart';
import 'package:thread_ripper/btr/range_proxy.dart';

import 'btr_harness.dart';

void main() {
  final defaults = Map<String, Object?>.from(
    (jsonDecode(File('test/fixtures/btr_scenarios.json').readAsStringSync())
            as Map)['defaults']
        as Map,
  );

  List<Map<String, Object?>> run(
    Map<String, Object?> scenario, {
    required bool slowLink,
    int? pieceMs,
  }) => runScenario(
    mergeScenario(defaults, {
      ...scenario,
      'settings': {
        'concurrency': 4,
        'slowLink': slowLink,
        'pieceMs': ?pieceMs,
      },
    }),
  );

  List<Map<String, Object?>> of(List<Map<String, Object?>> events, String e) =>
      events.where((event) => event['e'] == e).toList();

  // A request answered after three round trips of 0.6 s (a new connection),
  // then 16 KiB every 300 ms: 53 KiB/s.
  const satellite = {
    'default': {'headMs': 1800, 'chunkBytes': 16384, 'chunkMs': 300},
  };

  test('a start asks one node for the head while that one answers', () {
    final scenario = {
      'network': satellite,
      'calls': [
        {'at': 0, 'start': 0, 'end': 65535, 'kind': 'meta'},
      ],
    };
    final slow = run(scenario, slowLink: true);
    expect(of(slow, 'fetch'), hasLength(1));
    expect(of(slow, 'abort'), isEmpty);
    expect(of(slow, 'done').single['good'], true);
    // Upstream's race on the same link: three nodes asked within 300 ms,
    // and the two that lose cut off (their connections closed).
    final fast = run(scenario, slowLink: false);
    expect(of(fast, 'fetch'), hasLength(3));
    expect(of(fast, 'abort'), hasLength(2));
  });

  test('a node that does not answer is raced after the gap', () {
    final slow = run({
      'network': {
        // Nothing comes back, but from the second node asked.
        'default': {'headMs': 60000, 'chunkBytes': 16384, 'chunkMs': 300},
        'hosts': {
          'upos-hz-mirrorakam.akamaized.net': {'headMs': 1800},
        },
      },
      'calls': [
        {'at': 0, 'start': 0, 'end': 65535, 'kind': 'meta'},
      ],
    }, slowLink: true);
    final fetches = of(slow, 'fetch');
    expect(fetches, hasLength(2));
    expect(fetches[0]['t'], 0);
    expect(fetches[1]['t'], 2500);
    expect(fetches[1]['host'], 'upos-hz-mirrorakam.akamaized.net');
    final done = of(slow, 'done').single;
    expect(done['good'], true);
    expect(done['hosts'], ['upos-hz-mirrorakam.akamaized.net']);
  });

  test('no piece is asked for twice while its first copy comes in', () {
    final scenario = {
      'network': satellite,
      'calls': [
        {
          'at': 0,
          'start': 0,
          'end': 262143,
          'kind': 'video',
          'startup': true,
        },
        {'at': 100, 'start': 262144, 'end': 786431, 'kind': 'video'},
      ],
    };
    final slow = run(scenario, slowLink: true);
    final asked = [
      for (final fetch in of(slow, 'fetch')) '${fetch['s']}-${fetch['x']}',
    ];
    expect(asked.toSet(), hasLength(asked.length), reason: '$asked');
    expect(of(slow, 'abort'), isEmpty);
    expect(of(slow, 'done').map((done) => done['good']), [true, true]);
    // Upstream's settings ask again for bytes on their way, and cut the
    // copies that lose.
    final fast = run(scenario, slowLink: false);
    expect(of(fast, 'fetch').length, greaterThan(asked.length));
    expect(of(fast, 'abort'), isNotEmpty);
  });

  test('a link gone for a minute and more is waited out', () {
    // Each node's first twenty requests fail after 3 s (nothing comes
    // back), then the link is there again.
    final scenario = {
      'runMs': 400000,
      'network': {
        ...satellite,
        'requests': [
          {'host': '*', 'fromNth': 0, 'headMs': 3000, 'networkError': true},
          {'host': '*', 'fromNth': 20, 'headMs': 1800, 'networkError': false},
        ],
      },
      'calls': [
        {'at': 0, 'start': 65536, 'end': 327679, 'kind': 'video'},
      ],
    };
    final slow = run(scenario, slowLink: true);
    expect(of(slow, 'fail'), isEmpty);
    final done = of(slow, 'done').single;
    expect(done['good'], true);
    expect(done['t'] as num, greaterThan(60000));
    // Upstream's three rounds are over before it is back.
    final fast = run(scenario, slowLink: false);
    expect(of(fast, 'done'), isEmpty);
    expect(of(fast, 'fail'), hasLength(1));
  });

  test('upstream\'s settings are what they were', () {
    const settings = RipperDownloadSettings();
    expect(settings.slowLink, false);
    expect(settings.pieceRounds, 3);
    expect(settings.pieceRetryWindowMs, 25000);
    expect(settings.roundPauseMaxMs, 2000);
    expect(settings.hedgeFloorMs, 250);
    expect(settings.raceGapMs, 0);
    expect(
      [for (var r = 1; r < 6; r++) roundPause(r)],
      [
        500,
        1000,
        2000,
        2000,
        2000,
      ],
    );
    // A slow link's survive the downloader's own look at them.
    final slow = const RipperDownloadSettings.slowLink().normalized();
    expect(slow.slowLink, true);
    expect(slow.concurrency, 4);
    expect(slow.stallTimeoutMs, 12000);
    expect(slow.withConcurrency(8).hedgeDelayMs, 6000);
    expect(roundPause(60, slow.roundPauseMaxMs), 5000);
  });

  test('after a start, the sound is asked for in pieces a connection '
      'brings in the time set', () {
    // Half a megabyte of the picture, not a start's: a piece for each
    // connection, 128 KiB in 4.2 s (1.8 s to its first byte), 31 KiB/s.
    // Then 384 KiB of the sound.
    final scenario = {
      'network': satellite,
      'calls': [
        {'at': 0, 'start': 0, 'end': 524287, 'kind': 'video'},
        {'at': 10000, 'start': 1048576, 'end': 1441791, 'kind': 'audio'},
      ],
    };
    List<int> sizes(List<Map<String, Object?>> events, int from) => [
      for (final fetch in of(events, 'fetch'))
        if ((fetch['s']! as int) >= from)
          (fetch['x']! as int) - (fetch['s']! as int) + 1,
    ];
    // Eight seconds a piece: 31 KiB/s for eight seconds is 249 KiB, in
    // steps of 64 it is 192, and the sound comes in two requests.
    final long = run(scenario, slowLink: true, pieceMs: 8000);
    expect(sizes(long, 0).take(4), List.filled(4, 131072));
    expect(sizes(long, 1048576), [196608, 196608]);
    expect(of(long, 'done').every((done) => done['good'] == true), isTrue);
    expect(of(long, 'abort'), isEmpty);
    // Two seconds a piece: under the least piece, which it then is. Four
    // connections, four requests.
    final short = run(scenario, slowLink: true, pieceMs: 2000);
    expect(sizes(short, 1048576), List.filled(4, 98304));
    // The picture's range is a piece for each connection whatever the time
    // set: how long those are is the proxy's doing, by the window it asks.
    expect(sizes(short, 0).take(4), List.filled(4, 131072));
  });

  test('the windows of a slow link grow to a piece for each connection', () {
    const k = 1024, m = 1024 * 1024;
    int video(int piece, int connections, [int before = 0]) =>
        BtrRangeProxy.slowWindowBytes(
          kind: 'video',
          piece: piece,
          connections: connections,
          before: before,
        );
    int audio(int piece, [int before = 0]) => BtrRangeProxy.slowWindowBytes(
      kind: 'audio',
      piece: piece,
      connections: 4,
      before: before,
    );
    // No speed known (the least piece): as they were.
    expect(video(64 * k, 4, 256 * k), 512 * k);
    expect(audio(64 * k, 96 * k), 128 * k);
    // Pieces of half a megabyte on four connections: two megabytes, come
    // to from a start's 256 KiB by doubling.
    expect(video(512 * k, 4, 256 * k), 512 * k);
    expect(video(512 * k, 4, 512 * k), m);
    expect(video(512 * k, 4, m), 2 * m);
    expect(video(512 * k, 4, 2 * m), 2 * m);
    // With six, three; with two, one.
    expect(video(512 * k, 6, 4 * m), 3 * m);
    expect(video(512 * k, 2, 4 * m), m);
    // Four megabytes at most, and half a megabyte at least.
    expect(video(2 * m, 4, 4 * m), 4 * m);
    expect(video(2 * m, 6, 4 * m), 4 * m);
    expect(video(64 * k, 2, 4 * m), 512 * k);
    // The link slowed: the next window is the smaller one at once.
    expect(video(128 * k, 4, 4 * m), 512 * k);
    // The sound: one piece, half a megabyte at most.
    expect(audio(256 * k, 96 * k), 192 * k);
    expect(audio(256 * k, 192 * k), 256 * k);
    expect(audio(2 * m, 256 * k), 512 * k);
    expect(audio(2 * m, 512 * k), 512 * k);
    // No window before it to go by: what the pieces say.
    expect(video(512 * k, 4), 2 * m);
  });

  test('a slow link\'s windows are a quarter the size', () {
    int size(String kind, bool first, bool slow) =>
        BtrRangeProxy.windowBytes(kind: kind, first: first, slowLink: slow);
    expect(size('video', true, false), 1024 * 1024);
    expect(size('video', false, false), 2 * 1024 * 1024);
    expect(size('audio', true, false), 128 * 1024);
    expect(size('audio', false, false), 256 * 1024);
    expect(size('video', true, true), 256 * 1024);
    expect(size('video', false, true), 512 * 1024);
    expect(size('audio', true, true), 96 * 1024);
    expect(size('audio', false, true), 128 * 1024);
  });
}
