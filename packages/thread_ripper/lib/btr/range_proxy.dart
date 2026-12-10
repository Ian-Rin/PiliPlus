// mpv's side of Bilibili-thread-ripper: a loopback HTTP server that serves
// each registered track from BTR's own downloader (btr/downloader.dart).
//
// The counterpart of upstream's compatibility mode (src/native-range-transport.js):
// the player keeps decoding, buffering and seeking, and only its media requests
// are downloaded here. Upstream receives one bounded request per DASH segment;
// mpv asks for open-ended ranges (bytes=N-) on one connection per track, so a
// request is served as a run of bounded windows, one downloadRange each.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:thread_ripper/auto_concurrency.dart';
import 'package:thread_ripper/btr/byte_store.dart';
import 'package:thread_ripper/btr/downloader.dart';
import 'package:thread_ripper/btr/errors.dart';
import 'package:thread_ripper/btr/fetch.dart';
import 'package:thread_ripper/btr/http_fetch.dart';
import 'package:thread_ripper/btr/range_core.dart';
import 'package:thread_ripper/btr/resolver.dart';
import 'package:thread_ripper/btr/sidx.dart';
import 'package:thread_ripper/btr/speed_meter.dart';
import 'package:thread_ripper/cdn_resolver.dart';
import 'package:thread_ripper/link_tuner.dart';

/// What [BtrRangeProxy.revive] found.
enum ProxyRevival {
  /// The server was taking connections.
  alive,

  /// It was not, and listens again on its port.
  relistened,

  /// It was not, and the port could not be had again (or the session is
  /// closed).
  failed,
}

class BtrRangeProxy {
  BtrRangeProxy({
    int concurrency = 8,
    this.overseas = true,
    this.customHosts = const [],
    this.autoConcurrency,
    required this.userAgent,
    this.referer = 'https://www.bilibili.com/',
    this.prefetchHeads = true,
    this.overseasStart = false,
    this.slowLink = false,
    this.tuner,
    this.store,
    RipperFetch? fetch,
    HttpClient? client,
  }) : assert(!slowLink || autoConcurrency == null),
       assert(tuner == null || slowLink),
       _client = client ?? newClient(),
       _ownsClient = client == null,
       _settings = slowLink
           ? RipperDownloadSettings.slowLink(concurrency: concurrency)
           : RipperDownloadSettings(
               concurrency: concurrency,
               autoConcurrency: autoConcurrency != null,
             ) {
    _downloader = RipperDownloader(
      fetch: _timed(
        fetch ??
            httpClientFetch(_client, userAgent: userAgent, referer: referer),
      ),
      // A slow link's settings are the tuner's where there is one: its
      // timings and connections follow what the link does.
      getSettings: () => tuner?.settings ?? _settings,
      autoConcurrency: autoConcurrency,
      onTransfer: _noteTransfer,
    );
  }

  int? _bytesAt;

  // What the requests to the CDN did since [takeStats] was last asked: how
  // many, how they ended, how long each waited for its first byte.
  var _stats = RipperLinkStats._();
  int _transferSeq = 0;
  final _awaitingFirstByte = <int, int>{};
  int _inFlight = 0;
  int _silentSince = 0;

  /// Since when pieces have been asked for and failed with nothing coming
  /// in between, and when the last of them failed: the link gone, for
  /// [tuner], once it is back. To the last failure, not to the first byte
  /// after it: a piece that failed with nothing asked for afterwards (a
  /// video made ready and left waiting) is not the link gone for as long
  /// as nothing was asked.
  int? _troubleSince;
  int _troubleLast = 0;

  /// The downloader's account of a transfer (a piece asked of a node):
  /// `start` (answered with the id its later events carry), `progress` at
  /// every read, then `done`, `error`, or `cancel` for a copy cut off.
  Object? _noteTransfer(Map<String, Object?> event) {
    final now = _timingClock.elapsedMilliseconds;
    switch (event['phase']) {
      case 'start':
        final id = ++_transferSeq;
        _stats.requests++;
        if (event['url'] case final Uri url) _transferHost[id] = url.host;
        _awaitingFirstByte[id] = now;
        if (_inFlight++ == 0) _silentSince = now;
        return id;
      case 'progress':
        if (_troubleSince case final since?) {
          _troubleSince = null;
          tuner?.noteOutage(Duration(milliseconds: _troubleLast - since));
        }
        _bytesAt = now;
        final bytes = (event['bytes'] as int?) ?? 0;
        _stats.bytes += bytes;
        if (_transferHost[event['id']] case final host?) {
          _hostBytes[host] = (_hostBytes[host] ?? 0) + bytes;
        }
        if (_awaitingFirstByte.remove(event['id']) case final asked?) {
          if (_stats.firstByteMs.length < RipperLinkStats._kept) {
            _stats.firstByteMs.add(now - asked);
          }
          tuner?.noteFirstByte(now - asked);
        }
        if (now - _silentSince > _stats.longestSilenceMs) {
          _stats.longestSilenceMs = now - _silentSince;
        }
        _silentSince = now;
      case 'done' || 'error' || 'cancel':
        _transferHost.remove(event['id']);
        final asked = _awaitingFirstByte.remove(event['id']);
        if (_inFlight > 0) _inFlight--;
        switch (event['phase']) {
          case 'cancel':
            _stats.canceled++;
          case 'error':
            _stats.failed++;
            if (errorName(event['error']) == 'TimeoutError') {
              _stats.timedOut++;
              tuner?.noteTimeout();
            }
            // Gone since it was asked for, or since the last byte of any
            // piece if that was later: not while another piece came in.
            _troubleSince ??= max(asked ?? now, _bytesAt ?? 0);
            _troubleLast = now;
        }
    }
    return null;
  }

  final _transferHost = <int, String>{};
  final _hostBytes = <String, int>{};

  /// The nodes this proxy's bytes came from, the one that brought most
  /// first: the ones the next video's requests are likely to go to, for an
  /// app that keeps connections to them open meanwhile (its 弱网模式, where
  /// opening one is two round trips of a second each).
  List<String> get hostsUsed =>
      _hostBytes.keys.toList()
        ..sort((a, b) => _hostBytes[b]!.compareTo(_hostBytes[a]!));

  /// [close] was called.
  bool get isClosed => _closed;

  /// What the requests to the CDN did since this was last asked (see
  /// [RipperLinkStats]), for the app's record of a flight.
  RipperLinkStats takeStats() {
    final stats = _stats;
    _stats = RipperLinkStats._();
    return stats;
  }

  /// How long ago bytes of a track last came from a CDN; null while none
  /// have. Tells a link that is gone (nothing comes, whatever is asked)
  /// from one that is slow: the app's 弱网模式 gives the picture up for the
  /// second, and waits out the first, through which the sound would not
  /// come either.
  Duration? get sinceBytes => switch (_bytesAt) {
    final at? => Duration(milliseconds: _timingClock.elapsedMilliseconds - at),
    null => null,
  };

  // ---------------------------------------------------------------------
  // What a start's requests took, for [onTrace].

  final _timings = <_Timing>[];
  final _timingClock = Stopwatch()..start();
  static const _timingsKept = 512;

  /// [inner], each request timed while [onTrace] is set: when it went out,
  /// when its answer began and when its last byte came.
  RipperFetch _timed(RipperFetch inner) => (url, request) {
    if (onTrace == null || _timings.length >= _timingsKept) {
      return inner(url, request);
    }
    final timing = _Timing(
      url.pathSegments.isEmpty ? '' : url.pathSegments.last,
      url.host,
      request.start,
      request.end,
      _timingClock.elapsedMilliseconds,
    );
    _timings.add(timing);
    return inner(url, request).then(
      (response) {
        timing
          ..answeredAt = _timingClock.elapsedMilliseconds
          ..status = response.status;
        return response.withBody(
          _TimedBody(response.body, timing, _timingClock),
        );
      },
      onError: (Object error, StackTrace stack) {
        timing.fail(error, _timingClock.elapsedMilliseconds);
        Error.throwWithStackTrace(error, stack);
      },
    );
  };

