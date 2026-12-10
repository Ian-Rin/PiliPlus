import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/utils/flight_exit.dart';
import 'package:PiliPlus/utils/flight_log.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:thread_ripper/link_speed.dart';
import 'package:thread_ripper/link_tuner.dart';
import 'package:thread_ripper/scene.dart';
import 'package:thread_ripper/weak_link.dart';

/// 弱网模式: for an airliner's satellite Wi-Fi (设置 → 播放器设置).
///
/// What such a link is like, as measured on Xiamen Airlines' 787s and
/// reported from others (docs/thread-ripper.md has the sources): 0.6 to
/// 0.8 s there and back, one TCP connection carrying 0.9 to 3.7 Mbit/s of
/// a link shaped to about 4 a passenger, a few percent of the packets lost,
/// and the link gone for seconds to minutes ("断联还是常态").
///
/// With it on:
/// - A video plays the best of its qualities the link has lately carried
///   twice over ([pick]), up to the quality set, and its lowest while
///   nothing is known; with the 64 kbit/s sound. As it plays, a quality
///   that keeps playback waiting is lowered ([lowerWait]), and one the
///   link has come to carry is raised to ([raiseGap]). A quality the
///   viewer picked by hand is left alone, and the videos after it start on
///   it for a while ([handPicked]).
/// - What the link and playback do is written down (FlightLog), to set
///   this mode's figures by after the flight.
/// - Meanwhile the figures that can be set from what the link does are
///   ([tuner]): the proxy's timeouts, its connections, and how far ahead
///   the player downloads.
/// - It plays through the thread-ripper proxy with a slow link's timings
///   (BtrRangeProxy.slowLink): few connections, nothing asked for twice,
///   long timeouts, and a link that is gone waited out, not given up.
/// - The player keeps ten minutes ahead, two where the mode is on by
///   itself ([bufferSeconds], Pref.initBuffer), and takes a few seconds
///   more before it plays on after it ran dry.
/// - On by itself, the quality is not this mode's but the app's ordinary
///   watch's, quick both ways ([ownQuality]).
/// - A picture that keeps playback waiting on its lowest quality
///   ([pictureWait]) is the viewer's to give up: they are asked, and the
///   video plays its sound alone (8 KiB/s) only if they say so, this video
///   and no other. It was given up for them at first, and for ten minutes
///   of videos after: "很强制", said the one who flew with it.
/// - A live room plays its lowest quality, some seconds behind, and is
///   opened again for as long as it breaks off (PlPlayerController).
/// - A stream that broke off is opened again for minutes, and the API's
///   requests wait longer and are tried more often (Request, RetryInterceptor).
/// - What a video page asks for beside the video is left out: the related
///   videos, the seek preview's pictures; and the update check at the start.
abstract final class FlightMode {
  /// On: set by the viewer, or switched on by itself ([auto]).
  static bool get on => Pref.flightMode;

  /// On because the viewer set it. What the mode leaves out of a page (the
  /// related videos, the seek preview's pictures) is left out only then.
  static bool get setByHand => Pref.flightModeSet;

  /// Whether a video's quality is this mode's to decide ([pick],
  /// [lowerFrom], the raise as it plays): where the viewer set the mode,
  /// and where the quality is not to follow the link at all.
  ///
  /// On by itself, it is the app's ordinary watch that decides
  /// (RipperQualityWatch: down within seconds, up after twenty), with two
  /// minutes downloaded ahead and not ten. The two do not go together:
  /// mpv drops what it has downloaded at every change of quality, so
  /// minutes ahead allow a change every few minutes, and a change every
  /// minute allows little ahead. A flight's link is gone for minutes and
  /// needs the first; a train's is gone for seconds and changes its speed
  /// all the time, and is better served by the second, which is also what
  /// Bilibili's own player does.
  static bool get ownQuality => on && (setByHand || !Pref.flightRaiseQuality);

  // -------------------------------------------------------------------
  // On and off by itself.

  /// Whether the link is a weak one, by what playback and the app's
  /// requests do (RipperWeakLink, which says how): the mode is on while it
  /// is, where the viewer has not switched that off (Pref.flightAuto). It
  /// was a switch to set before a flight; a train's link is weak and good
  /// by turns, and nobody sets a switch for that.
  static final auto = RipperWeakLink(onChange: _autoChanged);

  static void _autoChanged(bool weak) {
    final why = weak ? auto.why() : null;
    Pref.flightAutoOn = weak;
    _autoWhy = why;
    // To the app's log (设置 → 日志) whether the record is on or not: the
    // switch in the settings shows the viewer's own setting, and a mode
    // that went on by itself was otherwise told by one passing line.
    Utils.reportError(
      weak ? '[弱网模式] 自动打开：${_said(why)}' : '[弱网模式] 自动关闭',
    );
    // Set by the viewer as well: on before and after, and nothing to do.
    if (!Pref.flightModeSet) switched(byItself: true, why: why);
  }