  /// A head that took this long is noted with its requests.
  static const _slowHeadMs = 1000;

  /// One note on the requests for [track]'s head, asked for at [askedAt]
  /// with [from] requests timed before it: which nodes were asked, when,
  /// and what each had done by now. A start's log showed both heads 3.7 s
  /// after they were asked for, every request after them answered within
  /// 0.13 s, and nothing told what the heads had waited on: a node that
  /// did not answer, nodes that failed one round after the other, or a
  /// request that went out late.
  void _traceHead(_Track track, int askedAt, int from, {required bool got}) {
    final trace = onTrace;
    if (trace == null) return;
    final now = _timingClock.elapsedMilliseconds;
    if (got && now - askedAt < _slowHeadMs) return;
    final made = [
      for (final t in _timings.skip(from))
        if (t.start == 0 &&
            t.end == _probeBytes - 1 &&
            // A relay's address ends in a name of its own.
            (t.file == track.file ||
                !_tracks.values.any((other) => other.file == t.file)))
          t,
    ];
    String did(_Timing t) {
      final sent = '${t.host} 第 ${t.sentAt - askedAt}ms 发出，';
      if (t.failedAt case final at?) {
        final error = t.error;
        final why = error is RipperError ? error.message : '$error';
        return '$sent${at - t.sentAt}ms 后断了'
            '（${why.length > 60 ? '${why.substring(0, 60)}…' : why}）';
      }
      final answered = t.answeredAt;
      if (answered == null) return '$sent${now - t.sentAt}ms 没有回应';
      return '$sent${answered - t.sentAt}ms 回应'
          '${t.status == 206 || t.status == 200 ? '' : ' ${t.status}'}，'
          '${switch (t.doneAt) {
            final at? => '${at - t.sentAt}ms 下完',
            null => '没下完',
          }}';
    }

    trace(
      '${track.kind} 开头${got ? '' : '没取到，'}用了 ${now - askedAt}ms，'
      '请求 ${made.length} 个'
      '${made.isEmpty ? '' : '：${made.take(8).map(did).join('；')}'}',
    );
  }

  /// One note on the requests that made [window], [track]'s first: a start
  /// showed a megabyte take two seconds and more with every connection
  /// free, and nothing told whether the requests went out late (the pieces
  /// wait for the window's first 64 KiB), waited long for their answers
  /// (connections to open, a node fetching what it does not hold) or came
  /// in slowly.
  void _traceRequests(_Track track, RipperPiece window) {
    final trace = onTrace;
    if (trace == null) return;
    final made = [
      for (final t in _timings)
        if (t.file == track.file &&
            t.start >= window.start &&
            t.end <= window.end)
          t,
    ];
    if (made.isEmpty) return;
    String three(List<int> values) {
      if (values.isEmpty) return '-';
      values.sort();
      return '${values.first}/${values[values.length ~/ 2]}/${values.last}';
    }

    final sent = [for (final t in made) t.sentAt]..sort();
    final sizes = [for (final t in made) (t.end - t.start + 1) ~/ 1024]..sort();
    final unfinished = made.where((t) => t.doneAt == null).length;
    trace(
      '${track.kind} 第一个窗口的请求 ${made.length} 个、'
      '${{for (final t in made) t.host}.length} 个节点，'
      '${sizes.first}–${sizes.last} KiB；'
      '最晚的比第一个晚 ${sent.last - sent.first}ms 发出；'
      '等到回应 最快/中位/最慢 '
      '${three([
        for (final t in made)
          if (t.answeredAt case final at?) at - t.sentAt,
      ])}ms；'
      '下完 ${three([
        for (final t in made)
          if (t.doneAt case final at?) at - t.sentAt,
      ])}ms'
      '${unfinished == 0 ? '' : '；没下完 $unfinished 个'}',
    );
  }

  final bool overseas;
  final List<String> customHosts;

  /// The automatic mode: with mainland nodes ([overseas] false), a start
  /// (the head and the first window of a request) races the overseas nodes
  /// too (see RipperCdnResolver.boost). Not with custom nodes.
  final bool overseasStart;
  final RipperAutoConcurrency? autoConcurrency;
  final String userAgent;
  final String referer;

  /// Whether [register] starts fetching each track's head (its length and
  /// first 64 KiB) at once, before mpv asks for it.
  final bool prefetchHeads;

  /// A link like an airliner's satellite Wi-Fi (the app's 弱网模式): the
  /// downloader's timings for one ([RipperDownloadSettings.slowLink], which
  /// says what was measured there), and windows of its own: a quarter the
  /// size at a start, then as much as its connections bring in some
  /// seconds ([slowWindowBytes]). No automatic thread count with it.
  final bool slowLink;

  /// What was downloaded is kept here too, and a request for bytes that
  /// are in it gets them from it: it outlasts this proxy, so a file opened
  /// again, or a quality gone back to, starts with what was downloaded for
  /// it before (see byte_store.dart). Null: nothing is kept.
  final RipperByteStore? store;

  /// How much mpv was given from [store] and not downloaded again.
  int reusedBytes = 0;

  /// Playback is at [position]: what [store] keeps from before it goes (a
  /// quarter of a minute is left, for a seek a little back).
  void played(Duration position) {
    final store = this.store;
    if (store == null || _closed) return;
    final from = position - const Duration(seconds: 15);
    if (from <= Duration.zero) return;
    for (final track in _tracks.values) {
      // A head the request fetched for itself is in the store alone.
      track.head ??= store.head(track.file)?.bytes;
      final index = track.index;
      if (index == null || index.offsets.isEmpty) continue;
      store.played(track.file, index.offsets[index.at(from)]);
    }
  }

  /// Sets a slow link's timings and connections by what the link does, and
  /// is told what this proxy's requests see of it (RipperLinkTuner). The
  /// app's one, shared by the proxies of the videos it plays.
  final RipperLinkTuner? tuner;
  final RipperDownloadSettings _settings;
  late final RipperDownloader _downloader;

  /// The connection limit in force (the automatic count when it is on).
  int get concurrency => _downloader.concurrency;

  /// A client for proxies to share ([BtrRangeProxy.new]'s `client`): the
  /// CDN nodes are the same few for every video, and a proxy of its own per
  /// video opened every connection anew, DNS, TCP and TLS, before the first
  /// byte of each: a second or more to a distant CDN, at every start. Kept
  /// alive between videos, the next start's requests go out at once.
  static HttpClient newClient({Duration idleTimeout = _idleKeep}) =>
      HttpClient()
        ..autoUncompress = false
        // Upstream's first-byte timeout covers connecting as well.
        ..connectionTimeout = connectTimeout(slowLink: false)
        ..idleTimeout = idleTimeout;

  /// How long a client of [newClient] may take to connect: upstream's
  /// first-byte timeout, and a slow link's ([slowLink]), where a connection
  /// is three or four round trips of 0.6 s and more, each packet of them
  /// sent again after one, two and four seconds when it is lost. Set on the
  /// client a proxy is given (HttpClient.connectionTimeout).
  static Duration connectTimeout({required bool slowLink}) =>
      Duration(milliseconds: slowLink ? 15000 : 5500);

  /// A CDN keeps an idle connection for about a minute.
  static const _idleKeep = Duration(seconds: 60);

  final HttpClient _client;

  /// A client given to the proxy is the caller's: closing the proxy aborts
  /// its own requests only.
  final bool _ownsClient;

  // One ban list for every track of the video, like upstream's options.cdnBans.
  final _bans = RipperBanList();
  final _tracks = <String, _Track>{};
  final _jobs = <RipperAbortController>{};

  // Every GET being served, and since when it has been waiting for mpv to
  // take the bytes it was handed (null while it is not).
  final _handedOver = <RipperAbortController, DateTime?>{};

  /// Whether mpv has stopped reading: every request being served has been
  /// waiting at least [_idleAfter] for mpv to take its bytes, which mpv does
  /// once its cache is full (the counterpart of mpv's demuxer-cache-idle).
  /// Free to read on the UI thread: a synchronous mpv property read waits for
  /// mpv's core and freezes the whole app while that is busy.
  bool get playerIdle {
    if (_handedOver.isEmpty) return false;
    final now = DateTime.now();
    return _handedOver.values.every(
      (since) => since != null && now.difference(since) >= _idleAfter,
    );
  }

  static const _idleAfter = Duration(milliseconds: 250);

  // Below the 30 to 50 of the window mpv is waiting for: the next window
  // only takes the connections the current one leaves free.
  static const _aheadPriority = 20;

  /// The most windows a request downloads ahead of the one mpv is taking.
  ///
  /// One ahead (2 MB of video) left a fast reader waiting: a window's
  /// pieces, about 400 KiB each once the connections are fast, made five
  /// requests, and each window waited for its slowest piece, so a few of
  /// the connections ran at a time. Measured from abroad, a reader taking
  /// everything got 15 MB/s from Bilibili's overseas nodes with one ahead
  /// and 47–56 MB/s with up to eight (the network's 50–65 MB/s), from the
  /// mainland nodes 5 and 14 MB/s; on a phone, mpv got 2–3 MB/s at 3x of a
  /// 4K video and stalled.
  ///
  /// How many is up to the reader (see [_serve]): twice as many each time
  /// mpv takes a window that has not finished arriving (it is waiting on
  /// the download), one fewer each time it takes one that has. Playing at
  /// its normal speed mpv takes windows long done, and one ahead is all a
  /// seek throws away.
  int maxAheadWindows = 8;
  bool _closed = false;

  /// Startup diagnostics: short notes on a track's requests and first bytes,
  /// while set. No addresses.
  void Function(String note)? onTrace;

  /// The video track's download speed in kbit/s, as windows are handed to
  /// mpv (see [RipperSpeedMeter]). [sustained]: measured while mpv waited on
  /// the download, what the connection does; otherwise one window's own
  /// speed, the least it does.
  void Function(int kbps, {required bool sustained})? onSpeed;

  /// What is being measured for [onSpeed] is let go: the app left the
  /// foreground or came back, and a download that stood still with it is
  /// not the connection's doing.
  void breakSpeedRuns() => _speedEpoch++;
  int _speedEpoch = 0;

  /// A request of mpv's that could not be served to its end: mpv sees its
  /// stream cut short ("Stream ends prematurely") or a 502, and nothing
  /// said why. Which track, how far it got and the error, without addresses.
  void Function(String note)? onGaveUp;

  /// [error] for a log: its kind, an HTTP status if a node gave one, and
  /// its words with any address taken out (they are signed).
  static String _reason(Object error) {
    final status = errorStatus(error);
    final words = (error is RipperError ? error.message : '$error')
        .replaceAll(RegExp(r'https?://[^\s,]+'), '（地址）')
        .replaceAll('\n', ' ');
    return '${errorName(error)}'
        '${status == null ? '' : ' HTTP $status'} '
        '${words.length > 160 ? words.substring(0, 160) : words}';
  }

  HttpServer? _server;
  int? _port;
  final String _token = List.generate(
    24,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  bool get _custom =>
      customHosts.any((host) => RipperCdnResolver.normalizeHost(host) != null);

  /// [newSession] false for a proxy made ahead of its video (the next in a
  /// list, while the one before still plays): [beginSession] once it is
  /// played.
  Future<void> start({bool newSession = true}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      throw StateError('Download session closed');
    }
    // A new video is a new playback session.
    if (newSession) beginSession();
    _listen(server);
  }

  void beginSession() => autoConcurrency?.newSession();

  void _listen(HttpServer server) {
    _server = server;
    _port = server.port;
    // A transport that goes away can also fail a close(); every request
    // cleans up after itself, so none of that reaches the app's zone. A
    // listening socket taken back by the system ends the stream with an
    // error: [revive] listens again.
    server.listen(
      (request) => _serve(request).ignore(),
      onError: (Object _) {},
    );
  }

  /// iOS may take back a suspended app's listening sockets (Apple TN2277).
  /// Back in the foreground, mpv's connections to this server are refused,
  /// and every retry of the same address fails, after mpv has played what it
  /// had buffered. This checks that the server still takes connections and,
  /// if it does not, listens again on the same port: the addresses mpv holds
  /// go on working, with every track's state (its file length, nodes, bans).
  /// [ProxyRevival.failed] when the port could not be had again; the caller
  /// then reloads, and [reviveError] says why.
  ///
  /// The old socket is closed first, and closed through: Dart closes a
  /// socket asynchronously, and a bind made before that is done found the
  /// port still in use, now and then (a log showed one return relisten and a
  /// later one fail). The bind is tried a few times over a second besides.
  Future<ProxyRevival> revive() async {
    final port = _port;
    if (_closed || port == null) return ProxyRevival.failed;
    if (await _answers(port)) return ProxyRevival.alive;
    final old = _server;
    _server = null;
    if (old != null) {
      try {
        await old.close(force: true).timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
    Object? error;
    for (var attempt = 0; attempt < _bindAttempts; attempt++) {
      if (attempt > 0) await Future<void>.delayed(_bindRetryDelay);
      if (_closed) return ProxyRevival.failed;
      try {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        if (_closed) {
          await server.close(force: true);
          return ProxyRevival.failed;
        }
        _listen(server);
        reviveError = null;
        return ProxyRevival.relistened;
      } catch (e) {
        error = e;
      }
    }
    reviveError = '$error';
    return ProxyRevival.failed;
  }

  /// Why the last [revive] could not listen again, for the logs.
  String? reviveError;

  static const _bindAttempts = 5;
  static const _bindRetryDelay = Duration(milliseconds: 250);

  /// Whether this server answers on [port]: an answer to a path only it
  /// knows (its token's), not just a connection, which anything listening
  /// on the port would take.
  Future<bool> _answers(int port) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 500);
    try {
      final request = await client.get('127.0.0.1', port, _alivePath);
      final response = await request.close().timeout(
        const Duration(seconds: 1),
      );
      response.listen(null).cancel().ignore();
      return response.statusCode == HttpStatus.noContent;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  String get _alivePath => '/$_token/alive';

  /// For tests: what iOS does to a suspended app's listening socket.
  Future<void> debugDropListener() async => _server?.close(force: true);

  /// The loopback URL that serves the track whose addresses are [urls].
  /// [warmBytes]: that much after the head downloads too, in the windows
  /// mpv's first request will take, before it asks (a video made ready
  /// ahead of time). At least the first window when above 0.
  /// [startAt]: where playback will start (a video resumed from the
  /// history): the windows there download as soon as the head is in (see
  /// [_warmAtStart]).
  /// [lazy]: nothing of it is fetched until it is asked for or made ready
  /// ([prepareSwitch]): another quality of the video, which may never play.
  String register(
    Iterable<String> urls, {
    bool isAudio = false,
    int warmBytes = 0,
    Duration? startAt,
    bool lazy = false,
  }) {
    final originals = urls
        .map(Uri.parse)
        .where(RipperCdnResolver.supports)
        .toList();
    return registerCandidates(
      RipperCdnResolver.candidates(
        urls,
        overseas: overseas,
        customHosts: customHosts,
      ),
      originals: originals,
      boost: overseasStart && !overseas && !_custom
          ? RipperCdnResolver.boostCandidates(urls)
          : const [],
      isAudio: isAudio,
      warmBytes: warmBytes,
      startAt: startAt,
      lazy: lazy,
    );
  }

  /// [register] with the candidate list given (the loopback tests use it).
  String registerCandidates(
    List<Uri> urls, {
    List<Uri>? originals,
    List<Uri> boost = const [],
    bool isAudio = false,
    int warmBytes = 0,
    Duration? startAt,
    bool lazy = false,
  }) {
    if (_closed || _server == null || urls.isEmpty) {
      throw StateError('No download session or media candidates');
    }
    final id = '/$_token/${_tracks.length}';
    final track = _tracks[id] = _Track(
      RipperCdnResolverAdapter(
        RipperCdnResolver(
          urls,
          bans: _bans,
          overseas: overseas,
          custom: _custom,
          boost: boost,
          originals: originals,
        ),
      ),
      isAudio ? 'audio' : 'video',
      urls.first.pathSegments.isEmpty ? '' : urls.first.pathSegments.last,
    );
    final resume = startAt != null && startAt > Duration.zero ? startAt : null;
    if (resume != null && !isAudio) _resumeKey = Completer<Duration?>();
    // Its head kept from a time before (a quality that played, the file
    // opened again): no round trip for it, and its index is known at once.
    final kept = store?.head(track.file);
    if (kept != null) {
      track
        ..head = kept.bytes
        ..total = kept.total;
    }
    if (!lazy && (prefetchHeads || warmBytes > 0 || resume != null)) {
      if (kept != null) {
        _afterHead(track, warmBytes: warmBytes, startAt: resume);
      } else {
        _prefetchHead(track, warmBytes: warmBytes, startAt: resume);
      }
    }
    return 'http://127.0.0.1:$_port$id';
  }

  /// Makes the video track at [url] (one [register]ed here, another
  /// quality of the video playing) ready to take over at [at]: its head,
  /// and the windows mpv will ask of it there, as for a start away from the
  /// beginning ([_warmAtStart]). The audio's windows there too: mpv reads
  /// every track anew from that time when one is changed (a "refresh
  /// seek", which drops what it had buffered), and audio that had to come
  /// from a CDN again would stop the sound the change is meant to spare.
  ///
  /// Completes when what the video starts on is in, or after [wait]: true
  /// if the track can be changed to (its head is there), false if not.
  Future<bool> prepareSwitch(
    String url,
    Duration at, {
    Duration wait = const Duration(seconds: 5),
  }) async {
    final track = _tracks[Uri.parse(url).path];
    if (_closed || track == null || track.kind != 'video') return false;
    final clock = Stopwatch()..start();
    // The audio starts where the video's keyframe is, as at a start.
    _resumeKey = Completer<Duration?>();
    for (final audio in _tracks.values) {
      if (audio.kind == 'audio' && audio.head != null) {
        unawaited(
          _warmAtStart(audio, at).then((_) {}, onError: (Object _) {}),
        );
      }
    }
    if (track.head == null) {
      _prefetchHead(track, startAt: at);
      try {
        await track.headLoad?.timeout(wait);
      } catch (_) {}
      if (_closed || track.head == null) {
        _tellResumeKey(null);
        return false;
      }
    } else {
      // Played before, or made ready before: only the windows.
      try {
        await _warmAtStart(track, at);
      } catch (_) {
        _tellResumeKey(null);
      }
    }
    // All but the last, which is the one after where it starts.
    final windows = List.of(track.warm);
    if (windows.length > 1) windows.removeLast();
    final left = wait - clock.elapsed;
    if (windows.isNotEmpty && left > Duration.zero) {
      await Future.wait([
        for (final window in windows)
          window._done.then((_) {}, onError: (Object _) {}),
      ]).timeout(left, onTimeout: () => const []);
    }
    return !_closed;
  }

  /// mpv opens an EDL's tracks one after the other: the audio only once the
  /// video is open, its probe a few round trips after the video's. A browser's
  /// player asks for both init segments at once; fetching every head here as
  /// soon as the track is known does the same. A failure is forgotten: the
  /// request probes again, and answers 502 if that fails too.
  void _prefetchHead(
    _Track track, {
    int warmBytes = 0,
    Duration? startAt,
  }) {
    final job = RipperAbortController();
    _jobs.add(job);
    track.headLoad = _probe(track, job.signal, fromStart: true)
        .then<void>(
          (bytes) {
            track.head = bytes;
            onTrace?.call('${track.kind} 开头已取到');
            _afterHead(track, warmBytes: warmBytes, startAt: startAt);
          },
          onError: (Object _) => onTrace?.call('${track.kind} 提前取开头失败'),
        )
        .whenComplete(() => _jobs.remove(job));
  }

  /// With [track]'s head in: the windows mpv will ask for first download.
  void _afterHead(_Track track, {int warmBytes = 0, Duration? startAt}) {
    void fromHead() {
      if (warmBytes > 0) _warmWindows(track, warmBytes);
    }

    if (startAt == null) return fromHead();
    // Not waited for: the head is there for mpv's first request while the
    // audio waits for the video's keyframe time.
    unawaited(
      _warmAtStart(track, startAt).then(
        (warmed) {
          if (!warmed) fromHead();
        },
        onError: (Object _) {},
      ),
    );
  }

  /// The windows mpv's first request takes after the head (see [_serve]),
  /// [bytes] of them (one at least), downloaded now and kept until then.
  /// Logs showed a start's head and first window take two to five seconds
  /// between them on a distant CDN, and a start from the first window alone
  /// wait half a second a moment later, for the next.
  void _warmWindows(_Track track, int bytes, {int? at}) {
    final total = track.total;
    final head = track.head;
    if (_closed || total == null || head == null || head.length >= total) {
      return;
    }
    var from = at ?? head.length;
    // Kept from a time before: the request takes it from there.
    if (store?.has(track.file, from) ?? false) return;
    final last = min(total - 1, from + bytes - 1);
    var first = true;
    var size = 0;
    final pieces = <RipperPiece>[];
    do {
      size = _windowBytes(kind: track.kind, first: first, before: size);
      pieces.add(RipperPiece(0, from, min(total - 1, from + size - 1)));
      from += size;
      first = false;
    } while (from <= last);
    _warmPieces(track, pieces);
  }

  /// [pieces], in file order, each downloaded now as a window and kept for
  /// the request that asks from its first byte ([_takeWarm]).
  void _warmPieces(_Track track, List<RipperPiece> pieces) {
    if (_closed || pieces.isEmpty) return;
    final job = RipperAbortController();
    _jobs.add(job);
    final windows = [
      for (final (i, piece) in pieces.indexed)
        _window(
          track,
          piece,
          job.signal,
          startup: i == 0,
          priority: i == 0 ? null : _aheadPriority,
        ),
    ];
    track.warm
      ..clear()
      ..addAll(windows);
    Future.wait(windows.map((window) => window._done))
        .then(
          (_) => onTrace?.call(
            '${track.kind} 提前下好 ${windows.length} 个窗口 '
            '${windows.fold<int>(0, (sum, w) => sum + w.piece.length) ~/ 1024} KiB',
          ),
          onError: (Object _) {},
        )
        .whenComplete(() => _jobs.remove(job));
  }

  /// A start away from the beginning: mpv reads the head, then seeks to
  /// the fragment that holds [startAt] and asks from there, one track after
  /// the other. Logs of videos resumed from the history showed that second
  /// request after the head, the audio's another second later, and the
  /// start taking 3.7 to 7.6 s against 1.5 s from the beginning. The
  /// fragment is found in the head's index (sidx), and its first windows
  /// download for both tracks at once, as the head comes in. True if they
  /// do.
  ///
  /// Which fragment mpv asks for, as later logs showed (7 of 24 such
  /// downloads were at the wrong place, the request a fragment earlier):
  /// - The video: the one holding [startAt], or the one before when
  ///   [startAt] is at its very start. A keyframe's time is a few frames
  ///   past its fragment's (the pictures after it shown before it), a start
  ///   at a whole second on the fragment's edge is before that, and the
  ///   keyframe at or before the start is then the last one's. Which of the
  ///   two cannot be told from the index: that close to the edge, the
  ///   fragment before downloads too, as a window of its own.
  /// - The audio: not the fragment holding [startAt]. mpv seeks the video
  ///   first, then the audio to the time of the keyframe it found, up to a
  ///   fragment of video earlier: the fragments from that time to
  ///   [startAt], each a window of its own.
  Future<bool> _warmAtStart(_Track track, Duration startAt) async {
    final head = track.head;
    final total = track.total;
    final isVideo = track.kind == 'video';
    final index = head == null || total == null ? null : sidxIndex(head);
    if (head == null || total == null || index == null) {
      if (isVideo) _tellResumeKey(null);
      return false;
    }
    final target = index.at(startAt);
    final pieces = <RipperPiece>[];
    RipperPiece fragment(int i) =>
        RipperPiece(0, index.offsets[i], index.offsets[i] + index.sizes[i] - 1);
    if (isVideo) {
      final near = target > 0 && startAt - index.start(target) < _fragmentEdge;
      // Told to the audio: the earliest keyframe the video may start on.
      _tellResumeKey(index.start(near ? target - 1 : target));
      if (near && index.sizes[target - 1] <= _edgeFragmentBytes) {
        pieces.add(fragment(target - 1));
      }
    } else {
      // The video's head comes in about when this one does (on a slow
      // link, one of two that share it: seconds apart).
      final key = await _resumeKey?.future.timeout(
        Duration(milliseconds: slowLink ? 5000 : 800),
        onTimeout: () => null,
      );
      if (_closed || !identical(track.head, head)) return false;
      var from = key == null ? target : min(target, index.at(key));
      // On an edge of its own: a fragment more is a tenth of a megabyte.
      if (from > 0 && (key ?? startAt) - index.start(from) < _fragmentEdge) {
        from--;
      }
      for (var i = from; i < target; i++) {
        pieces.add(fragment(i));
      }
    }
    final at = index.offsets[target];
    if (at < head.length || at >= total) return false;
    // A fragment that begins in the head (the file's first) is not one a
    // request starts at.
    pieces.removeWhere((p) => p.start < head.length);
    onTrace?.call(
      '${track.kind} 从 ${startAt.inSeconds} 秒开始：先下载字节 $at 起的窗口'
      '${pieces.isEmpty ? '' : '，和前面 ${pieces.length} 个分片（字节 ${pieces.first.start} 起）'}',
    );
    // Kept from a time before (the file opened again where it was): the
    // request takes it from there, and windows follow where that ends.
    if (store?.has(track.file, at) ?? false) {
      onTrace?.call('${track.kind} 从 ${startAt.inSeconds} 秒开始：字节 $at 起是存下的');
      return true;
    }
    var from = at;
    var size = 0;
    for (final first in const [true, false]) {
      if (from >= total) break;
      size = _windowBytes(kind: track.kind, first: first, before: size);
      pieces.add(RipperPiece(0, from, min(total - 1, from + size - 1)));
      from += size;
    }
    track.warmForStart = true;
    _warmPieces(track, pieces);
    return true;
  }

  /// A seek outside mpv's cache: it asks the video from the fragment with
  /// the keyframe before the target, reads that keyframe, and only then
  /// seeks the audio, to the keyframe's time. Logs of such seeks showed the
  /// audio's request half a second to a second after the video's, and its
  /// first bytes half a second after that, the spinner waiting for them.
  /// The video's request tells where the audio's will be (the fragment of
  /// the video's index that [start] is in gives the time, the audio's index
  /// the byte): its first windows download as the video's do.
  void _warmAudioAtSeek(_Track video, int start) {
    final fragments = video.index;
    final fragment = fragments?.holding(start);
    if (fragments == null || fragment == null) return;
    final key = fragments.start(fragment);
    for (final audio in _tracks.values) {
      final index = audio.index;
      final head = audio.head;
      final total = audio.total;
      if (audio.kind != 'audio' ||
          index == null ||
          head == null ||
          total == null) {
        continue;
      }
      final target = index.at(key);
      final at = index.offsets[target];
      if (at < head.length || at >= total) continue;
      // There already: a start away from the beginning ([_warmAtStart]).
      if (audio.warm.any((w) => !w.failed && w.piece.start == at)) continue;
      final pieces = <RipperPiece>[];
      // On an edge, the fragment before too (as in [_warmAtStart]).
      if (target > 0 &&
          key - index.start(target) < _fragmentEdge &&
          index.offsets[target - 1] >= head.length) {
        pieces.add(
          RipperPiece(0, index.offsets[target - 1], at - 1),
        );
      }
      var from = at;
      var size = 0;
      for (final first in const [true, false]) {
        if (from >= total) break;
        size = _windowBytes(kind: audio.kind, first: first, before: size);
        pieces.add(RipperPiece(0, from, min(total - 1, from + size - 1)));
        from += size;
      }
      onTrace?.call('audio 随视频跳转：先下载字节 ${pieces.first.start} 起的窗口');
      audio.warmForStart = true;
      _warmPieces(audio, pieces);
    }
  }

  /// How close past a fragment's start a time is taken to be on its edge.
  static const _fragmentEdge = Duration(milliseconds: 250);

  /// The longest fragment downloaded on the chance that the video starts on
  /// the one before ([_warmAtStart]).
  static const _edgeFragmentBytes = 8 * 1024 * 1024;

  /// The time of the keyframe a resumed video starts on, for its audio
  /// ([_warmAtStart]); null if the video's index did not say.
  Completer<Duration?>? _resumeKey;

  void _tellResumeKey(Duration? time) {
    final key = _resumeKey;
    if (key != null && !key.isCompleted) key.complete(time);
  }

  /// The window downloaded ahead that starts at [start] (and ends by
  /// [end]), if there is one. Any other start (mpv asked elsewhere) leaves
  /// none: they are for one run from the head. Windows at a start away from
  /// the beginning ([_warmAtStart]) outlast the reads before them (the
  /// head, read first), and those before [start] are let go: mpv began at a
  /// later one of them.
  _Window? _takeWarm(_Track track, int start, int end) {
    final warm = track.warm;
    if (warm.isEmpty) return null;
    if (track.warmForStart) {
      if (start < warm.first.piece.start) return null;
      while (warm.isNotEmpty && warm.first.piece.start < start) {
        warm.removeAt(0);
      }
      if (warm.isEmpty) return null;
    }
    final window = warm.first;
    if (!window.failed &&
        window.piece.start == start &&
        window.piece.end <= end) {
      return warm.removeAt(0);
    }
    warm.clear();
    return null;
  }

  // What a request is given from [store] at a time: mpv takes it as one
  // window, and the next (kept too, or downloading meanwhile) follows.
  static const _storedWindowBytes = 1024 * 1024;

  /// [track]'s bytes from [start] that [store] keeps, as a window that has
  /// all arrived; null if the one at [start] is not there.
  _Window? _takeStored(_Track track, int start, int end) {
    final total = track.total;
    if (total == null) return null;
    final chunks = store?.take(
      track.file,
      total,
      start,
      end,
      most: _storedWindowBytes,
    );
    if (chunks == null || chunks.isEmpty) return null;
    final length = chunks.fold(0, (sum, chunk) => sum + chunk.length);
    reusedBytes += length;
    return _Window.stored(RipperPiece(0, start, start + length - 1), chunks);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final job in _jobs.toList()) {
      job.abort(RipperError.abort('加速任务已停止'));
    }
    _downloader.dispose();
    // Nothing is downloading for this player any more.
    autoConcurrency?.demand(0, concurrency, 0);
    if (_ownsClient) _client.close(force: true);
    unawaited(_server?.close(force: true));
    _tracks.clear();
  }

  // ---------------------------------------------------------------------
  // Windows: how an open-ended mpv request becomes downloadRange calls.

  // The first bytes of a track, raced on three nodes like upstream's
  // init/index request. Every Bilibili media file is far longer.
  static const _probeBytes = 64 * 1024;

  /// How much of the file the next downloadRange covers. Upstream downloads
  /// one DASH segment per call, a few seconds of media, and the player asks
  /// for the next one when it is done; these windows play that part.
  /// - A window is one call: its pieces run in parallel, and the next window
  ///   starts when this one has been handed to mpv. mpv's own cache plays
  ///   on across the gap, as the browser's buffer does between segments.
  /// - A request's first window starts playback (upstream's startup range:
  ///   a raced head, then pieces), so it is kept short.
  /// - Upstream hands over whole pieces only. An audio window is about as
  ///   long as a Bilibili audio segment, so the audio does not wait for one
  ///   large piece that shares the link with the video (fork issue #5:
  ///   playback stopped two seconds in, once the head's audio ran out).
  /// - On a slow link ([slowLink]) a quarter of that, the audio's half. A
  ///   window's pieces are as many as it has connections, each handed over
  ///   whole: of 4 connections the video has 2, and its first megabyte was
  ///   two pieces of 480 KiB, the first picture in the first of them,
  ///   complete after ten seconds and more at the 50 KiB/s such a link
  ///   gives a connection. A quarter of a megabyte is 7 s of the lowest
  ///   quality, and its first piece is there in two.
  static int windowBytes({
    required String kind,
    required bool first,
    bool slowLink = false,
  }) => switch ((kind, first)) {
    // More than the head's 64 KiB: a window no longer than that is not
    // taken for one the next request carries on from (see [_serve]).
    ('audio', true) => (slowLink ? 96 : 128) * 1024,
    ('audio', false) => (slowLink ? 128 : 256) * 1024,
    (_, true) => (slowLink ? 256 : 1024) * 1024,
    (_, false) => (slowLink ? 512 : 2048) * 1024,
  };

  /// The most a slow link's window is, picture and sound, and the most of
  /// them a request downloads ahead ([maxAheadWindows] at most).
  static const _slowMostVideoWindow = 4 * 1024 * 1024;
  static const _slowMostAudioWindow = 512 * 1024;
  static const _slowMostAhead = 4;

  /// A slow link's window after a request's first, for pieces of [piece]
  /// bytes (RipperDownloader.pieceBytes) on [connections] connections: no
  /// less than [windowBytes]'s.
  ///
  /// The picture's is a piece for every connection: each connection then
  /// has one request that lasts as long as a piece is meant to, where a
  /// window of half a megabyte in four made requests of 128 KiB, each a
  /// wait of a round trip and more for two seconds of download. The
  /// sound's is one piece, an eighth of the picture's bytes at the lowest
  /// quality and until then a third of the requests.
  ///
  /// No more than twice [before], the window before it in the same run
  /// (0: none to go by). A piece is handed to the player whole, and after
  /// a start or a seek the player has seconds in hand, not a piece's worth:
  /// the windows of a run are 256 KiB, then half a megabyte as they always
  /// were, and double from there.
  static int slowWindowBytes({
    required String kind,
    required int piece,
    required int connections,
    int before = 0,
  }) {
    final least = windowBytes(kind: kind, first: false, slowLink: true);
    var most = kind == 'audio'
        ? min<int>(_slowMostAudioWindow, piece)
        : min<int>(_slowMostVideoWindow, piece * max<int>(1, connections));
    if (before > 0) most = min<int>(most, 2 * before);
    return max<int>(least, most);
  }

  /// [before]: the bytes of the window before this one in the same run of
  /// windows (a slow link's grow from one to the next: [slowWindowBytes]).
  int _windowBytes({
    required String kind,
    required bool first,
    int before = 0,
  }) => slowLink && !first
      ? slowWindowBytes(
          kind: kind,
          piece: _downloader.pieceBytes,
          connections: _downloader.config().concurrency,
          before: before,
        )
      : windowBytes(kind: kind, first: first, slowLink: slowLink);

  /// Upstream's download() of the compatibility mode, for one window, with
  /// every piece checked against the window and the file. [startup] is
  /// upstream's `!following`: a request's first window, unless it carries on
  /// where the track's last one ended (racing the head on every node, copying
  /// each piece early).
  ///
  /// The window downloads at once and keeps its bytes until it is attached
  /// (see _Window), so that the next one can download while mpv takes this
  /// one. Upstream waits for the player to ask for the next segment, which a
  /// browser does while it plays the last; between two windows that wait
  /// left every connection idle and the next window a round trip behind,
  /// too slow for fast playback on a distant CDN.
  _Window _window(
    _Track track,
    RipperPiece window,
    RipperAbortSignal signal, {
    required bool startup,
    num? priority,
  }) {
    final result = _Window(window)
      ..startedAt = _timingClock.elapsedMilliseconds;
    var received = 0;
    int? total;
    Future<void> run() async {
      final range = await _downloader.downloadRange(
        window,
        track.resolver,
        RipperRangeOptions(
          signal: signal,
          kind: track.kind,
          startup: startup,
          priority: priority,
          onStartupScheduled: result._markScheduled,
          onOrderedChunk: (bytes, piece, fileTotal) {
            if (signal.aborted) throw abortError(signal.reason);
            if (piece.start != window.start + received ||
                bytes.length != piece.length ||
                fileTotal == null ||
                fileTotal <= window.end ||
                fileTotal != track.total ||
                (total != null && total != fileTotal)) {
              // A length taken from [store] may be what is wrong: not the
              // next time.
              if (fileTotal != track.total) store?.drop(track.file);
              throw RipperError('媒体 Range 校验失败');
            }
            total = fileTotal;
            received += bytes.length;
            store?.put(track.file, fileTotal, piece.start, bytes);
            return result._take(bytes);
          },
        ),
      );
      if (received != window.length || range.total != total) {
        throw RipperError('媒体 Range 长度不符');
      }
    }

    result._done = run();
    // Seen by attach(); a window given up before that must not reach the
    // app's zone as an unhandled error.
    result._done.then(
      (_) => result
        ..complete = true
        ..arrivedAt = _timingClock.elapsedMilliseconds
        .._markScheduled(),
      onError: (Object _) => result
        ..failed = true
        .._markScheduled(),
    );
    // A window that is not a start queues all of its pieces at once.
    if (!startup) result._markScheduled();
    return result;
  }

  /// The file's length, from a short "meta" range. From the file start it
  /// also returns those bytes, so the response's first bytes cost no extra
  /// round trip.
  Future<Uint8List?> _probe(
    _Track track,
    RipperAbortSignal signal, {
    required bool fromStart,
  }) async {
    final askedAt = _timingClock.elapsedMilliseconds;
    final timed = _timings.length;
    final RipperRangeResult result;
    try {
      result = await _downloader.downloadRange(
        RipperPiece(0, 0, fromStart ? _probeBytes - 1 : 0),
        track.resolver,
        RipperRangeOptions(signal: signal, kind: 'meta'),
      );
    } catch (_) {
      if (fromStart && !signal.aborted) {
        _traceHead(track, askedAt, timed, got: false);
      }
      rethrow;
    }
    if (fromStart) _traceHead(track, askedAt, timed, got: true);
    final total = result.total;
    if (total == null) throw RipperError('CDN 没有给出文件长度');
    if (track.total != null && total != track.total) store?.drop(track.file);
    track.total ??= total;
    if (total != track.total) throw RipperError('不同 CDN 返回的文件总长度不一致');
    if (fromStart && result.bytes != null) {
      store?.putHead(track.file, total, result.bytes!);
    }
    return fromStart ? result.bytes : null;
  }

  // ---------------------------------------------------------------------
  // HTTP: mpv's requests.

  Future<void> _serve(HttpRequest request) async {
    if (request.uri.path == _alivePath) {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }
    final track = _tracks[request.uri.path];
    if (track == null || _closed) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final isGet = request.method == 'GET';
    if (!isGet && request.method != 'HEAD') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      await request.response.close();
      return;
    }
    // dart:io never tells a handler that its client went away: writes to a
    // dead connection are dropped or flush() never returns. Own the socket
    // instead, so that mpv closing it (a seek, a demuxer reopen) ends this
    // request's downloads at once.
    final Socket socket;
    try {
      socket = await request.response.detachSocket(writeHeaders: false);
    } catch (_) {
      return;
    }
    final job = RipperAbortController();
    _jobs.add(job);
    void hangUp() => job.abort(RipperError.abort('播放器断开了连接'));
    job.signal.addListener(socket.destroy);
    socket.listen(
      null,
      onError: (Object _) => hangUp(),
      onDone: hangUp,
      cancelOnError: true,
    );
    unawaited(socket.done.then((_) {}, onError: (Object _) => hangUp()));
    if (isGet) {
      // mpv reads a track over one connection. Its next request (a seek, a
      // reopen) arrives before it closes the old one: stop the old one now.
      track.request?.abort(RipperError.abort('播放器换了读取位置'));
      track.request = job;
    }

    var sentHeaders = false;
    void writeHead(int status, int length, [String? contentRange]) {
      socket.add(
        ascii.encode(
          'HTTP/1.1 $status ${_reasons[status]}\r\n'
          'Content-Type: application/octet-stream\r\n'
          'Accept-Ranges: bytes\r\n'
          'Content-Length: $length\r\n'
          '${contentRange == null ? '' : 'Content-Range: $contentRange\r\n'}'
          'Connection: close\r\n'
          '\r\n',
        ),
      );
      sentHeaders = true;
    }

    try {
      final header = request.headers.value(HttpHeaders.rangeHeader);
      if (track.headLoad case final load?) await _race(load, job.signal);
      Uint8List? head = track.head;
      if (track.total == null) {
        head = await _probe(
          track,
          job.signal,
          fromStart: isGet && (header == null || header.startsWith('bytes=0-')),
        );
      }
      final total = track.total!;
      final (start, end) = parseRange(header, total);
      final status = header == null ? HttpStatus.ok : HttpStatus.partialContent;
      final contentRange = header == null ? null : 'bytes $start-$end/$total';
      if (!isGet) {
        writeHead(status, end - start + 1, contentRange);
      } else {
        // mpv asks again only for bytes its cache lacks: upstream's seek
        // outside the buffer, a new start.
        final seeked = track.opened && start != track.warmEnd;
        if (seeked) autoConcurrency?.newSession();
        track.opened = true;
        onTrace?.call('${track.kind} 请求 ${header ?? '整个文件'}');
        if (seeked && track.kind == 'video') _warmAudioAtSeek(track, start);
        var traced = false;
        // mpv let bytes it was handed wait: the window they are of took the
        // time mpv gave it, not the download's.
        var heldBack = false;
        // A slow link's windows are a quarter the size, and so is what a
        // run has to bring before it is a measurement.
        // And its windows are as much as it brings in some seconds
        // ([slowWindowBytes]): when it slows, the one on its way takes a
        // minute, and that is a speed to know, not an app that stood still.
        final meter = track.kind == 'video' && onSpeed != null
            ? RipperSpeedMeter(
                minBytes: (slowLink ? 1 : 2) * 1024 * 1024,
                maxGapMs: slowLink ? 90000 : 30000,
              )
            : null;
        var windows = 0;
        var epoch = _speedEpoch;
        // Headers go out with the first bytes, so a request that fails before
        // any arrive is a 502, not a stream cut short.
        _handedOver[job] = null;
        Future<void> deliver(Uint8List bytes) async {
          if (!sentHeaders) writeHead(status, end - start + 1, contentRange);
          if (!traced) {
            traced = true;
            onTrace?.call('${track.kind} 首批数据 ${bytes.length ~/ 1024} KiB');
          }
          socket.add(bytes);
          // flush() waits once the socket's buffers are full: mpv is not
          // reading (see playerIdle).
          _handedOver[job] = DateTime.now();
          final handedAt = _timingClock.elapsedMilliseconds;
          try {
            await _race(socket.flush(), job.signal);
          } finally {
            if (_handedOver.containsKey(job)) _handedOver[job] = null;
          }
          if (_timingClock.elapsedMilliseconds - handedAt >=
              _idleAfter.inMilliseconds) {
            heldBack = true;
          }
        }

        var cursor = start;
        if (head != null && start == 0) {
          final last = min(end, head.length - 1);
          await deliver(Uint8List.sublistView(head, 0, last + 1));
          cursor = last + 1;
        }
        // One window ahead: it downloads while mpv takes the current one,
        // queued behind it for connections (a lower priority).
        // Short of a window downloaded ahead that starts inside it (mpv
        // began a fragment before the one expected): the next is that one.
        // The window before, for a slow link's, which grow from one to the
        // next ([slowWindowBytes]).
        var before = 0;
        RipperPiece windowAt(int from, {required bool first}) {
          final size = _windowBytes(
            kind: track.kind,
            first: first,
            before: before,
          );
          var last = min(end, from + size - 1);
          if (track.warmForStart && track.warm.isNotEmpty) {
            final ahead = track.warm.first.piece.start;
            if (ahead > from && ahead <= last) last = ahead - 1;
          }
          // And short of bytes kept from a time before.
          final stored = store?.nextAt(track.file, from);
          if (stored != null && stored <= last) last = stored - 1;
          return RipperPiece(0, from, last);
        }

        final ahead = ListQueue<_Window>();
        if (cursor <= end) {
          if (_takeStored(track, cursor, end) case final stored?) {
            onTrace?.call('${track.kind} 用存下的数据，不再下载');
            ahead.add(stored);
          } else if (_takeWarm(track, cursor, end) case final warm?) {
            onTrace?.call('${track.kind} 用提前下好的窗口');
            ahead.add(warm);
          } else {
            final window = windowAt(cursor, first: true);
            ahead.add(
              _window(
                track,
                window,
                job.signal,
                startup: !(track.warmEnd != 0 && window.start == track.warmEnd),
              ),
            );
          }
        }
        var nextAt = ahead.isEmpty ? end + 1 : ahead.last.piece.end + 1;
        if (ahead.isNotEmpty) before = ahead.last.piece.length;
        // A slow link's windows are up to eight times the size they were,
        // and each is held whole until mpv takes it: half as many ahead.
        final mostAhead = slowLink
            ? min(maxAheadWindows, _slowMostAhead)
            : maxAheadWindows;
        var depth = 1;
        while (ahead.isNotEmpty) {
          final current = ahead.removeFirst();
          final next = current.piece.end + 1;
          depth = current.complete
              ? max(1, depth - 1)
              : min(mostAhead, depth * 2);
          // For the meter: taken before it had all arrived, mpv waits on
          // the download; arrived already, only its own speed is known.
          final waited = !current.complete;
          // One kept from before says nothing of the link.
          if (meter != null && !waited && !current.stored) {
            final took = (current.arrivedAt ?? 0) - current.startedAt;
            if (RipperSpeedMeter.burst(
                  current.piece.length,
                  took,
                  least: slowLink ? 256 * 1024 : 1024 * 1024,
                )
                case final kbps?) {
              onSpeed?.call(kbps, sustained: false);
            }
          }
          heldBack = false;
          final attached = current.attach(deliver)..ignore();
          // A start downloads its head first and queues its pieces after it:
          // the next window waits for those, as upstream's prefetch waits for
          // onStartupScheduled, or it would take the connections the first
          // picture needs while the head is on its way.
          await current.scheduled;
          while (ahead.length < depth && nextAt <= end && !job.signal.aborted) {
            if (_takeStored(track, nextAt, end) case final stored?) {
              nextAt = stored.piece.end + 1;
              ahead.add(stored);
              continue;
            }
            if (_takeWarm(track, nextAt, end) case final warm?) {
              nextAt = warm.piece.end + 1;
              before = warm.piece.length;
              ahead.add(warm);
              continue;
            }
            final window = windowAt(nextAt, first: false);
            nextAt = window.end + 1;
            before = window.length;
            // Each further one behind the one before for connections.
            ahead.add(
              _window(
                track,
                window,
                job.signal,
                startup: false,
                priority: _aheadPriority - 6 * ahead.length,
              ),
            );
          }
          try {
            await attached;
          } catch (_) {
            track.warmEnd = 0;
            rethrow;
          }
          if (epoch != _speedEpoch) {
            epoch = _speedEpoch;
            meter?.reset();
          }
          // Not a request's first window: its time is the nodes' answers.
          if (meter?.window(
                current.piece.length,
                waited: waited && windows > 0 && !heldBack,
                now: _timingClock.elapsedMilliseconds,
              )
              case final kbps?) {
            onSpeed?.call(kbps, sustained: true);
          }
          windows++;
          if (current.piece.start == start ||
              (head != null && start == 0 && current.piece.start == cursor)) {
            onTrace?.call(
              '${track.kind} 第一个窗口完成 ${current.piece.length ~/ 1024} KiB',
            );
            _traceRequests(track, current.piece);
          }
          if (track.warmEnd != 0 || current.piece.length > _probeBytes) {
            track.warmEnd = next;
          }
        }
      }
      await _race(socket.close(), job.signal);
    } on FormatException {
      try {
        writeHead(
          HttpStatus.requestedRangeNotSatisfiable,
          0,
          'bytes */${track.total}',
        );
        await _race(socket.close(), job.signal);
      } catch (_) {}
    } catch (error) {
      // A request the proxy gives up, not one mpv ended: said, so that a
      // log tells a node's refusal (addresses past their time) from a
      // network that is gone.
      if (!job.signal.aborted && !_closed) {
        final (refused, other) = _bans.emptyReplies;
        onGaveUp?.call(
          '${track.kind} ${sentHeaders ? '读到一半中断' : '没能开始'}：'
          '${_reason(error)}，节点拒绝 $refused 次、没给数据 $other 次，'
          '$concurrency 线程',
        );
      }
      // Once the headers are out, the reset below shows mpv a stream cut
      // short instead of pretending it completed.
      if (!sentHeaders && !job.signal.aborted) {
        try {
          writeHead(HttpStatus.badGateway, 0);
          await _race(socket.close(), job.signal);
        } catch (_) {}
      }
    } finally {
      job.abort(RipperError.abort('请求已结束'));
      _jobs.remove(job);
      _handedOver.remove(job);
      if (identical(track.request, job)) track.request = null;
    }
  }

  /// [operation], or the abort reason as soon as [signal] aborts.
  static Future<T> _race<T>(Future<T> operation, RipperAbortSignal signal) {
    if (signal.aborted) return Future.error(abortError(signal.reason));
    final result = Completer<T>();
    void onAbort() {
      if (!result.isCompleted) result.completeError(abortError(signal.reason));
    }

    signal.addListener(onAbort);
    operation.then(
      (value) {
        signal.removeListener(onAbort);
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        signal.removeListener(onAbort);
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    return result.future;
  }

  static const _reasons = {
    HttpStatus.ok: 'OK',
    HttpStatus.partialContent: 'Partial Content',
    HttpStatus.requestedRangeNotSatisfiable: 'Range Not Satisfiable',
    HttpStatus.badGateway: 'Bad Gateway',
  };

  /// mpv's Range header against a file of [total] bytes: none, `a-b`, `a-`
  /// or the suffix `-n`. A FormatException means 416.
  static (int, int) parseRange(String? value, int total) {
    if (value == null) return (0, total - 1);
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(value);
    if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) {
      throw const FormatException('Invalid Range');
    }
    final int start;
    final int end;
    if (match[1]!.isEmpty) {
      final suffix = int.parse(match[2]!);
      if (suffix <= 0) throw const FormatException('Invalid suffix');
      start = max(0, total - suffix);
      end = total - 1;
    } else {
      start = int.parse(match[1]!);
      end = match[2]!.isEmpty
          ? total - 1
          : min(int.parse(match[2]!), total - 1);
    }
    if (start >= total || end < start) {
      throw const FormatException('Unsatisfiable Range');
    }
    return (start, end);
  }
}

/// One request to a node, timed (see [BtrRangeProxy._timed]).
class _Timing {
  _Timing(this.file, this.host, this.start, this.end, this.sentAt);

  /// The last segment of the address's path: the same on every node.
  final String file;
  final String host;
  final int start;
  final int end;
  final int sentAt;

  /// When the answer's headers came, and its status; null while none has.
  int? answeredAt;
  int? status;

  /// When the body ended; null if it has not, or was given up.
  int? doneAt;

  /// When it failed or was cut off, and with what; null if it has not.
  int? failedAt;
  Object? error;

  void fail(Object error, int at) {
    if (doneAt != null || failedAt != null) return;
    failedAt = at;
    this.error = error;
  }
}

class _TimedBody implements RipperBodyReader {
  _TimedBody(this._inner, this._timing, this._clock);

  final RipperBodyReader _inner;
  final _Timing _timing;
  final Stopwatch _clock;

  @override
  Future<Uint8List?> read() async {
    final Uint8List? chunk;
    try {
      chunk = await _inner.read();
    } catch (error) {
      _timing.fail(error, _clock.elapsedMilliseconds);
      rethrow;
    }
    if (chunk == null) _timing.doneAt ??= _clock.elapsedMilliseconds;
    return chunk;
  }

  @override
  Future<void> cancel(Object? reason) => _inner.cancel(reason);
}