  static String? _autoWhy;

  /// [RipperWeakLink.why], as the viewer reads it.
  static String _said(String? why) {
    if (why == null) return '原因没有记下';
    final parts = why.split(' ');
    final value = parts.length > 1 ? parts[1] : '';
    return switch (parts.first) {
      'waited' => '最近 3 分钟播放等下载 ${value.replaceAll('s', '')} 秒',
      'waits' => '最近 3 分钟播放卡了 $value 次',
      'breaks' => '最近 3 分钟断流 $value 次',
      'failed' => '最近 3 分钟请求 $value 个没有回应',
      'slow' => '请求的回应时间中位 ${value.replaceAll('ms', '')} 毫秒',
      _ => why,
    };
  }

  /// For the settings: that it is on by itself now, and what for. Empty
  /// where it is not.
  static String get autoNote =>
      on && !setByHand ? '\n现在：自动开着（${_said(_autoWhy)}）' : '';

  /// A second of playback waiting on the download, or played; a request of
  /// the app's own, answered after [ms] or not at all; a stream that broke
  /// off. Nothing is kept of them while the mode is not to switch itself.
  static void noteWaited() {
    if (Pref.flightAuto) auto.waited();
  }

  static void notePlayed() {
    if (Pref.flightAuto) auto.played();
  }

  static void noteRequest(int ms, {required bool answered}) {
    if (Pref.flightAuto) auto.request(ms: ms, answered: answered);
    if (answered) scene.answered(ms);
    _watchNet();
  }

  /// What kind of weak link this is, as evidence (see scene.dart): where
  /// the mode switched itself on, a link that looks like an airliner's
  /// starts with as much ahead as one set by hand ([longGaps]).
  static final scene = RipperScene();
  static bool _netWatched = false;

  static void _watchNet() {
    if (_netWatched) return;
    _netWatched = true;
    void take(List<ConnectivityResult> results) {
      scene.net = results.contains(ConnectivityResult.wifi)
          ? RipperNet.wifi
          : results.contains(ConnectivityResult.mobile)
          ? RipperNet.cellular
          : RipperNet.unknown;
    }

    try {
      final connectivity = Connectivity();
      connectivity.checkConnectivity().then(take, onError: (Object _) {});
      connectivity.onConnectivityChanged.listen(take, onError: (Object _) {});
    } catch (_) {}
  }

  static bool _longSaid = false;

  /// On by itself and taken for a link of long outages.
  static bool get longGaps {
    if (!on || setByHand) return false;
    final long = scene.longGaps(
      longestOutage: tuner?.longestOutageSeconds ?? 0,
    );
    if (long != _longSaid) {
      _longSaid = long;
      final seen = scene.evidence(
        longestOutage: tuner?.longestOutageSeconds ?? 0,
      );
      FlightLog.event('scene', {
        'long': long ? 1 : 0,
        'score': seen.score,
        'why': seen.why,
      });
    }
    return long;
  }

  static void noteBrokeOff() {
    if (Pref.flightAuto) auto.brokeOff();
  }

  /// Set by the video page showing (VideoDetailController.flightJoin):
  /// the mode went on by itself while its video plays.
  static void Function()? whilePlaying;

  /// The setting for it was switched. Off: what it switched on goes off
  /// with it.
  static void autoSet(bool value) {
    if (value) return;
    final wasOn = Pref.flightAutoOn && !Pref.flightModeSet;
    // Switched off by hand, and said as that.
    auto
      ..onChange = null
      ..reset()
      ..onChange = _autoChanged;
    Pref.flightAutoOn = false;
    if (wasOn) switched();
  }

  /// The mode went on or off, by the viewer's switch or [byItself]: what
  /// follows it is put right, and it is said. The videos from the next one
  /// on play by it.
  static void switched({bool byItself = false, String? why}) {
    final nowOn = on;
    // Before the record stops with the mode, after it starts with it.
    if (!nowOn) FlightLog.event('off', {if (byItself) 'auto': 1});
    // By itself, what is known of the link stays: it is this link's.
    if (!byItself) reset();
    FlightExit.reset();
    FlightExit.refresh();
    Request.applyFlightMode();
    FlightLog.sync();
    if (nowOn) FlightLog.event('on', {if (byItself) 'auto': 1, 'why': ?why});
    if (nowOn && byItself) whilePlaying?.call();
    final String said;
    if (byItself) {
      said = nowOn ? '网络不稳，弱网模式已自动打开' : '网络恢复，弱网模式已自动关闭';
    } else if (nowOn && !setByHand) {
      // Switched off by hand while it has itself on.
      said = '网络不稳，弱网模式仍自动开着';
    } else {
      said = nowOn ? '弱网模式已开，从下一个视频起生效' : '弱网模式已关，从下一个视频起恢复原来的画质';
    }
    SmartDialog.showToast(said);
  }

  /// The sound a video starts on.
  static int get audioQa => AudioQuality.k64.code;

  /// How long playback may have waited on the download, a quarter of the
  /// time it then played taken off again, before the viewer is asked
  /// whether to go on with the sound alone. A start takes 6 to 10 s on
  /// such a link when it carries the picture.
  static const pictureWait = 20;

  /// After the viewer was asked and went on waiting, or asked for the
  /// picture, they are not asked again this long.
  static const _pictureKeptFor = Duration(minutes: 3);

  static DateTime? _pictureKeptUntil;

  /// Whether the sound alone plays because the viewer said so when asked
  /// ([soundOnlyChosen]), not by 听视频 in the player's menu: the picture
  /// is back with the next video.
  static bool byFallback = false;

  /// Whether the viewer may be asked about a picture that keeps playback
  /// waiting.
  static bool get mayAsk {
    final kept = _pictureKeptUntil;
    return on && (kept == null || DateTime.now().isAfter(kept));
  }

  /// Asked, the viewer went on waiting for the picture.
  static void pictureKept() =>
      _pictureKeptUntil = DateTime.now().add(_pictureKeptFor);

  /// Asked, the viewer took the sound alone, for the video playing.
  static void soundOnlyChosen() => byFallback = true;

  // -------------------------------------------------------------------
  // The quality, by what the link carries.

  /// What the link has done lately (see RipperLinkSpeed, which says how it
  /// is told): never kept across a restart, and of this mode alone. Twice
  /// a stream's bitrate, where it was three times and one step at most: a
  /// quality that does not play is lowered as it plays now, which costs a
  /// spinner, not the picture.
  ///
  /// No rest after a quality was lowered ([lowered]): the speeds before it
  /// are forgotten, and until there are new ones a video starts on what
  /// played last ([playing]). With three minutes of the lowest for every
  /// video after one lowering it was "直接降到 360P 然后很久不向上".
  static final _link = RipperLinkSpeed(headroom: 2, rest: Duration.zero);

  static int? _played;
  static DateTime _playedAt = DateTime(0);
  static const _playedFor = Duration(minutes: 10);

  /// A video plays at [quality] from here on, in the mode or out of it:
  /// where the next one starts while the link's speed is not known.
  static void playing(int quality) {
    _played = quality;
    _playedAt = DateTime.now();
  }

  /// A second of it played.
  static void playingNow() {
    if (_played != null) _playedAt = DateTime.now();
  }

  static int? get _held =>
      _played != null && DateTime.now().difference(_playedAt) < _playedFor
      ? _played
      : null;

  /// A speed the proxy measured on the video playing; [sustained]: while
  /// the player waited on the download, which is what the link does now
  /// ([lowerFrom]).
  static void noteSpeed(int kbps, {bool sustained = false}) {
    _link.note(kbps);
    if (sustained) _waitedAt = (kbps: kbps, at: DateTime.now());
  }

  static ({int kbps, DateTime at})? _waitedAt;

  /// The link's speed as known now, in kbit/s; null if it is not.
  static int? get linkKbps => _link.median();

  /// Whether the quality follows the link (the setting): the lowest
  /// otherwise, and whatever the viewer picks.
  static bool get followsLink => on && Pref.flightRaiseQuality;

  /// The quality to play of [offered] (the stream of the quality set
  /// first, then those below it, best first, each with its picture's and
  /// sound's bitrate together), at the playback speed [rate]: the best the
  /// last ten minutes' speeds carry twice over, by their median; while
  /// there are too few of them, the quality that played last ([playing])
  /// if that was within ten minutes, and the lowest otherwise.
  static int pick(
    List<({int quality, int bandwidth})> offered, {
    double rate = 1,
  }) => followsLink
      ? _link.pick(offered, rate: rate, held: _held)
      : offered.last.quality;

  /// The quality to go down to from [current], which kept playback
  /// waiting; null if there is none below it.
  static int? lowerFrom(
    List<({int quality, int bandwidth})> offered,
    int current, {
    double rate = 1,
  }) {
    final waited = _waitedAt;
    return _link.lowerFrom(
      offered,
      current,
      kbps:
          waited != null &&
              DateTime.now().difference(waited.at) < const Duration(seconds: 30)
          ? waited.kbps
          : null,
      rate: rate,
    );
  }

  /// Seconds a quality above the lowest may have kept playback waiting
  /// (the link there all the while) before it is lowered: half of
  /// [pictureWait], which is for the lowest.
  static const lowerWait = 10;

  /// A quality did not play and was lowered: what was measured before is
  /// forgotten.
  static void lowered() => _link.failed();