class _Track {
  _Track(this.resolver, this.kind, this.file);

  final RipperResolver resolver;

  /// The last segment of its addresses' path (see [_Timing.file]).
  final String file;

  /// "video" or "audio", as upstream's track.kind.
  final String kind;

  /// The file's length, once a CDN has said.
  int? total;

  /// Where the last window delivered ended (upstream's track.warmEnd); 0 when
  /// the next window is a start.
  int warmEnd = 0;

  /// The GET being served; a newer one replaces it.
  RipperAbortController? request;
  bool opened = false;

  /// The head fetched when the track was registered: the first bytes of the
  /// file, once [headLoad] has completed (null if that failed).
  Future<void>? headLoad;
  Uint8List? head;

  /// The first window after [head], downloaded before mpv asked for it (see
  /// [BtrRangeProxy._warmWindows]), in file order; taken by the request
  /// that reads on from the head.
  final warm = <_Window>[];

  /// [warm] is at a start away from the beginning, past the head.
  bool warmForStart = false;

  /// The fragments of the file, from the index in [head]; null without a
  /// head or a plain index in it.
  SidxIndex? get index {
    final head = this.head;
    if (head == null || _indexRead) return _index;
    _indexRead = true;
    return _index = sidxIndex(head);
  }

  SidxIndex? _index;
  bool _indexRead = false;
}

/// One window's bytes on their way to mpv: kept in order until [attach],
/// then handed over as they arrive.
class _Window {
  _Window(this.piece);

  /// One whose bytes were kept from a time before ([RipperByteStore]):
  /// all here, nothing to download.
  _Window.stored(this.piece, List<Uint8List> chunks)
    : stored = true,
      complete = true {
    _done = Future.value();
    _kept.addAll(chunks);
    _markScheduled();
  }

  final RipperPiece piece;
  late final Future<void> _done;

  /// Whether it is from the store, not a download.
  bool stored = false;

  /// Whether its download failed (known once it is over).
  bool failed = false;

  /// Whether all of it has arrived.
  bool complete = false;

  /// When its download began and when the last of it arrived (the proxy's
  /// clock, milliseconds): its own speed, if no one was taking it.
  int startedAt = 0;
  int? arrivedAt;
  final _scheduled = Completer<void>();
  final _kept = <Uint8List>[];

  /// Completes once every piece of this window is queued for a connection
  /// (or the window is over).
  Future<void> get scheduled => _scheduled.future;

  void _markScheduled() {
    if (!_scheduled.isCompleted) _scheduled.complete();
  }

  Future<void> Function(Uint8List bytes)? _deliver;

  Future<void> _take(Uint8List bytes) {
    final deliver = _deliver;
    if (deliver == null) {
      _kept.add(bytes);
      return Future.value();
    }
    return deliver(bytes);
  }