  /// A start may keep playback waiting this much longer before its
  /// quality is lowered (or the viewer asked): a start on the lowest
  /// quality took 6 to 10 s on a flight's link that then carried it, and
  /// one above it takes longer by as much as it is larger.
  static const startGrace = 10;

  /// A video with less than this left to play is not raised.
  static const raiseLeft = Duration(minutes: 1);

  /// No sooner after a change of quality is the video playing raised: a
  /// change drops what the player had downloaded ahead, minutes of it.
  static const raiseGap = Duration(minutes: 3);

  /// The viewer picked a quality by hand: the videos after it start on the
  /// quality set, which that pick is, whatever the link has done, for
  /// [_handFor]. Lowered as they play all the same, if they do not.
  static void handPicked() => _handUntil = DateTime.now().add(_handFor);

  static const _handFor = Duration(minutes: 30);
  static DateTime? _handUntil;

  static bool get handHolds {
    final until = _handUntil;
    return on && until != null && DateTime.now().isBefore(until);
  }

  // -------------------------------------------------------------------
  // The proxy's timings and connections, and the download ahead, by what
  // the link does (RipperLinkTuner, which says how).

  static RipperLinkTuner _tuner = _newTuner();

  static RipperLinkTuner _newTuner() => RipperLinkTuner(
    // Every change goes into the record, to be looked at after the flight.
    onChange: (what) => FlightLog.add('tune $what'),
  );

  /// The one tuner, for every video's proxy; null while the setting is off
  /// (the figures are then the ones first set).
  static RipperLinkTuner? get tuner =>
      on && Pref.flightAutoTune ? _tuner : null;

  /// How far ahead the player downloads, in seconds: ten minutes at least
  /// where the viewer set the mode (a flight's link is gone for minutes),
  /// [autoBufferSeconds] where it switched itself on ([ownQuality]); more
  /// after a longer outage (RipperLinkTuner.bufferSecondsFrom).
  static int get bufferSeconds {
    final least = setByHand || longGaps
        ? RipperLinkTuner.leastBufferSeconds
        : autoBufferSeconds;
    return tuner?.bufferSecondsFrom(least) ?? least;
  }

  /// The most ahead, which what the player has grows to while a video
  /// holds its quality (RipperPace.ahead, PlPlayerController): twenty
  /// minutes where the viewer set the mode, ten where it is on by itself.
  static int get mostBufferSeconds {
    final most = setByHand || longGaps
        ? RipperLinkTuner.mostBufferSeconds
        : RipperLinkTuner.leastBufferSeconds;
    final least = bufferSeconds;
    return most > least ? most : least;
  }

  /// On by itself it is most often a phone's own data on a train: the
  /// link is gone for 1 to 10 s at a failed handover, every 43 to 83 s at
  /// 350 and 300 km/h (Wang et al., MobiCom 2019; Ni et al., NSDI 2023),
  /// and what is downloaded ahead of a video then left is paid for, as is
  /// what every change of quality throws away. Two minutes; a tunnel that
  /// took longer makes it more.
  static const autoBufferSeconds = 120;

  /// Where the mode switched itself on (the ordinary quality rule,
  /// RipperQualityWatch), two figures of its own, from a simulation of the
  /// rule on trains' and an airliner's links (packages/thread_ripper/
  /// tool/sim/RESULTS.md, docs/thread-ripper.md 2026-12-10):
  /// - [downAhead]: a slow speed lowers the quality only with no more than
  ///   this ahead. A change throws away what is ahead, which would have
  ///   played through the slow spell.
  /// - [upRest]: a raise that was taken back keeps the next one off for
  ///   this long, not the ten minutes it is elsewhere. Five is a little
  ///   better on trains and no worse anywhere; two, which the trains
  ///   liked best, lost on the worst link (350 km/h with tunnels), where
  ///   it raises and fails again and again.
  static const downAhead = Duration(seconds: 30);
  static const upRest = Duration(minutes: 5);

  /// What a video playing is to have downloaded ahead before its quality
  /// is raised: the raise throws it away.
  static const raiseBuffer = Duration(seconds: 20);

  /// The viewer turned 听视频 on or off: theirs from here on.
  static void viewerChose({required bool soundOnly}) {
    byFallback = false;
    _pictureKeptUntil = soundOnly ? null : DateTime.now().add(_pictureKeptFor);
  }

  /// The mode was switched on or off by hand: the viewer's choices in it
  /// and the tuner's figures start over. Not the link's speeds, nor the
  /// quality that played last: they are of the link the phone is on now,
  /// and without them the first videos in the mode were on the lowest
  /// quality whatever the link did a minute before.
  static void reset() {
    byFallback = false;
    _pictureKeptUntil = null;
    _handUntil = null;
    _tuner = _newTuner();
    scene.reset();
    _longSaid = false;
  }
}