  /// Hands this window to mpv: what has arrived, then the rest as it comes.
  /// Completes once all of it has been handed over.
  Future<void> attach(Future<void> Function(Uint8List bytes) deliver) async {
    // Bytes that arrive during a handover join the queue; the last check and
    // the switch to [deliver] happen without a gap between them.
    while (_kept.isNotEmpty) {
      await deliver(_kept.removeAt(0));
    }
    _deliver = deliver;
    await _done;
  }
}

/// What a proxy's requests to the CDN did over a while
/// ([BtrRangeProxy.takeStats]): the link, as the downloads saw it.
class RipperLinkStats {
  RipperLinkStats._();

  static const _kept = 256;

  /// Pieces asked of a node, copies included.
  int requests = 0;

  /// Those that failed, [timedOut] among them (no first byte in time, or
  /// none for a while midway).
  int failed = 0;
  int timedOut = 0;

  /// Copies cut off because the other one got there first.
  int canceled = 0;

  /// Bytes received.
  int bytes = 0;

  /// From a piece being asked for to its first byte, in milliseconds: a
  /// round trip on a connection that was open, three or four on a new one.
  /// The first [_kept] of them.
  final firstByteMs = <int>[];

  /// The longest that nothing came while something was asked for.
  int longestSilenceMs = 0;
}
