import 'dart:async' show StreamSubscription, Timer;
import 'dart:convert' show ascii, jsonDecode, utf8;
import 'dart:io' show HttpClient, HttpHeaders, Platform;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/user/danmaku_rule.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_shot/data.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/double_tap_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/duration.dart';
import 'package:PiliPlus/plugin/pl_player/models/fullscreen_mode.dart';
import 'package:PiliPlus/plugin/pl_player/models/heart_beat_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/ripper_region.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/flight_ask.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/android/android_helper.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/asset_utils.dart';
import 'package:PiliPlus/utils/desktop/window_controller.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/extension/box_ext.dart';
import 'package:PiliPlus/utils/extension/native_geometry_ext.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/flight_exit.dart';
import 'package:PiliPlus/utils/flight_log.dart';
import 'package:PiliPlus/utils/flight_mode.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/ios/pip_helper.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/ripper_speed.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:archive/archive.dart' show getCrc32;
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart' show kDebugMode, listEquals;
import 'package:flutter/services.dart'
    show DeviceOrientation, HapticFeedback, KeyDownEvent;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_device_orientation/native_device_orientation.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi show Size, Rectangle;
import 'package:path/path.dart' as path;
import 'package:screen_brightness_platform_interface/screen_brightness_platform_interface.dart';
import 'package:thread_ripper/auto_concurrency.dart';
import 'package:thread_ripper/btr/byte_store.dart';
import 'package:thread_ripper/btr/range_proxy.dart';
import 'package:thread_ripper/cdn_resolver.dart';
import 'package:thread_ripper/flight_record.dart';
import 'package:thread_ripper/pace.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

typedef PlayCallback = Future<void>? Function();
typedef PlayOwner = ({String tag, Type? type});

/// A loadfile option value taken whole by mpv, commas and all: `%n%` with n
/// the length in bytes.
String _mpvQuoted(String value) => '%${utf8.encode(value).length}%$value';

/// An http(s) address's query, in a log line.
final _signedQuery = RegExp(r'(https?://[^\s?]+)\?\S*');

/// How a video got to its first moving picture (see
/// [PlPlayerController._traceStartup]), or a seek back to a moving one (see
/// [PlPlayerController._traceSeek]), [kind] saying which.
class _StartupTrace {
  _StartupTrace([this.kind = '起播耗时']);

  final String kind;
  final _clock = Stopwatch()..start();
  final _startedAt = DateTime.now();
  final _notes = <String>[];
  final _once = <String>{};
  String label = '';
  bool done = false;

  int get elapsed => _clock.elapsedMilliseconds;

  /// How long before this trace began its earliest note was (the card
  /// pressed, the page opened): the black the user saw is that and more.
  int before = 0;

  /// What happened before the video was set, at negative times.
  void earlier(DateTime at, String note) {
    final ms = at.difference(_startedAt).inMilliseconds;
    if (-ms > before) before = -ms;
    _notes.add('${ms}ms $note');
  }

  bool has(String key) => _once.contains(key);

  void mark(String note, {String? once}) {
    if (done) return;
    if (elapsed > 30000) {
      done = true;
      return;
    }
    if (once != null && !_once.add(once)) return;
    if (_notes.length < 40) _notes.add('${elapsed}ms $note');
  }

  String get report =>
      '[$kind] $label，共 ${elapsed}ms'
      '${before > 0 ? '（从按下卡片或进入页面算共 ${elapsed + before}ms）' : ''}'
      '\n${_notes.join('\n')}';
}

/// What the player did around a trip to the background (see
/// [PlPlayerController.onAppLifecycle]): mpv's video state at a few moments,
/// and the events in between, mpv's warnings among them. Logged to 我的 →
/// 设置 → 关于 → 错误日志.
class _BackgroundTrace {
  _BackgroundTrace([this.kind = '后台切换']);
  final String kind;
  final _clock = Stopwatch()..start();
  final _notes = <String>[];
  bool done = false;

  /// mpv's warnings noted so far: a few say why a decoder could not be had,
  /// and no more than that are let in.
  int warnings = 0;

  /// Something went wrong on the trip (a decoder that failed again, a
  /// warning or an error of mpv's, a proxy that had to be brought back): a
  /// trip without is not logged. Two days of logs held 188 trips, most of
  /// them a decoder rebuilt once and playing on.
  late bool notable = kind != '后台切换';

  void mark(String note, {bool notable = false}) {
    if (notable) this.notable = true;
    if (done || _notes.length >= 40) return;
    _notes.add('${_now}s $note');
  }

  String get _now => (_clock.elapsedMilliseconds / 1000).toStringAsFixed(1);

  /// How often each of mpv's messages came, and when it last did.
  final _mpvSeen = <String, (int, String)>{};

  /// A warning or an error of mpv's: a note the first time, counted after
  /// that. A trip's fifteen notes went to four messages, each a few times
  /// over, in the tenth of a second after leaving, and none was left for
  /// what mpv said once back, where the picture stood still for seconds.
  void mpv(String line) {
    notable = true;
    if (done) return;
    final seen = _mpvSeen[line];
    if (seen != null) {
      _mpvSeen[line] = (seen.$1 + 1, _now);
      return;
    }
    if (warnings >= 15) return;
    warnings++;
    _mpvSeen[line] = (1, _now);
    mark(line);
  }

  String get report => [
    '[$kind]',
    ..._notes,
    for (final MapEntry(key: line, value: (times, last)) in _mpvSeen.entries)
      if (times > 1) '又 ${times - 1} 次，最后在 ${last}s：$line',
  ].join('\n');
}

class PlPlayerController with BlockConfigMixin, AudioNormalizationMixin {
  Player? _videoPlayerController;
  VideoController? _videoController;

  static PlPlayerController? _instance;

  PlayerStatus playerStatus = .paused;

  final Rx<DataStatus> dataStatus = Rx(.none);

  Duration? seekToPos;
  bool hasToasted = false;
  final RxBool isSeeking = false.obs;

  final RxInt position = RxInt(0);
  final RxInt seekPosition = RxInt(0);
  int get progress =>
      isSeeking.value && hoverDx == null ? seekPosition.value : position.value;

  int get positionInMilliseconds =>
      videoPlayerController?.state.position.inMilliseconds ?? 0;

  final RxInt buffered = RxInt(0);

  final RxInt duration = RxInt(0);

  int durationInMilliseconds = 0;

  void updateDuration(Duration value) {
    duration.value = value.inSeconds;
    durationInMilliseconds = value.inMilliseconds;
  }

  int _playerCount = 0;

  late double lastPlaybackSpeed = 1.0;
  final RxDouble _playbackSpeed = Pref.playSpeedDefault.obs;
  late final RxDouble _longPressSpeed = Pref.longPressSpeedDefault.obs;

  final RxDouble volume = RxDouble(
    PlatformUtils.isDesktop ? Pref.desktopVolume : 1.0,
  );
  final setSystemBrightness = Pref.setSystemBrightness;

  final RxDouble brightness = (-1.0).obs;

  final RxBool showControls = false.obs;

  final RxBool showBrightnessStatus = false.obs;

  final RxBool longPressStatus = false.obs;

  final RxBool controlsLock = false.obs;

  final RxBool isFullScreen = false.obs;
  bool isLive = false;

  bool _isVertical = false;

  final Rx<VideoFitType> videoFit = Rx(.contain);

  late final RxBool continuePlayInBackground =
      Pref.continuePlayInBackground.obs;

  bool _autoPlay = false;

  // 记录历史记录
  int? _aid;
  String? _bvid;
  int? cid;
  int? _epid;
  int? _seasonId;
  int? _pgcType;
  VideoType _videoType = VideoType.ugc;
  int _heartDuration = 0;
  int? width;
  int? height;

  late final tryLook = !Accounts.get(AccountType.video).isLogin && Pref.p1080;

  late DataSource dataSource;

  Timer? _timer;

  Box setting = GStorage.setting;

  // final Durations durations;

  String get bvid => _bvid!;

  /// 视频播放速度
  double get playbackSpeed => _playbackSpeed.value;

  // 长按倍速
  double get longPressSpeed => _longPressSpeed.value;

  /// [videoPlayerController] instance of Player
  Player? get videoPlayerController => _videoPlayerController;

  /// [videoController] instance of Player
  VideoController? get videoController => _videoController;

  bool isMuted = false;

  /// 听视频
  late final RxBool onlyPlayAudio = false.obs;

  /// 镜像
  late final RxBool flipX = false.obs;

  late final RxBool flipY = false.obs;

  final RxBool isBuffering = true.obs;

  /// 全屏方向
  // ignore: unnecessary_getters_setters
  bool get isVertical => _isVertical;

  set isVertical(bool value) {
    _isVertical = value;
  }

  /// 弹幕开关
  late final RxBool enableShowDanmaku = Pref.enableShowDanmaku.obs;
  late final RxBool enableShowLiveDanmaku = Pref.enableShowLiveDanmaku.obs;
  RxBool get enableShowDanmakuAdaptive =>
      isLive ? enableShowLiveDanmaku : enableShowDanmaku;

  late final bool autoPiP = Pref.autoPiP;
  bool get isPipMode =>
      (Platform.isAndroid && AndroidHelper.isPipMode) ||
      (PlatformUtils.isDesktop && isDesktopPip);
  late bool isDesktopPip = false;
  late nativeapi.Rectangle _lastWindowBounds;
  static nativeapi.Rectangle? _lastPipBounds;

  nativeapi.Rectangle _adjustPipBounds(
    nativeapi.Rectangle lastRect,
    nativeapi.Size size,
    double aspectRatio,
  ) {
    final lastSize = lastRect.size;
    final lastOrientation = lastSize.orientation;
    final orientation = size.orientation;

    if (lastOrientation != orientation) {
      final double width, height;
      switch (orientation) {
        case .portrait:
          if (lastSize.width > size.height) {
            height = min(lastSize.width, _lastWindowBounds.size.height);
            width = height * aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
        case .landscape:
          if (lastSize.height > size.width) {
            width = lastSize.height;
            height = width / aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
      }

      return _lastPipBounds = nativeapi.Rectangle(
        x: lastRect.x,
        y: lastRect.y,
        width: width,
        height: height,
      );
    }
    return _lastPipBounds = nativeapi.Rectangle(
      x: lastRect.x,
      y: lastRect.y,
      width: lastSize.width,
      height: lastSize.width / aspectRatio,
    );
  }

  bool updatePipBounds(Window window) {
    if (isDesktopPip) {
      _lastPipBounds = window.bounds;
      return true;
    }
    return false;
  }

  late final showWindowTitleBar = Pref.showWindowTitleBar;
  late final RxBool isAlwaysOnTop = false.obs;
  void setAlwaysOnTop(bool value, {Window? window}) {
    window ??= WindowController.instance.window;
    if (window == null) return;

    isAlwaysOnTop.value = value;
    window.isAlwaysOnTop = value;
  }

  void exitDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    isDesktopPip = false;
    if (showWindowTitleBar) window.titleBarStyle = .normal;
    window
      ..minimumSize = DeviceUtils.desktopMinSize
      ..bounds = _lastWindowBounds
      ..aspectRatio = 0;
    setAlwaysOnTop(false, window: window);
  }

  void enterDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    if (isFullScreen.value) return;

    isDesktopPip = true;

    _lastWindowBounds = window.bounds;

    if (showWindowTitleBar) window.titleBarStyle = .hidden;

    const shortSide = 280.0;
    const minShortSide = 160.0;
    final nativeapi.Size size;
    final nativeapi.Size minimumSize;
    final state = videoPlayerController!.state;
    int width = state.width;
    int height = state.height;
    if (width == 0) width = this.width ?? 16;
    if (height == 0) height = this.height ?? 9;
    final aspectRatio = width / height;
    if (height > width) {
      size = nativeapi.Size(width: shortSide, height: shortSide / aspectRatio);
      minimumSize = nativeapi.Size(
        width: minShortSide,
        height: minShortSide / aspectRatio,
      );
    } else {
      size = nativeapi.Size(width: shortSide * aspectRatio, height: shortSide);
      minimumSize = nativeapi.Size(
        width: minShortSide * aspectRatio,
        height: minShortSide,
      );
    }

    window.minimumSize = minimumSize;
    setAlwaysOnTop(true, window: window);
    if (_lastPipBounds != null) {
      window.bounds = _adjustPipBounds(_lastPipBounds!, size, aspectRatio);
    } else {
      window.contentSize = size;
    }
    window.aspectRatio = aspectRatio;
  }

  void toggleDesktopPip() {
    if (isDesktopPip) {
      exitDesktopPip();
    } else {
      enterDesktopPip();
    }
  }

  late bool _isAutoEnterPip = false;
  bool get isAutoEnterPip => _isAutoEnterPip;

  static bool get _isCurrVideoPage {
    final routing = Get.routing;
    if (routing.route is! GetPageRoute) {
      return false;
    }
    return _isVideoPage(routing.current);
  }

  static bool _isVideoPage(String routeName) {
    return routeName == '/videoV' || routeName == '/liveRoom';
  }

  void enterPip({bool autoEnter = false}) {
    if (videoPlayerController case NativePlayer(:final state)) {
      if (Platform.isIOS) {
        if (videoController?.id.value case final textureId?) {
          IOSPipHelper.enter(
            textureId,
            width: state.width == 0 ? width : state.width,
            height: state.height == 0 ? height : state.height,
            autoEnter: autoEnter,
            state: _iosPipState(state),
          );
        }
        return;
      }
      PageUtils.enterPip(
        autoEnter: autoEnter,
        width: state.width == 0 ? width : state.width,
        height: state.height == 0 ? height : state.height,
        isLive: isLive,
        isPlaying: playerStatus.isPlaying,
      );
    }
  }

  void _disableAutoEnterPip() {
    if (_isAutoEnterPip) {
      if (Platform.isIOS) {
        IOSPipHelper.disableAutoEnter();
      } else {
        PiliAndroidHelper.disableAutoEnterPip();
      }
    }
  }

  Map<String, Object> _iosPipState(PlayerState state, [Duration? position]) {
    return {
      'isPlaying': playerStatus.isPlaying,
      'isBuffering': isBuffering.value,
      'isLive': isLive,
      'position': (position ?? state.position).inMilliseconds,
      'duration': durationInMilliseconds,
      'speed': state.rate,
    };
  }

  void _updateIOSPip([Duration? position]) {
    if (Platform.isIOS && IOSPipHelper.needsUpdate) {
      if (_videoPlayerController case final player?) {
        IOSPipHelper.update(_iosPipState(player.state, position));
      }
    }
  }

  // 弹幕相关配置
  late final enableTapDm = PlatformUtils.isMobile && Pref.enableTapDm;
  late RuleFilter filters = Pref.danmakuFilterRule;
  // 关联弹幕控制器
  DanmakuController<DanmakuExtra>? danmakuController;
  bool showDanmaku = true;
  Set<int> dmState = <int>{};
  late final mergeDanmaku = Pref.mergeDanmaku;
  late final String midHash = getCrc32(
    ascii.encode(Accounts.main.mid.toString()),
    0,
  ).toRadixString(16);
  late final RxDouble danmakuOpacity = Pref.danmakuOpacity.obs;

  late List<double> speedList = Pref.speedList;
  late bool enableAutoLongPressSpeed = Pref.enableAutoLongPressSpeed;
  late final showControlDuration = Pref.enableLongShowControl
      ? const Duration(seconds: 30)
      : const Duration(seconds: 3);
  // 字幕
  late double subtitleFontScale = Pref.subtitleFontScale;
  late double subtitleFontScaleFS = Pref.subtitleFontScaleFS;
  late int subtitlePaddingH = Pref.subtitlePaddingH;
  int? tmpSubtitlePaddingB;
  late int subtitlePaddingB = Pref.subtitlePaddingB;
  late double subtitleBgOpacity = Pref.subtitleBgOpacity;
  final bool showVipDanmaku = Pref.showVipDanmaku; // loop unswitching
  late double subtitleStrokeWidth = Pref.subtitleStrokeWidth;
  late int subtitleFontWeight = Pref.subtitleFontWeight;

  // settings
  late final showFSActionItem = Pref.showFSActionItem;
  late final enableShrinkVideoSize = Pref.enableShrinkVideoSize;
  late final darkVideoPage = Pref.darkVideoPage;
  late final enableSlideVolumeBrightness = Pref.enableSlideVolumeBrightness;
  late final enableSlideFS = Pref.enableSlideFS;
  late final enableScrollVolume = Pref.enableScrollVolume;
  late final enableDragSubtitle = Pref.enableDragSubtitle;
  late final fastForBackwardInSeconds = Pref.fastForBackwardDuration;
  late final fastForBackwardDuration = Duration(
    seconds: fastForBackwardInSeconds,
  );

  late final horizontalSeasonPanel = Pref.horizontalSeasonPanel;
  late final preInitPlayer = Pref.preInitPlayer;
  // Read each time: 弱网模式 turns it off while it is on.
  bool get showRelatedVideo => Pref.showRelatedVideo;
  late final showVideoReply = Pref.showVideoReply;
  late final showBangumiReply = Pref.showBangumiReply;
  late final reverseFromFirst = Pref.reverseFromFirst;
  late final horizontalPreview = Pref.horizontalPreview;
  late final showDmChart = Pref.showDmChart;
  late final showViewPoints = Pref.showViewPoints;
  late final showFsScreenshotBtn = Pref.showFsScreenshotBtn;
  late final showFsLockBtn = Pref.showFsLockBtn;
  late final keyboardControl = Pref.keyboardControl;
  late final uiScale = Pref.uiScale;

  late final bool autoEnterFullScreen = Pref.autoEnterFullScreen;
  late final bool autoExitFullscreen = Pref.autoExitFullscreen;
  late final bool autoPlayEnable = Pref.autoPlayEnable;
  late final bool enableVerticalExpand = Pref.enableVerticalExpand;
  late final bool pipNoDanmaku = Pref.pipNoDanmaku;

  late final bool tempPlayerConf = Pref.tempPlayerConf;

  late int? cacheVideoQa = PlatformUtils.isMobile || Platform.isLinux
      ? null
      : Pref.defaultVideoQa;
  late int cacheAudioQa = Pref.defaultAudioQa;
  bool enableHeart = true;
  late final String? hwdec = Pref.enableHA ? Pref.hardwareDecoding : null;

  late final progressType = Pref.btmProgressBehavior;
  late final enableQuickDouble = Pref.enableQuickDouble;
  late final fullScreenGestureReverse = Pref.fullScreenGestureReverse;

  late final isRelative = Pref.useRelativeSlide;
  late final offset = isRelative
      ? Pref.sliderDuration / 100
      : Pref.sliderDuration * 1000;

  num get sliderScale => isRelative ? durationInMilliseconds * offset : offset;

  // 播放顺序相关
  late PlayRepeat playRepeat = Pref.playRepeat;

  TextStyle get subTitleStyle => TextStyle(
    height: 1.5,
    fontSize:
        16 * (isFullScreen.value ? subtitleFontScaleFS : subtitleFontScale),
    letterSpacing: 0.1,
    wordSpacing: 0.1,
    color: Colors.white,
    fontWeight: FontWeight.values[subtitleFontWeight],
    backgroundColor: subtitleBgOpacity == 0
        ? null
        : Colors.black.withValues(alpha: subtitleBgOpacity),
  );

  late final Rx<SubtitleViewConfiguration> subtitleConfig = getSubConfig.obs;

  SubtitleViewConfiguration get getSubConfig {
    final subTitleStyle = this.subTitleStyle;
    return SubtitleViewConfiguration(
      style: subTitleStyle,
      strokeStyle: subtitleBgOpacity == 0
          ? subTitleStyle.copyWith(
              color: null,
              background: null,
              backgroundColor: null,
              foreground: Paint()
                ..color = Colors.black
                ..style = PaintingStyle.stroke
                ..strokeWidth = subtitleStrokeWidth,
            )
          : null,
      padding: EdgeInsets.only(
        left: subtitlePaddingH.toDouble(),
        right: subtitlePaddingH.toDouble(),
        bottom: subtitlePaddingB.toDouble(),
      ),
      textScaleFactor: 1,
    );
  }

  void updateSubtitleStyle() {
    subtitleConfig.value = getSubConfig;
  }

  void onUpdatePadding(EdgeInsets padding) {
    tmpSubtitlePaddingB = null;
    subtitlePaddingB = padding.bottom.round().clamp(0, 200);
    updateSubtitleStyle();
    putSubtitleSettings();
  }

  static PlPlayerController? get instance => _instance;

  static bool instanceExists() {
    return _instance != null;
  }

  static void setPlayCallBack(
    PlayCallback? playCallBack, {
    PlayOwner? playOwner,
  }) {
    _playCallBack = playCallBack;
    _playOwner = playOwner;
  }

  static PlayOwner? _playOwner;
  static PlayOwner? get playOwner => _playOwner;
  static PlayCallback? _playCallBack;

  static Future<void>? playIfExists() {
    return _playCallBack?.call();
  }

  // try to get PlayerStatus
  static PlayerStatus? getPlayerStatusIfExists() {
    return _instance?.playerStatus;
  }

  static Future<void>? pauseIfExists({
    bool notify = true,
    bool isInterrupt = false,
  }) {
    if (_instance?.playerStatus.isPlaying ?? false) {
      return _instance?.pause(notify: notify, isInterrupt: isInterrupt);
    }
    return null;
  }

  static Future<void>? seekToIfExists(Duration position) {
    return _instance?.seekTo(position);
  }

  static double? getVolumeIfExists() {
    return _instance?.volume.value;
  }

  static Future<void>? setVolumeIfExists(
    double volumeNew, {
    bool showIndicator = true,
  }) {
    return _instance?.setVolume(volumeNew, showIndicator: showIndicator);
  }

  Box video = GStorage.video;

  bool visible = true;

  DateTime? _backgroundSince;

  // Back from the background, paused: the next start of playback is traced
  // too (see [onAppLifecycle]).
  bool _traceNextPlay = false;

  _BackgroundTrace? _bgTrace;

  /// mpv's video state, for [_bgTrace]: how far the picture is behind the
  /// sound (avsync), frames decoded and dropped, whether the video output is
  /// set up. Synchronous reads, so only at a few moments, never per frame.
  static String _seconds(Duration d) =>
      '${(d.inMilliseconds / 1000).toStringAsFixed(1)}s';

  String _videoState(Player player) {
    String read(String name) {
      try {
        final value = player.getProperty(name);
        return value.isEmpty ? '-' : value;
      } catch (_) {
        return '?';
      }
    }

    final state = player.state;
    return '${state.playing ? '播放中' : '暂停'} '
        '位置 ${(state.position.inMilliseconds / 1000).toStringAsFixed(1)}s '
        // The sound's own time: the position stands still with the picture
        // while a decoder fails, the sound going on.
        '声音 ${read('audio-pts')} '
        '缓冲到 ${(state.buffer.inMilliseconds / 1000).toStringAsFixed(1)}s '
        '时长 ${_seconds(state.duration)} '
        'avsync ${read('avsync')} '
        '解码帧 ${read('estimated-frame-number')} '
        '丢帧 ${read('frame-drop-count')}/${read('decoder-frame-drop-count')} '
        '延迟帧 ${read('vo-delayed-frame-count')} '
        'vo ${read('vo-configured')} '
        '视频轨 ${read('vid')} '
        '解码器 ${read('hwdec-current')}';
  }

  void _sampleLater(Player player, Duration after, String label) {
    final trace = _bgTrace;
    Future<void>.delayed(after, () {
      if (!identical(_bgTrace, trace) || trace!.done) return;
      if (!identical(_videoPlayerController, player)) return;
      trace.mark('$label ${_videoState(player)}');
    });
  }

  static double? _soundAt(Player player) {
    try {
      return double.tryParse(player.getProperty('audio-pts'));
    } catch (_) {
      return null;
    }
  }

  /// Playing on in the background without the PiP window: where the sound
  /// is at a few moments of the first five seconds, the trip logged if it
  /// fell behind the clock. Reported once: the sound stopped as the screen
  /// was locked and came back by itself. Logs of such trips showed the
  /// hardware decoder failing sixty times and more in the first half
  /// second, and in two of sixteen a break of the sound or a wait for the
  /// cache, with nothing to say which it was.
  void _watchSoundAway(Player player) {
    final trace = _bgTrace;
    final from = _soundAt(player);
    if (trace == null || from == null || !player.state.playing) return;
    final clock = Stopwatch()..start();
    for (final after in const [1000, 3000, 4800]) {
      Future<void>.delayed(Duration(milliseconds: after), () {
        if (!identical(_bgTrace, trace) ||
            trace.done ||
            _backgroundSince == null ||
            !identical(_videoPlayerController, player) ||
            !player.state.playing) {
          return;
        }
        final now = _soundAt(player);
        final rate = player.state.rate <= 0 ? 1.0 : player.state.rate;
        final behind = now == null
            ? null
            : clock.elapsedMilliseconds / 1000 - (now - from) / rate;
        trace.mark(
          '后台 ${(after / 1000).toStringAsFixed(1)} 秒'
          '${behind == null ? '' : '，声音比时钟少走 ${behind.toStringAsFixed(1)}s'} '
          '${_videoState(player)}',
          notable: behind != null && behind > 0.5,
        );
      });
    }
  }

  void _reportBackgroundLater(Duration after) {
    final trace = _bgTrace;
    Future<void>.delayed(after, () {
      if (!identical(_bgTrace, trace) || trace!.done) return;
      final player = _videoPlayerController;
      final hw = hwdec;
      if (player != null &&
          hw != null &&
          hw != 'no' &&
          !onlyPlayAudio.value &&
          !identical(_videoOffFor, player) &&
          _fellBack(player, hw)) {
        trace.mark('结束时解码器仍是 ${_decoderNow(player)}', notable: true);
      }
      trace.done = true;
      if (trace.notable) Utils.reportError(trace.report);
    });
  }

  /// Playing in the background (iOS), the video track is off
  /// ([_videoOffInBackgroundSoon]). Back in the foreground: the proxy checked
  /// on every return (its socket may have been taken back), the track turned
  /// on again, or, where it stayed on, the hardware decoder rebuilt after
  /// more than two seconds away ([_reseedDecoder]), and the trip logged
  /// ([_bgTrace]) with mpv's video state at a few moments.
  void onAppLifecycle(AppLifecycleState state) {
    // On every platform: see [_noteRipperSpeed].
    _ripperProxy?.breakSpeedRuns();
    if (state == .paused) FlightLog.event('bg');
    if (state == .resumed) FlightLog.event('fg');
    if (state != .paused) {
      _speedQuietUntil = DateTime.now().add(const Duration(seconds: 15));
    }
    if (!Platform.isIOS) return;
    final player = _videoPlayerController;
    if (state == .paused) {
      _backgroundSince = DateTime.now();
      _reseedOnResume = null;
      _hwFailedAway = false;
      _hwFailWatch?.cancel();
      _hwFailSince = null;
      // Time away counts in a startup still going: said, so it is not read
      // as a slow start.
      _startup?.mark('切到后台');
      if (player != null) {
        _bgTrace = _BackgroundTrace()
          ..mark(
            '切到后台 ${onlyPlayAudio.value ? '（只听声音）' : ''}'
            '${IOSPipHelper.isActive ? '（画中画）' : ''}'
            '${_videoState(player)}',
          );
        if (!IOSPipHelper.isActive) _watchSoundAway(player);
        _videoOffInBackgroundSoon(player, '后台播放超过 5 秒，关掉视频轨（不解码画面）');
      }
      return;
    }
    // On the way back, inactive comes as the app starts to show (the
    // switcher's animation), resumed once it is up. The proxy and the
    // video track need the network, so they start at the first.
    if (state == .inactive) {
      _backFromAway(player);
      return;
    }
    if (state != .resumed) return;
    _backFromAway(player); // inactive missed
    final reseed = _reseedOnResume;
    _reseedOnResume = null;
    if (reseed != null && identical(reseed, _videoPlayerController)) {
      _bgTrace?.mark('回到前台');
      _reseedDecoder(reseed);
    }
  }

  /// The video's addresses are signed until a time they carry (`deadline=`,
  /// Unix seconds). A log showed a return after two hours and a quarter
  /// away: mpv went on reading, the proxy got nothing for it, the
  /// connection broke off mid-packet (`Invalid NAL unit size`, `Packet
  /// corrupt`) and only then was the video reopened with fresh ones. Past
  /// that time (a minute before, to be safe), the return reopens at once.
  bool _addressesExpired() {
    final until = _addressesGoodUntil();
    return until != null && DateTime.now().isAfter(until);
  }

  /// A minute before the time the addresses are signed until; null if they
  /// carry none (a live stream, a file).
  DateTime? _addressesGoodUntil() {
    if (isLive) return null;
    final source = dataSource;
    if (source is! NetworkSource) return null;
    final value = Uri.tryParse(source.videoSource)?.queryParameters['deadline'];
    final seconds = value == null ? null : int.tryParse(value);
    if (seconds == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(
      seconds * 1000,
    ).subtract(const Duration(minutes: 1));
  }

  Timer? _expiryWatch;

  /// The addresses are good for two hours, and only a return from the
  /// background looked at the time. A video of four hours played on in the
  /// foreground past it: a log showed, two hours to the half minute after
  /// the addresses were given, mpv's stream cut at one byte three times in
  /// twenty seconds ("Stream ends prematurely"), a packet cut in two
  /// ("Invalid NAL unit size"), and the video reopened only once mpv gave
  /// the file up, forty seconds on.
  ///
  /// Set as a video's addresses are (a reopening's too, so it comes again
  /// two hours later): at that time the video is reopened with new ones,
  /// where it is, before the old ones fail.
  void _watchAddresses() {
    _expiryWatch?.cancel();
    _expiryWatch = null;
    final until = _addressesGoodUntil();
    if (until == null) return;
    final left = until.difference(DateTime.now());
    // Past it as they are given: not this timer's to mend, and a reopening
    // that got the same again would go round.
    if (left <= Duration.zero) return;
    _expiryWatch = Timer(left, _reopenBeforeExpiry);
  }

  void _reopenBeforeExpiry() {
    _expiryWatch = null;
    final player = _videoPlayerController;
    final reopen = onStreamBrokeOff;
    // Without the page there are no new addresses to be had.
    if (player == null || _playerCount == 0 || reopen == null) return;
    void lookAgain(Duration after) =>
        _expiryWatch = Timer(after, _reopenBeforeExpiry);
    // Away: the return looks at the time ([_backFromAway]), where there is
    // one (not after a pull of the control center); looked at again in case.
    if (_backgroundSince != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      lookAgain(const Duration(seconds: 2));
      return;
    }
    final duration = player.state.duration;
    final at = player.state.position;
    // Played to the end, there is nothing to reopen (at the last frame a
    // reopening showed no picture). Looked at again all the same: logs
    // showed such a video started once more from its beginning, twenty
    // minutes on, read the dead addresses (HTTP 403 from every node, "Seek
    // failed", for forty seconds until the page was left), as nothing
    // looked at the time any more.
    if (playerStatus.isCompleted ||
        (duration > Duration.zero &&
            duration - at < const Duration(seconds: 1))) {
      lookAgain(const Duration(seconds: 1));
      return;
    }
    // Paused, nothing is read and nothing fails: a reopening would start
    // the sound. Looked at again until it plays.
    if (!player.state.playing) {
      lookAgain(const Duration(seconds: 2));
      return;
    }
    Utils.reportError(
      '[地址到期] 播放地址快到期了，在 ${_seconds(at)} 换新地址重新打开',
    );
    SmartDialog.showToast(
      '播放地址到期，换新地址继续播放',
      displayTime: const Duration(milliseconds: 800),
    );
    reopen(at);
  }

  /// A rebuild of the decoder waits for resumed: it decodes from the cache
  /// at once, and frames decoded before the app is up may fail as in the
  /// background.
  Player? _reseedOnResume;

  void _backFromAway(Player? player) {
    final since = _backgroundSince;
    if (since == null) return;
    _backgroundSince = null;
    _backAt = DateTime.now();
    _endResumeWatch();
    _startup?.mark('回到前台');
    final trace = _bgTrace;
    // On every return, however short the time away (a cheap self-connect):
    // before mpv has played what it buffered and asks the proxy for more.
    if (_ripperProxy case final proxy?) {
      proxy.revive().then((revival) {
        trace?.mark(
          switch (revival) {
            ProxyRevival.alive => '加速代理正常',
            ProxyRevival.relistened => '加速代理的端口被系统收回，已在原端口重新监听',
            ProxyRevival.failed =>
              '加速代理恢复失败（之后断流会换新代理重新加载）：${proxy.reviveError}',
          },
          notable: revival != ProxyRevival.alive,
        );
        // Worth a log entry however short the time away.
        if (revival != ProxyRevival.alive && trace != null && !trace.done) {
          _reportBackgroundLater(const Duration(seconds: 6));
        }
      });
    }
    final away = DateTime.now().difference(since);
    // Connections idle through a long trip may have died without a word (a
    // NAT mapping gone): proxies made from now on start on fresh ones. The
    // proxy playing keeps the client it has, which stays open.
    if (away > const Duration(minutes: 1)) {
      _ripperClient = BtrRangeProxy.newClient();
    }
    // 弱网模式's connections to the nodes ([keepCdn]): open again now, not
    // at the next look in up to 40 s.
    if (_keepTimer != null) _keepTick();
    // Played to the end: nothing to resume (a log showed the end reopened,
    // and the reopen at the last frame showed no picture).
    final ended =
        player != null &&
        (playerStatus.isCompleted ||
            (player.state.duration > Duration.zero &&
                player.state.duration - player.state.position <
                    const Duration(seconds: 1)));
    if (player != null && ended && _addressesExpired()) {
      trace?.mark('视频地址已过期，但已经播完，不重新打开');
      // Until it is played again ([_reopenBeforeExpiry]): the watch's own
      // time came while the app was away.
      _expiryWatch ??= Timer(const Duration(seconds: 1), _reopenBeforeExpiry);
    } else if (player != null && _addressesExpired()) {
      // Nothing of the old file to mend: a fresh open, decoder and all.
      _videoOffFor = null;
      _hwFailedAway = false;
      final at = player.state.position;
      trace?.mark(
        '离开 ${away.inMinutes} 分钟，视频地址已过期，换新地址从 ${_seconds(at)} 重新打开',
        notable: true,
      );
      if (trace != null && !trace.done) {
        _reportBackgroundLater(const Duration(seconds: 6));
      }
      Timer.run(() {
        if (!identical(_videoPlayerController, player) || _playerCount == 0) {
          return;
        }
        if (onStreamBrokeOff case final reopen?) {
          reopen(at);
        } else {
          refreshPlayer(at: at);
        }
      });
      return;
    }
    // Before the check of the time away: a track turned off is turned on
    // again after however short a trip.
    final videoBack = player != null && _videoBackOn(player, reseed: true);
    // A log showed a trip of under two seconds, paused, and play pressed
    // back in the app: the decoder failed then, and the picture stood still
    // with the sound going on. A failure mpv reported while away has the
    // decoder rebuilt however short the trip; one after the return is
    // caught as it comes ([_onHwDecodeFailed]).
    final hwFailed = _hwFailedAway;
    _hwFailedAway = false;
    if (player == null ||
        (away < const Duration(seconds: 2) && !videoBack && !hwFailed)) {
      return;
    }
    trace?.mark(
      '开始回到前台，离开 ${away.inSeconds}s ${_videoState(player)}'
      '${hwFailed && !videoBack ? '（离开时硬件解码失败过）' : ''}',
    );
    if (videoBack) {
      trace?.mark(
        _videoComingOn == null
            ? '重新打开视频轨，用新的视频解码器'
            : '重新打开视频轨：先让加速代理取好那里的音视频',
      );
    } else {
      _reseedOnResume = player;
    }
    _sampleLater(player, const Duration(seconds: 1), '回来 1 秒');
    _sampleLater(player, const Duration(seconds: 3), '回来 3 秒');
    if (player.state.playing) {
      // Longer where the track is still to come on: what became of it is
      // said up to seven seconds from here ([_videoOnPrepared]).
      _reportBackgroundLater(
        Duration(seconds: _videoComingOn == null ? 6 : 9),
      );
    } else {
      _traceNextPlay = true;
      // Logged once the video starts again (see the playing listener), or
      // after two minutes if it does not.
      _reportBackgroundLater(const Duration(minutes: 2));
    }
  }

  /// iOS invalidates the hardware decoder sessions (VideoToolbox) of an app
  /// in the background. Back in the foreground the decoder gave no pictures:
  /// the log of such a trip showed playback started, data arriving, and the
  /// playhead and A-V sync standing still (the default display-resample
  /// sync moves the playhead with the picture; audio sync plays the sound on
  /// under a still picture). A pause and resume changed nothing.
  /// A change of hwdec has mpv build a new decoder and, in the same step,
  /// seek to the picture last shown, which starts the decoder on a keyframe,
  /// from the cache.
  ///
  /// mpv seeks only if it knows that picture, and it does not while a seek
  /// is on its way. The rebuild used to go through the software decoder
  /// (hwdec no, 300 ms, hwdec back, then a seek of the app's): the first
  /// change's seek, decoding in software from the keyframe (up to 5 s of
  /// pictures, a second and more for 4K), was still going at the second,
  /// so the new hardware decoder got the packets that came next, from the
  /// middle of a group of pictures. ffmpeg found none of their references
  /// ("Could not find ref with POC"), VideoToolbox failed them (-17694),
  /// and after three mpv gave the decoder up, before the app's seek came.
  /// Logs showed some thirty returns end on the software decoder that way,
  /// nearly every one of a 4K video, and a retry a second later meet the
  /// same.
  ///
  /// Now the value is changed to another spelling of the same decoder (a
  /// list naming it twice, and back the next time: a value that is the same
  /// would be no change), once no seek is on its way.
  void _reseedDecoder(Player player) {
    final hw = hwdec;
    if (onlyPlayAudio.value || hw == null || hw == 'no') return;
    if (_reseeding) return;
    if (isLive) {
      // A live stream cannot be seeked (mpv: "Cannot seek in this stream"),
      // so the new decoder got no keyframe to start on: logs showed the
      // playhead and the frame count stand still for seconds after such a
      // rebuild, and a third of the trips end on the software decoder. The
      // stream is opened again instead, which starts on a keyframe with a
      // decoder of its own; only where the decoder did fall back, as that
      // costs a second or two of spinner.
      if (!_fellBack(player, hw) || !player.state.playing) return;
      _bgTrace?.mark(
        '直播不能跳转：重新打开直播流，用新的硬件解码器'
        '（解码器 ${_decoderNow(player)}）',
      );
      refreshPlayer();
      return;
    }
    _reseeding = true;
    () async {
      bool current() =>
          identical(_videoPlayerController, player) && _playerCount != 0;
      try {
        _bgTrace?.mark(
          '重建硬件解码器，从 ${_seconds(player.state.position)} 前的关键帧重新解码',
        );
        var waited = 0;
        while (_mpvSeeking(player) && waited < 3000) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          waited += 100;
          if (!current()) return;
        }
        final settled = !_mpvSeeking(player);
        if (waited > 0) {
          _bgTrace?.mark(
            settled ? '等上一次跳转结束 ${waited}ms' : '上一次跳转 ${waited}ms 还没结束，照常重建',
          );
        }
        final at = player.state.position;
        _appMovesPlayhead(at);
        try {
          final now = player.getProperty('options/hwdec');
          player.setProperty('hwdec', now == hw ? '$hw,$hw' : hw);
        } catch (_) {
          return;
        }
        // mpv did not seek (it knew no picture to seek to): the app does,
        // as before. The decoder may be given packets from the middle of a
        // group until this comes; thirty failed frames are let pass now.
        if (!settled) await player.seek(at);
      } finally {
        _reseeding = false;
      }
      // Logs showed the first rebuild after a short trip fail as well (the
      // new decoder's frames failing as in the background), a second one a
      // moment later hold. A failure that mpv reports is caught as it comes
      // ([_onHwDecodeFailed]); this looks once more in case none is.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      if (current()) _rebuildIfSoftware(player, '重建后仍是软件解码');
    }();
  }

  /// Set while [_reseedDecoder] changes hwdec and seeks: the old decoder's
  /// last failures are not new ones.
  bool _reseeding = false;

  /// A seek is on its way (mpv's `seeking`: until the picture and the sound
  /// have started again).
  static bool _mpvSeeking(Player player) {
    try {
      return player.getProperty('seeking') == 'yes';
    } catch (_) {
      return false;
    }
  }

  /// mpv said a hardware decode failed while the app was away: the decoder
  /// is rebuilt on the return however short the trip ([_backFromAway]).
  bool _hwFailedAway = false;

  Timer? _hwFailWatch;

  /// When [_rebuildIfSoftware] rebuilt the decoder lately, to stop at three
  /// a minute: a video the hardware decoder truly cannot do would otherwise
  /// be rebuilt on and on.
  final _hwRebuilds = <DateTime>[];

  /// iOS invalidates the hardware decoder's sessions (VideoToolbox, -12903
  /// and -12909) of an app that is not active, and not only after a long
  /// trip: logs showed it after a second away, after a pull of the control
  /// center, and on the first frames decoded once back. mpv then goes on
  /// with the software decoder, which starts at the next keyframe only, so
  /// the picture stands still for seconds with the sound going on. Rather
  /// than guess from how long the app was away, the failure mpv reports is
  /// acted on: away, the decoder is rebuilt on the return; in the
  /// foreground, at once, from the cache.
  void _onHwDecodeFailed(Player player) {
    if (_reseeding || !identical(_videoPlayerController, player)) return;
    if (_backgroundSince != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _hwFailedAway = true;
      return;
    }
    _lookAtDecoderSoon(player, '前台播放中硬件解码失败');
  }

  /// When the failures being waited out began ([_lookAtDecoderSoon]).
  DateTime? _hwFailSince;

  /// Looks at the decoder ([_rebuildIfSoftware]) half a second after the
  /// last of a run of calls, two seconds after the first at the latest.
  ///
  /// mpv tries the hardware decoder on thirty frames, then its copy mode on
  /// thirty, then software. The look used to come half a second after the
  /// first failure, with the failures up to then ignored: half a second is
  /// thirty frames at 60 a second and fifteen at 30, so it could come while
  /// mpv was still trying, find the hardware decoder, and with no failure
  /// after mpv's change (the copy mode works) nothing looked again. Logs
  /// showed live streams watched on the copy mode for half an hour, and
  /// videos on the software decoder, with no trip to the background before.
  void _lookAtDecoderSoon(Player player, String why) {
    final now = DateTime.now();
    final since = _hwFailSince ??= now;
    _hwFailWatch?.cancel();
    _hwFailWatch = Timer(
      now.difference(since) > const Duration(seconds: 2)
          ? Duration.zero
          : const Duration(milliseconds: 500),
      () {
        _hwFailSince = null;
        _rebuildIfSoftware(player, why);
      },
    );
  }

  /// mpv has a picture of a new kind, which a change of decoder gives too:
  /// one that came without a failed frame is seen here (the hardware
  /// decoder not made at all as a video opens, which mpv says once and in
  /// other words). Only for what VideoToolbox decodes in the ffmpeg the app
  /// is built with: any other video is the software decoder's for good.
  void _onNewPicture(Player player) {
    if (!Platform.isIOS ||
        _reseeding ||
        !identical(_videoPlayerController, player) ||
        _backgroundSince != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        (_hwFailWatch?.isActive ?? false)) {
      return;
    }
    final hw = hwdec;
    if (hw == null || hw == 'no' || !_fellBack(player, hw)) return;
    final String codec;
    try {
      codec = player.getProperty('video-format');
    } catch (_) {
      return;
    }
    if (codec != 'hevc' && codec != 'h264') return;
    _lookAtDecoderSoon(player, '没有解码失败，解码器却不是硬件解码');
  }

  /// When the app last came back ([_backFromAway]).
  DateTime? _backAt;

  /// When a live stream was last left on the decoder mpv fell back to
  /// ([_rebuildIfSoftware]), for one log entry a minute.
  DateTime _liveLeftAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Rebuilds the decoder ([_reseedDecoder]) if it is the software one where
  /// the hardware one is wanted, and logs it.
  void _rebuildIfSoftware(Player player, String why) {
    if (_reseeding ||
        !identical(_videoPlayerController, player) ||
        _playerCount == 0) {
      return;
    }
    final hw = hwdec;
    if (onlyPlayAudio.value || hw == null || hw == 'no') return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _hwFailedAway = true;
      return;
    }
    // '' with the video track off: nothing to rebuild.
    if (!_fellBack(player, hw)) return;
    final decoder = _decoderNow(player);
    // A live stream has only one cure, to be opened again
    // ([_reseedDecoder]): four to seven seconds without a picture, where
    // the decoder mpv fell back to plays on at the next keyframe. Worth it
    // after a trip away, when the picture stands still anyway. Not while
    // it is watched: logs showed a stream opened again twice in its first
    // half minute (VideoToolbox failing the frames it was joined at,
    // -12909), and one two minutes in. The next return mends it.
    final now = DateTime.now();
    final back = _backAt;
    if (isLive &&
        (back == null || now.difference(back) > const Duration(seconds: 10))) {
      if (now.difference(_liveLeftAt) > const Duration(minutes: 1)) {
        _liveLeftAt = now;
        Utils.reportError(
          '[解码器恢复] $why：直播在前台，留在 $decoder，不重新打开直播流 '
          '${_videoState(player)}',
        );
      }
      return;
    }
    var trace = _bgTrace;
    if (trace == null || trace.done) {
      // Not around a trip already logged: a log of its own.
      trace = _bgTrace = _BackgroundTrace('解码器恢复')
        ..mark('$why ${_videoState(player)}');
      _sampleLater(player, const Duration(seconds: 1), '1 秒后');
      _sampleLater(player, const Duration(seconds: 3), '3 秒后');
      _reportBackgroundLater(const Duration(seconds: 4));
    } else {
      trace.mark('$why（解码器 $decoder）', notable: true);
      // A trip under two seconds plans no report of its own; the earliest
      // planned one goes, the later ones find it done.
      _sampleLater(player, const Duration(seconds: 2), '重建后 2 秒');
      _reportBackgroundLater(const Duration(seconds: 4));
    }
    _hwRebuilds.removeWhere(
      (at) => now.difference(at) > const Duration(minutes: 1),
    );
    if (_hwRebuilds.length >= 3) {
      trace.mark('一分钟内已重建 3 次，不再重建，留在 $decoder');
      return;
    }
    _hwRebuilds.add(now);
    _reseedDecoder(player);
  }

  static String _decoderNow(Player player) {
    try {
      return player.getProperty('hwdec-current');
    } catch (_) {
      return '?';
    }
  }

  /// Whether mpv has left the decoder asked for ([hw], the setting) for the
  /// one it tries next: the software decoder ("no"), or before that the
  /// copy mode of the hardware one ("videotoolbox-copy": decoded by the
  /// hardware, then copied out of it picture by picture).
  ///
  /// Only "no" was looked for while mpv gave a decoder up after three
  /// failed frames: the copy mode failed its three as fast, in the
  /// background, and software it was. With thirty let pass
  /// (vd-lavc-software-fallback, for the frames a rebuilt decoder is given
  /// from the middle of a group) a trip of two seconds was over before the
  /// copy mode had failed thirty, and back in the foreground it works: a
  /// log showed a live stream stay on it, its picture still for two seconds
  /// and more after the return, with nothing done about it.
  static bool _fellBack(Player player, String hw) {
    final now = _decoderNow(player);
    return now == 'no' || (now.endsWith('-copy') && !hw.endsWith('-copy'));
  }

  /// The player whose video track [_videoOff] turned off.
  Player? _videoOffFor;

  /// Turns the track back on when the app comes back, should the page not
  /// say so ([onAppLifecycle] is told by the video page only while it is
  /// on top): a log showed a trip begun with the track already off.
  AppLifecycleListener? _resumeWatch;

  /// Frames decoded in the background fail (VideoToolbox -12903, within a
  /// fifth of a second of leaving) and mpv goes on with the software
  /// decoder, decoding pictures no one sees. Playing there for long (the
  /// sound listened to), the video track is turned off as 听视频 does, and
  /// on return turning it on has mpv build a whole new video decoder.
  ///
  /// Not at once: a track turned on again starts from the network (the
  /// cache drops a track turned off), and logs of short trips with playback
  /// going on showed that wait, 1.5 to 3 s of spinner with the sound
  /// stopped too (mpv holds the sound for the picture to catch up). Back
  /// within [_videoOffAfter], the decoder is rebuilt from the cache instead
  /// ([_hwFailedAway]), as after a trip taken paused: picture in about half
  /// a second. Paused, the app sleeps and decodes nothing; the timer then
  /// runs only on the way back, and finds the trip over.
  static const _videoOffAfter = Duration(seconds: 5);

  void _videoOffInBackgroundSoon(Player player, String note) {
    final since = _backgroundSince;
    if (since == null) return;
    Future<void>.delayed(_videoOffAfter, () {
      if (!identical(_backgroundSince, since)) return;
      // The app's own state too: a return the video page was not told of
      // leaves [_backgroundSince] set.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        return;
      }
      if (player.state.playing) _videoOff(player, note);
    });
  }

  /// Playback started in the background (from the lock screen, say), after
  /// [_videoOffInBackgroundSoon] looked.
  void _videoOffIfAway(Player player) {
    if (_backgroundSince == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    _videoOffInBackgroundSoon(player, '在后台播放超过 5 秒，关掉视频轨（不解码画面）');
  }

  /// Not while the PiP window shows the picture.
  void _videoOff(Player player, String note) {
    final hw = hwdec;
    if (onlyPlayAudio.value || hw == null || hw == 'no') return;
    if (!identical(_videoPlayerController, player) || _playerCount == 0) {
      return;
    }
    if (IOSPipHelper.isActive || identical(_videoOffFor, player)) return;
    try {
      if (player.getProperty('vid') == 'no') return;
      player.setProperty('file-local-options/vid', 'no');
    } catch (_) {
      return;
    }
    _videoOffFor = player;
    _bgTrace?.mark(note);
    _watchForResume();
  }

  void _watchForResume() {
    _resumeWatch ??= AppLifecycleListener(
      // After the pages have been told (nothing left to do then).
      onShow: () => Timer.run(() {
        if (_backgroundSince != null) {
          _bgTrace?.mark('视频页没收到回到前台', notable: true);
          _backFromAway(_videoPlayerController);
        }
        _endResumeWatch();
      }),
    );
  }

  void _endResumeWatch() {
    _resumeWatch?.dispose();
    _resumeWatch = null;
  }

  /// Turns on the track [_videoOff] turned off: true if it did, or is
  /// about to ([_videoOnPrepared]). Not when another video has been loaded
  /// since (its track is on, and its decoder may have failed in the
  /// background).
  ///
  /// [reseed]: the new decoder is looked at once the track is on
  /// ([_reseedIfSoftware]).
  bool _videoBackOn(Player player, {bool reseed = false}) {
    final off = _videoOffFor;
    _videoOffFor = null;
    if (!identical(off, player)) return false;
    try {
      if (player.getProperty('vid') != 'no') return false;
    } catch (_) {
      return false;
    }
    // The track it had: "auto" is the file's first, the quality the video
    // was opened on, which it may have been changed from since.
    final vid = identical(_qualitiesOf, player) ? _vidWanted ?? 'auto' : 'auto';
    final proxy = _ripperProxy;
    final url = identical(_qualitiesOf, player)
        ? _qualityTracks[playingVideoQuality]?.url
        : _videoAtProxy;
    // Paused, there is no sound to keep going.
    if (proxy != null && url != null && !isLive && player.state.playing) {
      _videoOnPrepared(player, proxy, url, vid, reseed: reseed);
      return true;
    }
    try {
      player.setProperty('file-local-options/vid', vid);
    } catch (_) {
      return false;
    }
    if (reseed) _reseedIfSoftware(player);
    return true;
  }

  /// The proxy's address of the video of the file playing, as it was
  /// opened; null if it does not come through the proxy.
  String? _videoAtProxy;

  /// The turn of [_videoOnPrepared] on its way; null when none is.
  int? _videoComingOn;
  int _videoOnTurns = 0;

  /// Turns the video track on with the sound going on.
  ///
  /// mpv reads every track anew when one is selected, from the keyframe
  /// before where playback is, and drops what it had buffered (a "refresh
  /// seek"): the sound it has queued lasts a fraction of a second, and logs
  /// of three returns from the background showed what followed: the sound
  /// device run dry 0.2 s after the track was turned on (two of them), a
  /// spinner of 0.1 to 1.7 s, the playhead standing still through the
  /// longest, and the picture 1 to 2.2 s after the return.
  /// As for a change of quality ([switchVideoStream]): the proxy first
  /// fetches what mpv will ask for there, video and audio, the sound
  /// playing on meanwhile with the track still off, and mpv does not wait
  /// for a second of cache (cache-pause) until the picture is there.
  /// Unready in two seconds: turned on as before.
  Future<void> _videoOnPrepared(
    Player player,
    BtrRangeProxy proxy,
    String url,
    String vid, {
    required bool reseed,
  }) async {
    final turn = ++_videoOnTurns;
    _videoComingOn = turn;
    final trace = _bgTrace;
    final clock = Stopwatch()..start();
    final soundFrom = _soundAt(player);
    bool current() =>
        _videoComingOn == turn &&
        identical(_videoPlayerController, player) &&
        _playerCount != 0;
    String read(String name) {
      try {
        return player.getProperty(name);
      } catch (_) {
        return '';
      }
    }

    String? cachePause;
    try {
      var ready = false;
      try {
        ready = await proxy
            .prepareSwitch(
              url,
              // Where playback will be when the proxy has it.
              player.state.position + const Duration(milliseconds: 1200),
              wait: const Duration(milliseconds: 1500),
            )
            .timeout(const Duration(seconds: 2), onTimeout: () => false);
      } catch (_) {}
      final prepared = clock.elapsedMilliseconds;
      if (!current()) return;
      // Left again meanwhile, and not to the PiP window: off as it was,
      // for the next return.
      if (_backgroundSince != null && !IOSPipHelper.isActive) {
        _videoOffFor = player;
        _watchForResume();
        trace?.mark('又切到后台，视频轨留着不开');
        return;
      }
      try {
        if (ready && identical(_ripperProxy, proxy)) {
          cachePause = read('cache-pause');
          player.setProperty('file-local-options/cache-pause', 'no');
        }
        player.setProperty('file-local-options/vid', vid);
      } catch (_) {
        return;
      }
      if (reseed) _reseedIfSoftware(player);
      trace?.mark(
        ready
            ? '加速代理准备了 ${prepared}ms，打开视频轨'
            : '加速代理 ${prepared}ms 没准备好，照旧直接打开视频轨',
        notable: !ready,
      );
      // Until the picture is there, and a second more for what mpv reads
      // ahead: cache-pause back on at once would wait on a thin cache.
      int? shown;
      for (var waited = 0; waited < 5000; waited += 100) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (!current()) return;
        if (read('video-params/w').isNotEmpty) {
          shown = clock.elapsedMilliseconds;
          break;
        }
      }
      final soundNow = _soundAt(player);
      final rate = player.state.rate <= 0 ? 1.0 : player.state.rate;
      final behind = shown == null || soundFrom == null || soundNow == null
          ? null
          : clock.elapsedMilliseconds / 1000 - (soundNow - soundFrom) / rate;
      // Every such return is logged for now: what the phone does with this
      // has not been seen.
      trace?.mark(
        '${shown == null ? '打开视频轨 5 秒没有画面' : '回来 ${shown}ms 出画面'}'
        '${behind == null ? '' : '，这期间声音比时钟少走 ${behind.toStringAsFixed(1)}s'} '
        '${_videoState(player)}',
        notable: true,
      );
      if (cachePause != null) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    } finally {
      if (_videoComingOn == turn) _videoComingOn = null;
      // The option is the file's, and ends with it otherwise.
      if (cachePause != null &&
          cachePause.isNotEmpty &&
          turn == _videoOnTurns &&
          identical(_videoPlayerController, player)) {
        try {
          player.setProperty('file-local-options/cache-pause', cachePause);
        } catch (_) {}
      }
    }
  }

  /// The PiP window shows the picture: a track turned off in the background
  /// is turned on for it.
  void onIOSPipActive() {
    final player = _videoPlayerController;
    if (player == null) return;
    if (_videoBackOn(player)) {
      _bgTrace?.mark('画中画打开，重新打开视频轨');
    } else if (_backgroundSince != null) {
      // How long after leaving the window comes: not known from any log.
      _bgTrace?.mark('画中画打开');
    }
  }

  // ---------------------------------------------------------------------
  // A change of quality without opening the video again.

  /// The player whose file holds the video's other qualities as tracks of
  /// their own ([_withOtherQualities]).
  Player? _qualitiesOf;

  /// Of that file: each quality's address at the proxy, the first of its
  /// CDN addresses (which stream of that quality it is), and the title its
  /// track has; no title for the quality the file was opened on.
  final _qualityTracks = <int, ({String url, String stream, String? title})>{};

  /// The quality playing, of [_qualityTracks].
  int? playingVideoQuality;

  /// The video track changed to (mpv's id), for when it is turned off and
  /// on again ([_videoBackOn]); null on the one the file was opened on.
  String? _vidWanted;

  bool _switchingStream = false;

  /// A change of the video track is on its way ([switchVideoStream]).
  bool get switchingVideoStream => _switchingStream;

  static String _trackTitle(int quality) => 'btrq$quality';

  /// [edl] (the video, then the audio), with the video's other qualities
  /// after them, each a stream mpv opens only when its track is selected
  /// ("!delay_open"): what mpv's own youtube-dl hook does to offer every
  /// format of a video as a track. Their addresses are registered at the
  /// proxy, which fetches nothing of them until one is changed to. No
  /// length is given for them (the hook gives one): the file's duration
  /// stays what its first video and its audio say, as before.
  ///
  /// A change of quality used to open the video again, two or three
  /// seconds of spinner with the sound stopped. Selecting another video
  /// track leaves the sound alone: mpv takes the picture down, reads the
  /// new stream from the keyframe before where playback is, and shows it
  /// once it has caught up (player/video.c: "video was just enabled via
  /// track switching - skip to current time").
  String _withOtherQualities(
    Player player,
    DataSource source,
    String edl,
    String first,
  ) {
    _qualitiesOf = null;
    _qualityTracks.clear();
    _vidWanted = null;
    playingVideoQuality = null;
    final proxy = _ripperProxy;
    if (proxy == null ||
        source is! NetworkSource ||
        !Pref.threadRipperSeamlessQuality) {
      return edl;
    }
    final quality = source.videoQuality;
    final others = source.videoAlternates;
    final stream = source.videoCandidates?.firstOrNull;
    if (quality == null || others == null || others.isEmpty || stream == null) {
      return edl;
    }
    final out = StringBuffer(edl);
    for (final other in others) {
      if (other.quality == quality ||
          other.candidates.isEmpty ||
          _qualityTracks.containsKey(other.quality)) {
        continue;
      }
      final String url;
      try {
        url = proxy.register(other.candidates, lazy: true);
      } catch (_) {
        continue;
      }
      final title = _trackTitle(other.quality);
      out
        ..write(';!new_stream;!no_clip;!no_chapters;')
        ..write('!delay_open,media_type=video,codec=${other.codec}')
        ..write(other.width == null ? '' : ',w=${other.width}')
        ..write(other.height == null ? '' : ',h=${other.height}')
        ..write(other.fps == null ? '' : ',fps=${other.fps}')
        ..write(';!track_meta,title=%${title.length}%$title;')
        ..write('%${url.length}%$url');
      _qualityTracks[other.quality] = (
        url: url,
        stream: other.candidates.first,
        title: title,
      );
    }
    if (_qualityTracks.isEmpty) return edl;
    _qualityTracks[quality] = (url: first, stream: stream, title: null);
    _qualitiesOf = player;
    playingVideoQuality = quality;
    return out.toString();
  }

  /// mpv's id of the video track that is [quality], of the file playing.
  String? _vidOf(Player player, int quality) {
    final wanted = _qualityTracks[quality];
    if (wanted == null) return null;
    for (final track in player.state.tracks.video) {
      if (track.id == 'auto' || track.id == 'no') continue;
      final title = track.title ?? '';
      if (wanted.title == null
          ? !title.startsWith('btrq')
          : title == wanted.title) {
        return track.id;
      }
    }
    return null;
  }

  /// Changes the video playing to its stream of [quality], which [source]
  /// describes (what a reopening would be given), with the sound going on:
  /// true once the new picture is there. False if it cannot be done that
  /// way, or the picture did not come: the caller opens the video again.
  ///
  /// The proxy first fetches what mpv will ask of the new stream where
  /// playback will be, and the audio's windows there: mpv reads every track
  /// anew from that time when one is selected and drops what it had
  /// buffered, and with that at hand the sound it has queued lasts until
  /// the audio is read again. Should it not, mpv would wait for a second of
  /// cache with the sound stopped (cache-pause): turned off for the change.
  Future<bool> switchVideoStream(int quality, NetworkSource source) async {
    final player = _videoPlayerController;
    final proxy = _ripperProxy;
    final to = _qualityTracks[quality];
    final from = playingVideoQuality;
    if (player == null ||
        proxy == null ||
        to == null ||
        from == null ||
        from == quality ||
        !identical(_qualitiesOf, player) ||
        _switchingStream ||
        _videoComingOn != null ||
        _processing ||
        isLive ||
        onlyPlayAudio.value ||
        identical(_videoOffFor, player) ||
        to.stream != source.videoCandidates?.firstOrNull ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return false;
    }
    // 弱网模式's count of the seconds playback has waited
    // ([_watchFlightPicture]) was the quality before's: the one it changes
    // to starts from nothing, or one change is followed by a second.
    _flightWaited = 0;
    _flightLowerAsked = false;
    // And what is ahead is dropped with it ([_setPace]).
    _pace.changed();
    bool current() =>
        identical(_videoPlayerController, player) &&
        identical(_ripperProxy, proxy) &&
        identical(_qualitiesOf, player) &&
        _playerCount != 0;
    String read(String name) {
      try {
        return player.getProperty(name);
      } catch (_) {
        return '';
      }
    }

    _switchingStream = true;
    final clock = Stopwatch()..start();
    String? cachePause;
    try {
      // Where playback will be when the proxy has it ready.
      final ready = await proxy.prepareSwitch(
        to.url,
        player.state.position + const Duration(milliseconds: 1200),
      );
      final prepared = clock.elapsedMilliseconds;
      if (!ready || !current()) return false;
      final id = _vidOf(player, quality);
      if (id == null) return false;
      final at = player.state.position;
      try {
        cachePause = read('cache-pause');
        player
          ..setProperty('file-local-options/cache-pause', 'no')
          ..setProperty('file-local-options/vid', id);
      } catch (_) {
        return false;
      }
      _vidWanted = to.title == null ? null : id;
      // The picture is taken down, then there again with the new stream's
      // first frame at the time playback is at.
      var gone = false;
      int? shown;
      for (var waited = 0; waited < 5000; waited += 100) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (!current()) return false;
        if (read('video-params/w').isEmpty) {
          gone = true;
        } else if (gone || waited >= 500) {
          shown = clock.elapsedMilliseconds;
          break;
        }
      }
      final onTrack = read('current-tracks/video/id') == id;
      final size = '${read('video-params/w')}x${read('video-params/h')}';
      if (shown == null || !onTrack) {
        Utils.reportError(
          '[画质切换] 不重新加载的切换没成：$from → $quality，'
          '准备 ${prepared}ms，5 秒内${shown == null ? '没有新画面' : '视频轨不是要的那条'}，'
          '改为重新加载 ${_videoState(player)}',
        );
        return false;
      }
      playingVideoQuality = quality;
      dataSource = source;
      Utils.reportError(
        '[画质切换] 不重新加载：$from → $quality（$size），位置 ${_seconds(at)}，'
        '准备 ${prepared}ms，换轨后 ${shown - prepared}ms 出新画面，'
        '解码器 ${_decoderNow(player)}',
      );
      return true;
    } finally {
      _switchingStream = false;
      // Whatever became of the change, while this player lives (the option
      // is the file's, and ends with it otherwise).
      if (cachePause != null &&
          cachePause.isNotEmpty &&
          identical(_videoPlayerController, player)) {
        try {
          player.setProperty('file-local-options/cache-pause', cachePause);
        } catch (_) {}
      }
    }
  }

  /// The new video decoder should be the hardware one; if it is the
  /// software one, the old rebuild.
  void _reseedIfSoftware(Player player) {
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      _rebuildIfSoftware(player, '新的视频解码器是软件解码，改用重建硬件解码器');
    });
  }

  DeviceOrientation? _orientation;
  late final checkIsAutoRotate = Platform.isAndroid && mode != .gravity;
  StreamSubscription<OrientationParams>? _orientationListener;

  void _stopOrientationListener() {
    _orientationListener?.cancel();
    _orientationListener = null;
  }

  void _onOrientationChanged(OrientationParams param) {
    _orientation = param.orientation;
    if (Platform.isIOS && !visible) return;
    if (controlsLock.value) return;
    final orientation = param.orientation;
    final isFullScreen = this.isFullScreen.value;
    if (checkIsAutoRotate &&
        param.isAutoRotate != true &&
        (!isFullScreen ||
            _isVertical ||
            orientation == .portraitUp ||
            orientation == .portraitDown)) {
      return;
    }
    switch (orientation) {
      case .portraitUp:
        if (!horizontalScreen && !_isVertical && isFullScreen) {
          if (!isManualFS) {
            triggerFullScreen(status: false, orientation: orientation);
          }
        } else {
          portraitUpMode();
        }
      case .portraitDown:
        if (!horizontalScreen) return;
        portraitDownMode();
      case .landscapeLeft:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeLeftMode();
        }
      case .landscapeRight:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeRightMode();
        }
    }
  }

  // 添加一个私有构造函数
  PlPlayerController._() {
    if (PlatformUtils.isMobile && !DeviceUtils.isChromeOS) {
      _orientationListener = NativeDeviceOrientationPlatform.instance
          .onOrientationChanged(
            checkIsAutoRotate: checkIsAutoRotate,
            angleDegrees: Platform.isAndroid ? Pref.angleDegrees : null,
          )
          .listen(_onOrientationChanged);
    }

    if (!Accounts.heartbeat.isLogin || Pref.historyPause) {
      enableHeart = false;
    }

    if (Platform.isAndroid && autoPiP) {
      if (DeviceUtils.sdkInt < 31) {
        final func = Runnable.implement($Runnable(run: _onUserLeaveHint));
        AndroidHelper$ToDart.onUserLeaveHint = func;
        func.release();
      } else {
        _isAutoEnterPip = true;
      }
    } else if (Platform.isIOS && autoPiP && IOSPipHelper.isAvailable) {
      _isAutoEnterPip = true;
    }
  }

  void _onUserLeaveHint() {
    if (playerStatus.isPlaying && _isCurrVideoPage) {
      enterPip();
    }
  }

  // 获取实例 传参
  static PlPlayerController getInstance({bool isLive = false}) {
    // 如果实例尚未创建，则创建一个新实例
    return (_instance ??= PlPlayerController._())
      ..isLive = isLive
      .._playerCount += 1;
  }

  bool _processing = false;
  bool get processing => _processing;

  /// The video's texture keeps the last frame it was given. On a switch to
  /// another video (the next in a list, another part) the page shows the new
  /// title at once, while the old picture stayed up until mpv was handed the
  /// new file: after the play address was fetched and the thread-ripper
  /// proxy had started. Hidden from the switch on; [Player.open] hides it
  /// itself from then (its size goes to 0 until the new file's first frame).
  final RxBool stalePicture = false.obs;

  /// Called as the page switches to another video.
  void hideStalePicture() {
    if (_videoPlayerController != null) stalePicture.value = true;
  }

  // offline
  bool get isFileSource => dataSource is FileSource;

  // 初始化资源
  Future<void> setDataSource(
    DataSource dataSource, {
    bool isLive = false,
    bool autoplay = true,
    // 初始化播放位置
    Duration? seekTo,
    // [seekTo] is where the video was left: it starts at the keyframe
    // before it (see [_keyframeStartOf]).
    bool keyframeStart = false,
    // 初始化播放速度
    double speed = 1.0,
    int? width,
    int? height,
    Duration? duration,
    // 方向
    bool? isVertical,
    // 记录历史记录
    int? aid,
    String? bvid,
    int? cid,
    int? epid,
    int? seasonId,
    int? pgcType,
    VideoType? videoType,
    VoidCallback? onInit,
    Volume? volume,
    bool autoFullScreenFlag = false,
    int? rotate,
  }) async {
    try {
      _processing = true;
      // What was to be opened again is not what is opened now.
      _liveReopen?.cancel();
      _liveReopen = null;
      final trace = _startup = _StartupTrace();
      final now = DateTime.now();
      _beforeOpen.sort((a, b) => a.$1.compareTo(b.$1));
      for (final (at, note) in _beforeOpen) {
        if (now.difference(at) < const Duration(seconds: 30)) {
          trace.earlier(at, note);
        }
      }
      _beforeOpen.clear();
      // A seek in the video before is over.
      if (_seekTrace case final seek? when !seek.done) {
        _endSeekTrace(seek, report: false);
      }
      // A new video is not the one that was in the background.
      _traceNextPlay = false;
      _nearEndDone = false;
      // A start that never comes (loading forever) is logged too, with how
      // far it got.
      if (autoplay) {
        Timer(const Duration(seconds: 15), () {
          if (trace.done || !identical(_startup, trace) || _playerCount == 0) {
            return;
          }
          if (_videoPlayerController case final player?) {
            trace.mark('15 秒 ${_videoState(player)} ${_stuckState(player)}');
          }
          trace
            ..mark('15 秒内没有开始播放')
            ..done = true;
          Utils.reportError(trace.report);
        });
      }
      this.isLive = isLive;
      _videoType = videoType ?? VideoType.ugc;
      this.width = width;
      this.height = height;
      this.dataSource = dataSource;
      _watchAddresses();
      _autoPlay = autoplay;
      // 初始化数据加载状态
      dataStatus.value = DataStatus.loading;
      // 初始化全屏方向
      _isVertical = isVertical ?? false;
      _aid = aid;
      _bvid = bvid;
      this.cid = cid;
      _epid = epid;
      _seasonId = seasonId;
      _pgcType = pgcType;

      if (showSeekPreview) {
        _clearPreview();
      }
      cancelLongPressTimer();
      if (_videoPlayerController != null &&
          _videoPlayerController!.state.playing) {
        await pause(notify: false);
      }

      if (_playerCount == 0) {
        return;
      }
      // 配置Player 音轨、字幕等等
      await _createVideoController(
        dataSource,
        seekTo,
        volume,
        rotate,
        keyframeStart: keyframeStart,
      );

      if (_playerCount == 0) {
        _removeListeners();
        _videoPlayerController?.dispose();
        _videoPlayerController = null;
        _videoController = null;
        return;
      }

      updateDuration(duration ?? _videoPlayerController!.state.duration);
      position.value = buffered.value = seekTo?.inSeconds ?? 0;

      dataStatus.value = .loaded;

      if (autoFullScreenFlag && autoEnterFullScreen) {
        triggerFullScreen(status: true);
      }

      await _initializePlayer();
      onInit?.call();
    } catch (err, stackTrace) {
      dataStatus.value = DataStatus.error;
      if (kDebugMode) {
        debugPrint(stackTrace.toString());
        debugPrint('plPlayer err:  $err');
      }
    } finally {
      _processing = false;
      stalePicture.value = false;
    }
  }

  BtrRangeProxy? _ripperProxy;
  final _ripperAutoConcurrency = RipperAutoConcurrency();
  int _ripperGeneration = 0;
  // A seek or (re)open restarts playback. Its buffering is not a download
  // stall (upstream ignores waiting while video.seeking); cleared once
  // buffering ends.
  bool _ripperRestarting = false;

  /// One client for every proxy (see [BtrRangeProxy.newClient]): back from a
  /// video to the list and into the next, its requests go out on the
  /// connections the last one opened, not after a new DNS, TCP and TLS
  /// round to each node. Logs showed a start's first bytes take a second or
  /// more to come from a distant CDN.
  static HttpClient _ripperClient = BtrRangeProxy.newClient();

  static DateTime _warmedAt = DateTime(0);

  /// Opens connections to the first CDN nodes while the play address is
  /// still being fetched (a few hundred milliseconds away from Bilibili's
  /// API), so that the proxy's first requests find them ready: the start
  /// after a minute or more without a video otherwise opened each one, DNS,
  /// TCP and TLS, before its first byte. A HEAD of each node's root, which
  /// answers at once and keeps its connection.
  static void warmCdn() {
    final flight = FlightMode.on;
    // 弱网模式 plays through the proxy whatever is set.
    if (!Pref.threadRipperEnabled && !flight) return;
    // 弱网模式: where the link comes out, for the nodes below and for the
    // proxy's ([_newRipperProxy]).
    FlightExit.refresh();
    final inMainland = FlightExit.mainland == true;
    final custom = Pref.threadRipperCustomHosts
        .map(RipperCdnResolver.normalizeHost)
        .whereType<String>()
        .toList();
    final hosts = inMainland
        ? RipperCdnResolver.mainlandHosts.take(4)
        : custom.isNotEmpty
        ? custom.take(4)
        : switch (Pref.threadRipperRegion) {
            RipperRegion.overseas => RipperCdnResolver.overseasHosts.take(4),
            RipperRegion.mainland => RipperCdnResolver.mainlandHosts.take(4),
            // Raced at a start: two of each.
            RipperRegion.auto => [
              ...RipperCdnResolver.overseasHosts.take(2),
              ...RipperCdnResolver.mainlandHosts.take(2),
            ],
          };
    if (flight) {
      // Kept open from here on, not only opened now ([keepCdn], which
      // says why): what it has to go by when no video has played yet.
      _keepDefault = hosts.take(2).toList();
      keepCdn();
      // Connections it keeps are there already: more would only be more
      // handshakes beside the play address's request.
      if (_keptAt != null) return;
    }
    final now = DateTime.now();
    // Warm still (connections stay a minute), or in use.
    if (now.difference(_warmedAt) < const Duration(seconds: 30)) return;
    _warmedAt = now;
    for (final host in hosts) {
      _touchCdn(host, flight: flight);
    }
  }

  /// A HEAD of [host]'s root on the proxies' client: opens a connection to
  /// it, or keeps an idle one from being closed.
  static void _touchCdn(String host, {required bool flight}) {
    final client = _ripperClient
      ..connectionTimeout = BtrRangeProxy.connectTimeout(slowLink: flight);
    () async {
      try {
        final request = await client.headUrl(Uri.https(host, '/'));
        request.headers.set(HttpHeaders.userAgentHeader, BrowserUa.pc);
        // A handshake over a satellite takes two seconds and more.
        final response = await request.close().timeout(
          Duration(seconds: flight ? 15 : 6),
        );
        await response.drain<void>();
      } catch (_) {}
    }();
  }

  // ---------------------------------------------------------------------
  // 弱网模式: connections to the nodes kept open between videos.
  //
  // A flight's record had a start take 7.8 s at the median, and its logs
  // show where: the heads of the two tracks came 3.8 to 5.4 s after the
  // play address, where a request on an open connection takes 1.4. The
  // rest is the handshake, two round trips of a second each. [warmCdn]
  // does not spare it there: it opens connections while the play address
  // is fetched, which took 0.9 s, and a connection still in its handshake
  // is not one a request can go out on (HttpClient opens another). And a
  // node closes a connection left idle for a minute, so after a look
  // through the list of videos every start began from nothing.
  //
  // So while the mode is on and the app in front, every 40 s a HEAD goes to
  // the node the last video's bytes came from, on as many connections as
  // the proxy uses, and to the next one on two. A few hundred bytes each:
  // some ten kilobytes a minute.

  static const _keepEvery = Duration(seconds: 40);

  /// After the last video was opened or closed.
  static const _keepFor = Duration(minutes: 10);

  static Timer? _keepTimer;
  static DateTime _keepUntil = DateTime(0);
  static DateTime? _keptAt;
  static List<String> _keepDefault = const [];
  static List<String> _keepHosts = const [];

  /// The proxies made in 弱网模式 that are open, or were at the last look:
  /// where their bytes come from, and whether any are coming now.
  static final _keepProxies = <BtrRangeProxy>[];

  /// What 弱网模式's proxies downloaded, kept from one of them to the next
  /// (a quality gone back to, a file opened again; see byte_store.dart).
  static final _byteStore = RipperByteStore();

  /// Starts keeping the nodes' connections open, or goes on doing so for
  /// another [_keepFor]. Nothing outside 弱网模式.
  static void keepCdn() {
    if (!FlightMode.on) return;
    _keepUntil = DateTime.now().add(_keepFor);
    if (_keepTimer != null) return;
    _keepTimer = Timer.periodic(_keepEvery, (_) => _keepTick());
    // The first at once: a look through the list is rarely 40 s.
    _keepTick();
  }

  static void _keepTick() {
    final now = DateTime.now();
    // Where the bytes came from, the video opened last having the say (one
    // made ready for later has none yet); a proxy closed since the last
    // look is read once more here.
    var busy = false;
    for (final proxy in _keepProxies) {
      final used = proxy.hostsUsed;
      if (used.isNotEmpty) _keepHosts = used.take(2).toList();
      if (proxy.isClosed) continue;
      // A video is open: on until some time after it is closed.
      _keepUntil = now.add(_keepFor);
      final since = proxy.sinceBytes;
      if (since != null && since < const Duration(seconds: 20)) busy = true;
    }
    _keepProxies.removeWhere((proxy) => proxy.isClosed);
    if (!FlightMode.on || now.isAfter(_keepUntil)) {
      _keepTimer?.cancel();
      _keepTimer = null;
      _keptAt = null;
      _keepProxies.clear();
      return;
    }
    // Behind, iOS holds the sockets back: nothing goes out, and what was
    // open is found dead on the way back.
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) {
      _keptAt = null;
      return;
    }
    final hosts = _keepHosts.isNotEmpty ? _keepHosts : _keepDefault;
    if (hosts.isEmpty) return;
    _keptAt = now;
    // Bytes are coming: the connections are in use, and one more request
    // to the node would open one more beside them.
    if (busy) return;
    final most = (FlightMode.tuner?.concurrency ?? 4).clamp(2, 6);
    for (final (index, host) in hosts.indexed) {
      for (var i = 0; i < (index == 0 ? most : 2); i++) {
        _touchCdn(host, flight: true);
      }
    }
  }

  /// 弱网模式: four connections whatever is set, none added as it stalls
  /// (each is a share of the same link, and one more handshake), and the
  /// proxy's timings for a slow link ([BtrRangeProxy.slowLink]). The nodes
  /// are the mainland's while the link is known to come out there
  /// (FlightExit, which says why), whatever region or nodes are set;
  /// those set otherwise.
  BtrRangeProxy _newRipperProxy() {
    final flight = FlightMode.on;
    // Out of the mode nothing is kept: a link that is not weak downloads
    // it again sooner than the memory is worth.
    if (!flight) _byteStore.clear();
    FlightExit.refresh();
    final inMainland = FlightExit.mainland == true;
    final proxy = BtrRangeProxy(
        client: _ripperClient
          ..connectionTimeout = BtrRangeProxy.connectTimeout(slowLink: flight),
        concurrency: flight
            ? FlightMode.tuner?.concurrency ?? 4
            : Pref.threadRipperConcurrency,
        overseas: !inMainland && Pref.threadRipperOverseas,
        overseasStart:
            !inMainland && Pref.threadRipperRegion == RipperRegion.auto,
        customHosts: inMainland ? const [] : Pref.threadRipperCustomHosts,
        autoConcurrency: !flight && Pref.threadRipperAutoConcurrency
            ? _ripperAutoConcurrency
            : null,
        userAgent: BrowserUa.pc,
        slowLink: flight,
        tuner: flight ? FlightMode.tuner : null,
        store: flight ? _byteStore : null,
      )
      ..onGaveUp = _noteProxyGaveUp
      // What the connection does, for the quality the next video starts on.
      ..onSpeed = _noteRipperSpeed;
    if (flight) {
      _keepProxies.add(proxy);
      keepCdn();
    }
    return proxy;
  }

  DateTime _speedQuietUntil = DateTime(0);

  /// Not from the background, and not right after it. There a download
  /// stands still with the app (suspended, its sockets taken back by iOS),
  /// and the window it was on ends minutes later, or after the connections
  /// have been found dead and opened again: read as the connection's speed,
  /// that would be a few kbit/s, and the next video would start on its
  /// lowest quality. The proxy lets go of what it was measuring at each
  /// such moment as well ([BtrRangeProxy.breakSpeedRuns]).
  void _noteRipperSpeed(int kbps, {required bool sustained}) {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    // 弱网模式 keeps its own account of the link (FlightMode.noteSpeed,
    // for the step above the lowest quality): what the airliner's link did
    // would start the videos after landing on their lowest quality, for as
    // long as a speed is kept here.
    if (FlightMode.on) {
      if (!(sustained && DateTime.now().isBefore(_speedQuietUntil))) {
        // Into the flight's record with the connections it was measured
        // with (read before the tuner may change them): what each count
        // does on this link is then there to be read afterwards, whether
        // or not the tuner had enough of them to decide by.
        FlightLog.add('sp', {
          'kb': kbps,
          'c': FlightMode.tuner?.concurrency ?? 4,
          'su': sustained,
        });
        FlightMode.noteSpeed(kbps, sustained: sustained);
        // And for the connections ([FlightMode.tuner]): another count is
        // tried only while playback is not waiting on the download.
        if (sustained) {
          FlightMode.tuner?.noteSpeed(
            kbps,
            mayExplore: _videoPlayerController?.state.buffering == false,
          );
        }
        // And for the quality of the video playing (the page's).
        if (FlightMode.ownQuality) onFlightSpeed?.call();
      }
      // On by itself, the quality is the ordinary watch's, below.
      if (FlightMode.ownQuality) return;
      if (sustained && DateTime.now().isBefore(_speedQuietUntil)) return;
      RipperSpeed.note(kbps, sustained: sustained);
      onRipperSpeed?.call(kbps, sustained: sustained);
      return;
    }
    if (sustained && DateTime.now().isBefore(_speedQuietUntil)) return;
    // Known to 弱网模式 as well, for the video it starts with when it
    // switches itself on.
    FlightMode.noteSpeed(kbps, sustained: sustained);
    RipperSpeed.note(kbps, sustained: sustained);
    onRipperSpeed?.call(kbps, sustained: sustained);
  }

  /// The same speeds, for the page that owns the playback: the quality of
  /// the video playing is changed by them (VideoDetailController).
  void Function(int kbps, {required bool sustained})? onRipperSpeed;

  DateTime _proxyGaveUpAt = DateTime(0);

  /// mpv's "Stream ends prematurely" says a stream was cut, not why: logs
  /// held a dozen in three days, some a network gone, some addresses past
  /// their time, and could not tell which. The proxy's reason, once in
  /// twenty seconds (mpv asks again at the same byte every few seconds).
  void _noteProxyGaveUp(String note) {
    // Dead addresses, and they are read: not left to the watch's next look.
    // Only while it does look (a reopening given dead addresses again has
    // none, and would go round).
    if (_expiryWatch != null && _addressesExpired()) {
      _expiryWatch?.cancel();
      _reopenBeforeExpiry();
    }
    final now = DateTime.now();
    if (now.difference(_proxyGaveUpAt) < const Duration(seconds: 20)) return;
    _proxyGaveUpAt = now;
    FlightLog.event('gaveup');
    final until = _addressesGoodUntil();
    Utils.reportError(
      '[加速中断] $note'
      '${until == null ? '' : '，地址${now.isAfter(until) ? '已到期' : '还有 ${until.difference(now).inMinutes} 分钟到期'}'}',
    );
  }

  /// A proxy for the next video in a list, made while this one ends (see
  /// VideoDetailController.prepareNext): its tracks' heads and first windows
  /// download ahead, and the switch to that video takes it.
  ({
    BtrRangeProxy proxy,
    List<String> videoCandidates,
    List<String>? audioCandidates,
    String video,
    String? audio,
    DateTime at,
  })?
  _nextProxy;
  int _nextProxyGeneration = 0;

  /// Unused this long, it is let go: the addresses it holds are signed for a
  /// limited time, and the play addresses it was made for are fetched again
  /// after the same.
  static const _nextProxyFreshFor = Duration(minutes: 10);

  /// [videoBitrate] and [audioBitrate] (bits per second, from the next
  /// video's manifest) size what is downloaded ahead: [_aheadSeconds] of
  /// each track after its head.
  Future<void> prepareNextProxy(
    List<String> videoCandidates,
    List<String>? audioCandidates, {
    int? videoBitrate,
    int? audioBitrate,
  }) async {
    if (isLive || !Pref.threadRipperEnabled || videoCandidates.isEmpty) return;
    final audio = audioCandidates?.isNotEmpty == true ? audioCandidates : null;
    if (_nextProxy case final next?
        when listEquals(next.videoCandidates, videoCandidates) &&
            listEquals(next.audioCandidates, audio)) {
      return;
    }
    _dropNextProxy();
    final generation = ++_nextProxyGeneration;
    final proxy = _newRipperProxy();
    try {
      // Its session begins when it is played: this video's goes on.
      await proxy.start(newSession: false);
      if (generation != _nextProxyGeneration || _playerCount == 0) {
        proxy.close();
        return;
      }
      // The sound alone plays (听视频): nothing of the next picture either.
      final soundOnly = onlyPlayAudio.value && audio != null;
      // 弱网模式: more of it (see [_flightAheadSeconds]).
      final flight = FlightMode.on;
      _nextProxy = (
        proxy: proxy,
        videoCandidates: videoCandidates,
        audioCandidates: audio,
        video: proxy.register(
          videoCandidates,
          warmBytes: soundOnly
              ? 0
              : _aheadBytes(
                  videoBitrate,
                  0x100000,
                  16 * 0x100000,
                  flight ? _flightAheadSeconds : _aheadSeconds,
                ),
          lazy: soundOnly,
        ),
        audio: audio == null
            ? null
            : proxy.register(
                audio,
                isAudio: true,
                warmBytes: _aheadBytes(
                  audioBitrate,
                  128 * 1024,
                  flight ? 4 * 0x100000 : 0x100000,
                  !flight
                      ? _aheadSeconds
                      : soundOnly
                      ? _flightSoundAheadSeconds
                      : _flightAheadSeconds,
                ),
              ),
        at: DateTime.now(),
      );
    } catch (_) {
      proxy.close();
    }
  }

  /// A start from the first window alone (1 MiB, a second or two of 1080p)
  /// waited half a second a moment later, for the next window: ten seconds
  /// are downloaded ahead, a quarter more for the bitrate's peaks.
  static const _aheadSeconds = 10;

  /// 弱网模式: a minute and a half of the next video, and five minutes of
  /// its sound when the sound alone plays (mpv reads the two in step, so
  /// sound further on than the picture would not play). The link is idle
  /// once this video is all downloaded ([_checkNearEnd]), and what it
  /// brings then is what the next one starts on, and plays through a link
  /// that is gone at that moment. 4 MiB of the lowest picture, 1 to 3 of
  /// sound: lost if another video is picked instead.
  static const _flightAheadSeconds = 90;
  static const _flightSoundAheadSeconds = 300;

  /// The next video is made ready this long before the end in 弱网模式.
  /// Under [_nextProxyFreshFor], after which it would be let go unused.
  static const _flightNearEnd = Duration(minutes: 8);

  static int _aheadBytes(
    int? bitrate,
    int least,
    int most, [
    int seconds = _aheadSeconds,
  ]) {
    if (bitrate == null || bitrate <= 0) return least;
    return (bitrate / 8 * seconds * 1.25).round().clamp(least, most);
  }

  /// The proxy made ahead for [source], if it is the one. Another video (this
  /// one reopened, another picked) leaves it be, unless it has gone stale.
  ({
    BtrRangeProxy proxy,
    List<String> videoCandidates,
    List<String>? audioCandidates,
    String video,
    String? audio,
    DateTime at,
  })?
  _takeNextProxy(DataSource source) {
    final next = _nextProxy;
    if (next == null) return null;
    if (DateTime.now().difference(next.at) > _nextProxyFreshFor) {
      _dropNextProxy();
      return null;
    }
    final audio =
        source is NetworkSource && source.audioCandidates?.isNotEmpty == true
        ? source.audioCandidates
        : null;
    if (isLive ||
        !Pref.threadRipperEnabled ||
        source is! NetworkSource ||
        !listEquals(source.videoCandidates, next.videoCandidates) ||
        !listEquals(audio, next.audioCandidates)) {
      // Made for another video than the one opened: closed, not left
      // listening with its windows until the next one is made.
      _dropNextProxy();
      return null;
    }
    _nextProxy = null;
    _nextProxyGeneration++;
    return next;
  }

  void _dropNextProxy() {
    _nextProxyGeneration++;
    _nextProxy?.proxy.close();
    _nextProxy = null;
  }

  /// Set by the video page: the next video in its list is made ready (see
  /// VideoDetailController.prepareNext).
  VoidCallback? onNearEnd;
  bool _nearEndDone = false;

  /// Once per video, within three minutes of the end (a series' ending song
  /// is skipped with 下一集 well before the end) while this video's cache
  /// is in good shape (ten seconds ahead, or all of the rest), so that the
  /// next one's downloads take nothing it needs; at 20 s from the end
  /// anyway.
  void _checkNearEnd(Player player, Duration position) {
    if (_nearEndDone || isLive || dataSource is! NetworkSource) return;
    final callback = onNearEnd;
    if (callback == null || position <= Duration.zero) return;
    final state = player.state;
    final duration = state.duration;
    if (duration <= Duration.zero) return;
    final left = duration - position;
    // 弱网模式: earlier, and only once this video is all downloaded, when
    // the link has nothing else to do (a share of it taken before would
    // be taken from this video).
    final flight = FlightMode.on;
    if (left > (flight ? _flightNearEnd : const Duration(minutes: 3))) return;
    final ahead = state.buffer - position;
    final healthy =
        (!flight && ahead >= const Duration(seconds: 10)) ||
        state.buffer >= duration - const Duration(seconds: 1);
    if (!healthy && left > const Duration(seconds: 20)) return;
    _nearEndDone = true;
    callback();
  }

  String? shadersDirPath;
  Future<String> get copyShadersToExternalDirectory async {
    if (shadersDirPath != null) {
      return shadersDirPath!;
    }

    return shadersDirPath = await AssetUtils.getOrCopy(
      'assets/shaders',
      Assets.mpvAnime4KShaders.followedBy(Assets.mpvAnime4KShadersLite),
      path.join(appSupportDirPath, 'anime_shaders'),
    );
  }

  late final isAnim = _pgcType == 1 || _pgcType == 4;
  late final Rx<SuperResolutionType> superResolutionType =
      (isAnim ? Pref.superResolutionType : SuperResolutionType.disable).obs;
  Future<void> setShader([SuperResolutionType? type, NativePlayer? pp]) async {
    if (type == null) {
      type = superResolutionType.value;
    } else {
      superResolutionType.value = type;
      if (isAnim && !tempPlayerConf) {
        setting.put(SettingBoxKey.superResolutionType, type.index);
      }
    }
    pp ??= _videoPlayerController!;
    switch (type) {
      case SuperResolutionType.disable:
        return pp.command(const ['change-list', 'glsl-shaders', 'clr', '']);
      case SuperResolutionType.efficiency:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShadersLite,
          ),
        ]);
      case SuperResolutionType.quality:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShaders,
          ),
        ]);
    }
  }

  Future<Player> _initPlayer() async {
    assert(_videoPlayerController == null);
    final opt = {
      'video-sync': Pref.videoSync,
      if (Platform.isAndroid) 'ao': Pref.audioOutput,
    };
    final autosync = Pref.autosync;
    if (autosync != '0') {
      opt['autosync'] = autosync;
    }
    // mpv gives up the hardware decoder for good after 3 failed frames. A
    // rebuild after the background (see [_reseedDecoder]) starts decoding
    // at a keyframe whose first frames may refer to pictures before it
    // (an open GOP): logs showed VideoToolbox failing just those (-12909,
    // with ffmpeg's "Missing reference picture"), mpv going to software
    // for good, three rebuilds in a row ending the same way, and a 4K
    // video left to the software decoder (paused, no picture at all: it
    // starts at the next keyframe). Thirty frames in a row (about a second)
    // let those few pass; a decoder that truly fails (iOS invalidates it
    // in the background) still gives way, a second later.
    // The option is vd-lavc-software-fallback in the mpv the app is built
    // with (0.39; hwdec-software-fallback is its name from 0.40 on, where
    // the old one is still taken). Under the new name it was never set:
    // logs went on showing the decoder given up after three frames.
    if (Platform.isIOS && hwdec != null && hwdec != 'no') {
      opt['vd-lavc-software-fallback'] = '30';
    }

    final player = await Player.create(
      configuration: PlayerConfiguration(
        // Warnings too: around a trip to the background they go to its log
        // (see the log listener); mpv says there why a decoder could not be
        // had. Only errors reach media_kit's error stream either way.
        logLevel: .warn,
        options: opt,
      ),
    );

    // >100% 的音量走 af 增益+限幅，避免直接放大 mpv volume 导致削波
    await setVolumeCapped(
      player,
      PlatformUtils.isMobile ? Pref.playerVolume / 100 : volume.value,
    );

    assert(_videoController == null);

    _videoController = await VideoController.create(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: hwdec != null,
        androidAttachSurfaceAfterVideoParameters: false,
        hwdec: hwdec,
      ),
    );

    if (Platform.isAndroid) {
      // Avoid sizing the surface using mpv's idle window between media loads.
      player.setProperty('force-window', 'no');
    }

    player.setMediaHeader(userAgent: BrowserUa.pc, referer: HttpString.baseUrl);

    _startListeners(player);

    return player;
  }

  late final liveBuffer = Pref.initLiveBuffer();

  // 配置播放器
  Future<void> _createVideoController(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    int? rotate, {
    bool keyframeStart = false,
  }) async {
    isBuffering.value = false;
    _heartDuration = 0;
    danmakuController?.clear();

    var player = _videoPlayerController;

    if (player == null) {
      player = await _initPlayer();
      if (_playerCount == 0) {
        _removeListeners();
        player.dispose();
        player = null;
        _videoController = null;
        return;
      }
      _videoPlayerController = player;
      if (isAnim && superResolutionType.value != .disable) {
        await setShader();
      }
    }

    final Map<String, String> extras = {
      if (dataSource is FileSource)
        'cache': 'no'
      else if (isLive) ...{
        ...liveBuffer,
        if (FlightMode.on) ..._flightLiveBuffer,
        // ffmpeg reads a stream on until it knows every track's parameters,
        // for up to 5 s of it by default, and a live FLV stream (no header
        // that says them) takes most of that: logs showed ten live starts
        // of 2.5 to 6.3 s, all of it before the first picture's data was
        // let through. A second of the stream holds both tracks' first
        // packets; one that shows up later is added as it comes.
        'demuxer-lavf-analyzeduration': '1',
      } else
        // Per video: its bitrate sizes the cache.
        ...Pref.initBuffer(
          _playbackSpeed.value,
          dataSource is NetworkSource ? dataSource.bitrate : null,
          FlightMode.bufferSeconds,
        ),
      'video-rotate': ?rotate?.toString(),
      // mpv takes a connection that breaks off for the end of the stream: of
      // the file, or of one track (the picture stops while the audio plays
      // on). A browser's player asks for the segment again, and upstream's
      // compatibility mode relies on it; ffmpeg's reconnect does that here,
      // from where the stream stopped. 4xx answers (an expired address) are
      // not retried.
      // A connection can also die without a word while the app is in the
      // background (Wi-Fi asleep, a NAT mapping gone): the read then waits on,
      // nothing fails, and the reconnect never comes. The picture stops and
      // play/pause shows nothing, until the video is closed and opened again.
      // A read that gets nothing for 15 s now fails, and reconnects. (The
      // thread-ripper proxy can be silent for a while too, as its own retries
      // run: up to 5.5 s for a first byte, 4 s for a stalled piece.)
      // media_kit joins these with commas for loadfile, so a value with
      // commas of its own goes in mpv's %length% quoting (as audio-files
      // below): unquoted, only reconnect=1 reached ffmpeg, and mpv took the
      // rest for options of its own ("option not found" on every open).
      // 弱网模式: the proxy is silent for as long as the link is gone, and a
      // piece of a quarter megabyte takes most of a minute at 5 KiB/s. A
      // read given up after 15 s made ffmpeg ask the proxy again, which
      // starts the window over and drops what it had of it: a link slower
      // than that never got a piece through. Four minutes, past the three
      // the proxy keeps asking for a piece.
      if (dataSource is! FileSource && !isLive) ...{
        'stream-lavf-o': _mpvQuoted(
          'reconnect=1,reconnect_on_network_error=1,'
          'reconnect_delay_max=${FlightMode.on ? 30 : 4}',
        ),
        'network-timeout': FlightMode.on ? '240' : '15',
        // Ran dry: four seconds are gathered before it plays on, not one
        // (the next dry spell is seconds away on such a link).
        if (FlightMode.on) 'cache-pause-wait': _flightPauseWait,
      },
    };

    // 弱网模式: the sound alone that the viewer took when asked
    // ([_playSoundOnly]) is that video's. Another one has its picture.
    if (!isLive &&
        dataSource is NetworkSource &&
        FlightMode.byFallback &&
        cid != _flightSoundOnlyOf) {
      FlightMode.byFallback = false;
      _flightSoundOnlyOf = null;
      onlyPlayAudio.value = false;
    }

    final generation = ++_ripperGeneration;
    // The proxy of the video before is closed here, before mpv is given the
    // new file, so that it stops downloading at once. mpv is still reading
    // from it until then, and says so ("Stream ends prematurely", then
    // "Connection refused" as ffmpeg tries again): a log entry at every
    // switch that told nothing.
    if (_ripperProxy != null) {
      _droppingOldStreamUntil = DateTime.now().add(const Duration(seconds: 5));
    }
    _takeProxyStats(_ripperProxy);
    _ripperProxy?.close();
    _ripperProxy = null;
    String video = dataSource.videoSource;
    String? audioSource = dataSource.audioSource;
    final prepared = _takeNextProxy(dataSource);
    if (prepared != null) {
      // Made while the video before ended: its heads and first windows are
      // here already. Its socket may have been taken back meanwhile.
      _ripperProxy = prepared.proxy;
      final revival = await prepared.proxy.revive();
      if (generation != _ripperGeneration || _playerCount == 0) {
        prepared.proxy.close();
        return;
      }
      if (revival == ProxyRevival.failed) {
        prepared.proxy.close();
        _ripperProxy = null;
      } else {
        prepared.proxy.beginSession();
        video = prepared.video;
        if (prepared.audio case final audio?
            when audioSource?.isNotEmpty == true) {
          audioSource = audio;
        }
        _startup?.mark(
          '用提前准备的加速代理（'
          '${DateTime.now().difference(prepared.at).inSeconds} 秒前开始准备）',
        );
      }
    }
    if (_ripperProxy == null &&
        !isLive &&
        dataSource is NetworkSource &&
        dataSource.videoCandidates?.isNotEmpty == true &&
        Pref.threadRipperEnabled) {
      final proxy = _newRipperProxy();
      _ripperProxy = proxy;
      try {
        await proxy.start();
        if (generation != _ripperGeneration || _playerCount == 0) {
          proxy.close();
          return;
        }
        // A start away from the beginning (resumed from the history): both
        // tracks download there as soon as their heads are in.
        final startAt = isLive ? null : seekTo;
        // The sound alone (听视频): nothing of the picture is fetched, not
        // its head either, which the sound would share the link with.
        final soundOnly =
            onlyPlayAudio.value &&
            audioSource?.isNotEmpty == true &&
            dataSource.audioCandidates?.isNotEmpty == true;
        video = proxy.register(
          dataSource.videoCandidates!,
          startAt: soundOnly ? null : startAt,
          lazy: soundOnly,
        );
        if (audioSource?.isNotEmpty == true &&
            dataSource.audioCandidates?.isNotEmpty == true) {
          audioSource = proxy.register(
            dataSource.audioCandidates!,
            isAudio: true,
            startAt: startAt,
          );
        }
      } catch (_) {
        proxy.close();
        if (generation != _ripperGeneration || _playerCount == 0) return;
        _ripperProxy = null;
        video = dataSource.videoSource;
        audioSource = dataSource.audioSource;
      }
    }
    // 弱网模式's long wait is for the proxy, which has its own timeouts and
    // says when it gives up. Read straight from a CDN (an episode not
    // through the proxy, a proxy that did not start), a connection that
    // died without a word would be waited on as long: half a minute.
    if (FlightMode.on && _ripperProxy == null && !isLive && !isFileSource) {
      extras['network-timeout'] = '30';
    }
    // Of the file before; set again below if this one has them.
    _qualitiesOf = null;
    _qualityTracks.clear();
    _vidWanted = null;
    playingVideoQuality = null;
    // A track of the file before on its way on ([_videoOnPrepared]) is
    // not this file's.
    _videoComingOn = null;
    _videoOnTurns++;
    _videoAtProxy = null;
    if (audioSource case final audio? when (audio.isNotEmpty)) {
      if (onlyPlayAudio.value) {
        video = audio;
      } else {
        // dely_open need provide length
        final first = video;
        if (_ripperProxy != null) _videoAtProxy = first;
        video =
            ('edl://'
            '!no_chapters;'
            // '!delay_open,media_type=video;'
            '%${isFileSource ? utf8.encode(video).length : video.length}%$video;'
            '!new_stream;!no_chapters;'
            // '!delay_open,media_type=audio;'
            '%${isFileSource ? utf8.encode(audio).length : audio.length}%$audio');
        video = _withOtherQualities(player, dataSource, video, first);
      }
      audioFilterExtras(volume, map: extras);
    }

    assert(!isLive || seekTo == null);
    final fromKeyframe =
        keyframeStart &&
        !isLive &&
        !isFileSource &&
        seekTo != null &&
        seekTo > Duration.zero;
    // For this file only, and until its first picture.
    if (fromKeyframe) extras['hr-seek'] = 'no';
    _keyframeStartOf = fromKeyframe ? player : null;
    _appMovesPlayhead(
      seekTo ?? Duration.zero,
      before: fromKeyframe ? _keyframeSlack : Duration.zero,
    );
    _openingFile = true;
    _ripperProxy?.onTrace = _startup?.mark;
    _startup
      ?..label =
          '${_ripperProxy != null ? '线程撕裂者' : '直连'}'
          '${FlightMode.on ? '，弱网模式${onlyPlayAudio.value ? '（只放声音）' : ''}' : ''}'
          '${seekTo != null && seekTo > Duration.zero ? '，从 ${seekTo.inSeconds} 秒开始${fromKeyframe ? '（它前面的关键帧）' : ''}' : ''}'
          '${audioSource?.isNotEmpty == true ? '' : '，无单独音轨'}'
          '${switch (extras['demuxer-max-bytes']) {
            final bytes? => '，缓冲 ${(int.parse(bytes) / 0x100000).toStringAsFixed(0)}MB',
            null => '',
          }}'
      ..mark('mpv 开始打开');
    _freshVideoOptions(player);
    _ripperRestarting = true;
    await player.open(
      Media(
        video,
        start: seekTo,
        extras: extras.isEmpty ? null : extras,
      ),
      play: false,
    );
    // mpv has let go of the file before.
    _droppingOldStreamUntil = DateTime(0);
    // The old picture is hidden by the player from here on.
    stalePicture.value = false;
    _watchFlightPicture(player);
    _watchLink(player);
    _recordFlight(player);
  }

  // ---------------------------------------------------------------------
  // 弱网模式 (FlightMode) on and off by itself.

  Timer? _linkWatch;

  /// A start's first seconds of waiting, and a seek's, are every link's:
  /// not counted. Ten of them: it was three, and a start takes three to
  /// five seconds on a good link (a live room's 2.5 to 6.3 in the logs)
  /// and six to ten on an airliner's. Three videos opened in three minutes
  /// were then three waits, which is what switches the mode on, and in the
  /// mode a start is slower still, so that it stayed on: a good link was
  /// taken for a weak one for as long as the app was used. A start that
  /// takes more than ten seconds is a link that is gone.
  static const _linkGrace = 10;

  /// What playback does is told to FlightMode.auto, a second at a time
  /// while the app is in front: waiting on the download, or playing. In
  /// the mode and out of it, for a video and for a live room; a file plays
  /// from the phone and says nothing of the link.
  void _watchLink(Player player) {
    _linkWatch?.cancel();
    _linkWatch = null;
    _pace.changed();
    _paceSet = null;
    _cacheSpeed = null;
    final source = dataSource;
    if (source is! NetworkSource) return;
    var run = 0;
    var played = false;
    var ticks = 0;
    _linkWatch = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!identical(_videoPlayerController, player) ||
          !identical(dataSource, source)) {
        timer.cancel();
        return;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final state = player.state;
      if ((lifecycle != null && lifecycle != AppLifecycleState.resumed) ||
          !state.playing) {
        run = 0;
        return;
      }
      // What is ahead and what a dry spell gathers follow what playback
      // does ([_setPace]): looked at every ten seconds.
      if (++ticks % 10 == 0) {
        _setPace(player);
        // What the proxy keeps from before the playhead goes.
        _ripperProxy?.played(state.position);
      }
      if (!state.buffering) {
        run = 0;
        played = true;
        _pace.played();
        FlightMode.notePlayed();
        FlightMode.playingNow();
        return;
      }
      run++;
      final expected =
          !played ||
          DateTime.now().difference(_appMovedAt) < const Duration(seconds: 5);
      if (run == 1 && !expected) _pace.stalled();
      if (!expected || run > _linkGrace) FlightMode.noteWaited();
    });
  }

  // ---------------------------------------------------------------------
  // 弱网模式 (FlightMode): what is downloaded ahead, and what is gathered
  // after a dry spell, as the video plays.

  /// Of the video playing ([_watchLink] tells it what playback does).
  final _pace = RipperPace();
  String? _paceSet;

  /// The speed the cache was last sized for ([_cacheForSpeed]); null: the
  /// one set.
  double? _cacheSpeed;

  /// How far ahead to download now, in steps of half a minute: more the
  /// longer the video has held its quality (RipperPace.ahead).
  int _aheadNow() {
    final least = FlightMode.bufferSeconds;
    if (!FlightMode.on || isLive) return least;
    final ahead = _pace.ahead(
      least: least,
      most: FlightMode.mostBufferSeconds,
    );
    return least + (ahead - least) ~/ 30 * 30;
  }

  String _pauseWaitNow() => _pace.pauseWait.toStringAsFixed(1);

  /// Both were set as the video was opened, for all of it: ten minutes
  /// ahead for a quality that changes every minute is thrown away at every
  /// change, and four seconds gathered on a link that runs dry every ten
  /// plays four seconds at a time. Set again here when they have moved.
  void _setPace(Player player) {
    if (!FlightMode.on || isLive || dataSource is! NetworkSource) return;
    final ahead = _aheadNow();
    final wait = _pauseWaitNow();
    final now = '$ahead/$wait';
    if (now == _paceSet) return;
    final first = _paceSet == null;
    _paceSet = now;
    // As it was opened: nothing to set.
    if (first && ahead == FlightMode.bufferSeconds && wait == _flightPauseWait) {
      return;
    }
    FlightLog.add('pace', {'ahead': ahead, 'wait': wait});
    _cacheForSpeed(_cacheSpeed ?? _playbackSpeed.value);
  }

  // ---------------------------------------------------------------------
  // 弱网模式 (FlightMode), a live room.

  /// A live stream comes at the speed it is made and no faster: nothing of
  /// it can be had ahead. What can be had is a distance to its edge. The
  /// player gathers ten seconds whenever it ran dry (it played on after
  /// one, so that every gap in the link stopped the picture), and what it
  /// holds may grow to a minute (the setting that limits it is for a short
  /// delay, which is not what is wanted here). A read that gets nothing for
  /// twenty seconds fails (mpv's own patience is a minute) and the room is
  /// opened again ([_reopenLive]).
  ///
  /// It starts at once. It gathered the ten seconds before it started too
  /// (cache-pause-initial), and they come no faster than they are made:
  /// every room opened on a black picture for most of ten seconds, on a
  /// link with no gap in it as well. The distance is now paid for at the
  /// first gap, by the rooms that have one.
  static const _flightLiveBuffer = {
    'cache': 'yes',
    'cache-secs': '60',
    'demuxer-hysteresis-secs': '0',
    'cache-pause': 'yes',
    'cache-pause-initial': 'no',
    'cache-pause-wait': '10',
    'network-timeout': '20',
  };

  Timer? _liveRetry;
  int _liveRetries = 0;
  DateTime _liveRetriedAt = DateTime(0);

  /// Seconds before a live room is opened again, try by try: four minutes
  /// in all, as for a video ([_flightBreakOffRetries]).
  static const _liveRetryAfter = [2, 4, 8, 15, 15, 30, 30, 30, 30, 30, 30, 30];

  /// 弱网模式: a live room's stream ended or failed. mpv takes a
  /// connection that broke off for the end of the stream, and a room so
  /// ended stayed ended: nothing opened it again but the viewer. Opened
  /// again here, the same address, a little later each time, until it has
  /// played for a minute again or the tries are used up (a room that has
  /// really ended is not asked for forever). False where this is not for:
  /// the caller does what it did.
  bool _reopenLive(Player player) {
    if (!isLive || !FlightMode.on) return false;
    // The end and the error of one break both come here.
    if (_liveRetry?.isActive ?? false) return true;
    FlightMode.noteBrokeOff();
    final now = DateTime.now();
    if (now.difference(_liveRetriedAt) > const Duration(minutes: 1)) {
      _liveRetries = 0;
    }
    if (_liveRetries >= _liveRetryAfter.length) {
      _liveRetries = 0;
      SmartDialog.showToast('直播连不上了，点刷新再试');
      return true;
    }
    final wait = _liveRetryAfter[_liveRetries++];
    _liveRetry = Timer(Duration(seconds: wait), () {
      if (!identical(_videoPlayerController, player) || !isLive) return;
      _liveRetriedAt = DateTime.now();
      refreshPlayer();
    });
    return true;
  }

  // ---------------------------------------------------------------------
  // 弱网模式 (FlightMode): the sound comes first.

  static const _flightPauseWait = '4.0';

  Timer? _flightWatch;

  /// Seconds playback has waited on the download, a quarter of the time it
  /// then played taken off again ([FlightMode.lowerWait],
  /// [FlightMode.pictureWait]).
  double _flightWaited = 0;

  /// Seconds of waiting that were not added to it: the link was gone.
  int _flightGone = 0;

  /// Set by the video page (VideoDetailController.flightLower): the video
  /// playing kept playback waiting on a quality that is the page's to
  /// choose and not its lowest, and is opened again on a lower one, at
  /// [position]. What it went from and to, for the log; null if nothing
  /// was done.
  String? Function(Duration position)? onFlightLower;
  bool _flightLowerAsked = false;

  /// Set by the video page (VideoDetailController.onFlightSpeed): a speed
  /// was noted, and the video playing may be raised to a quality the link
  /// has come to carry.
  void Function()? onFlightSpeed;

  /// Set by the live room (LiveRoomController.lineNotOpened): mpv could not
  /// open the room's address ([failed] is what mpv said, the address in
  /// it), and the room opens the next of the addresses it was given. The
  /// node it went to, for the log; '' for an address the room has left
  /// already; null if there is no other to go to.
  String? Function(String failed)? onLiveNotOpened;

  /// The same address opened again three seconds after it broke off or
  /// did not open ([onLiveNotOpened] had no other).
  Timer? _liveReopen;

  /// A live room's address did not open (mpv's [failed]): the room's next
  /// one at once, where it has one. A phone's log had a room's first node
  /// end the connection as it was opened; the same node was asked again
  /// three seconds later, the room black meanwhile, with the other nodes
  /// Bilibili had given beside it.
  bool _liveNextLine(String failed) {
    final before = _startup;
    final next = onLiveNotOpened?.call(failed);
    if (next == null) return false;
    _liveReopen?.cancel();
    _liveReopen = null;
    // The new address's log counts from the first one, and says of this.
    final trace = _startup;
    if (next.isNotEmpty && trace != null && !identical(trace, before)) {
      if (before != null && !before.done) {
        trace.earlier(
          before._startedAt.subtract(Duration(milliseconds: before.before)),
          '进入直播间',
        );
      }
      trace.earlier(DateTime.now(), '线路没打开，换到 $next');
    }
    return true;
  }

  /// The viewer is being asked about the picture ([_askAboutPicture]).
  bool _flightAsking = false;

  /// The video that plays its sound alone because the viewer said so when
  /// asked ([_playSoundOnly]): the next one has its picture again.
  int? _flightSoundOnlyOf;

  /// Nothing of any track has come from a CDN for five seconds (or ever,
  /// for this video): on a link that is slow, bytes keep coming. Unknown
  /// without the proxy, and the link is then taken to be there.
  bool get _flightLinkGone {
    final proxy = _ripperProxy;
    if (proxy == null) return false;
    final since = proxy.sinceBytes;
    return since == null || since >= const Duration(seconds: 5);
  }

  /// Set by the video page: opens the video again at [position], as it is
  /// now set to play (with its sound alone, here), on the addresses it has.
  Future<void>? Function(Duration position)? onReopenHere;

  /// mpv reads a video's two tracks in step, the one that is behind first:
  /// a picture the link does not carry keeps the sound waiting too, however
  /// little the sound needs (8 KiB/s against the picture's 30 and more).
  /// While a video plays with its picture in 弱网模式, the time playback
  /// spends waiting on the download is added up, every second: the wait
  /// for its first picture, and every spinner after it. Enough of it
  /// ([FlightMode.lowerWait]), and the page lowers the quality
  /// ([onFlightLower]); twice as much where there is none to lower to
  /// ([FlightMode.pictureWait]), and the viewer is asked whether to go on
  /// with the sound alone ([_askAboutPicture]). Nothing is taken from them
  /// unasked: the picture was, at first, and the videos of the ten minutes
  /// after it, and that was what made the mode hard to bear.
  /// 弱网模式 went on while a video plays (VideoDetailController.flightJoin).
  void flightWatchNow() {
    if (_videoPlayerController case final player?) {
      _watchFlightPicture(player, started: true);
    }
  }

  /// [started]: the video has played already, and none of its waiting is
  /// a start's.
  void _watchFlightPicture(Player player, {bool started = false}) {
    _flightWatch?.cancel();
    _flightWatch = null;
    // Of the video before, or of this one before it was opened again.
    FlightAsk.dismiss();
    _flightWaited = 0;
    _flightLowerAsked = false;
    _flightGone = 0;
    final source = dataSource;
    if (!FlightMode.on ||
        isLive ||
        source is! NetworkSource ||
        onlyPlayAudio.value ||
        source.audioSource?.isNotEmpty != true) {
      return;
    }
    _flightWatch = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!identical(_videoPlayerController, player) ||
          !identical(dataSource, source) ||
          !FlightMode.on ||
          onlyPlayAudio.value) {
        timer.cancel();
        FlightAsk.dismiss();
        return;
      }
      // Away, nothing is waited for (and nothing downloads, on iOS).
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) return;
      // The viewer's to answer first.
      if (_flightAsking) return;
      final waiting = player.state.playing && player.state.buffering;
      if (player.state.playing && !waiting) started = true;
      // A start's own wait is not the quality's (FlightMode.startGrace).
      final grace = started ? 0 : FlightMode.startGrace;
      // Waiting with nothing arriving at all: the link is gone, and the
      // sound would not come through it either. Not held against the
      // picture, which the link may well carry when it is back.
      if (waiting && _flightLinkGone) {
        _flightGone++;
        return;
      }
      _flightWaited = waiting
          ? _flightWaited + 1
          : max(0.0, _flightWaited - 0.25);
      // First a lower quality, where the video is on one above its lowest
      // that the viewer did not pick: opened again there, and watched from
      // nothing.
      if (_flightWaited >= FlightMode.lowerWait + grace &&
          !_flightLowerAsked) {
        _flightLowerAsked = true;
        final lowered = onFlightLower?.call(_lastGoodPosition);
        if (lowered != null) {
          timer.cancel();
          FlightLog.event('down', {
            'wait': _flightWaited.round(),
            'x': _playbackSpeed.value,
          });
          Utils.reportError(
            '[弱网模式] 画质带不动，降低：$lowered，等了 '
            '${_flightWaited.toStringAsFixed(0)} 秒，'
            '位置 ${_seconds(_lastGoodPosition)}，'
            '已缓冲到 ${_seconds(player.state.buffer)}',
          );
          return;
        }
      }
      if (_flightWaited >= FlightMode.pictureWait + grace &&
          FlightMode.mayAsk) {
        _askAboutPicture(player, source);
      }
    });
  }

  /// The picture keeps playback waiting and there is no quality left to
  /// lower to: the viewer is asked (FlightAsk), and the video goes on as it
  /// is unless they take the sound alone. Not asked again for a while
  /// after they went on waiting (FlightMode.pictureKept).
  void _askAboutPicture(Player player, DataSource source) {
    _flightAsking = true;
    final speed = _playbackSpeed.value;
    final waited = _flightWaited.round();
    FlightLog.event('ask', {'wait': waited, 'gone': _flightGone, 'x': speed});
    FlightAsk.show(
      // Faster than it is made: it may be the speed the link does not
      // carry, not the picture, and the viewer is the one who can tell
      // which they would rather have.
      text: speed > 1.01 ? '网速带不动 $speed 倍速的画面' : '网速带不动画面',
      onClosed: (soundOnly) {
        _flightAsking = false;
        _flightWaited = 0;
        // Another video by now, or this one opened again.
        if (!identical(_videoPlayerController, player) ||
            !identical(dataSource, source)) {
          return;
        }
        if (soundOnly) {
          _playSoundOnly(player, waited);
        } else {
          FlightMode.pictureKept();
        }
      },
    );
  }

  /// The video is opened again with its sound alone, where it was, as the
  /// viewer said when asked: the sound's track only, so that nothing of
  /// the picture is read or fetched (turning the picture's track off would
  /// leave mpv in the read it is waiting in). This video and no other: the
  /// next one has its picture, and this one has it back with 听视频 in the
  /// player's menu.
  void _playSoundOnly(Player player, int waited) {
    final position = _lastGoodPosition;
    final speed = _playbackSpeed.value;
    Utils.reportError(
      '[弱网模式] 画面带不动，观众选了只放声音：等了 $waited 秒'
      '${_flightGone == 0 ? '' : '（另有 $_flightGone 秒断网，不算）'}，'
      '位置 ${_seconds(position)}，已缓冲到 ${_seconds(player.state.buffer)}，'
      '${_ripperProxy == null ? '直连' : '线程撕裂者 ${_ripperProxy!.concurrency} 线程'}，'
      '$speed 倍速',
    );
    FlightMode.soundOnlyChosen();
    _flightSoundOnlyOf = cid;
    FlightLog.event('giveup', {
      'wait': waited,
      'gone': _flightGone,
      'x': speed,
    });
    onlyPlayAudio.value = true;
    SmartDialog.showToast(
      '这个视频只放声音，在播放器菜单里关掉「听视频」恢复画面',
      displayTime: const Duration(seconds: 3),
    );
    if (onReopenHere case final reopen?) {
      reopen(position);
    } else {
      try {
        player.setProperty('file-local-options/vid', 'no');
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------
  // 弱网模式's record (FlightLog): what this video's playback and its proxy
  // did, for the mode's figures to be set by after the flight. Looks only;
  // nothing here changes what plays.

  Timer? _flightSampler;
  final _flightClock = Stopwatch()..start();
  int _flightTick = 0;

  /// The video has played since it was opened: its first wait is its
  /// start (written as `first`), the ones after it are stalls.
  bool _flightPlayed = false;
  int? _flightStallAt;
  int _flightStallGone = 0;
  bool _flightStallSeek = false;

  // The proxy's requests, taken every ten seconds, written every minute.
  int _pxRequests = 0;
  int _pxFailed = 0;
  int _pxTimedOut = 0;
  int _pxCanceled = 0;
  int _pxBytes = 0;
  int _pxSilence = 0;
  final _pxFirstByte = <int>[];

  /// The last video played from the network, for the network test
  /// (FlightProbe): its speed is measured on what a video is fetched from.
  static ({List<String> urls, DateTime at})? flightProbeTarget;

  /// A video was opened: a line for it, then one every ten seconds, and
  /// one for every wait on the download.
  void _recordFlight(Player player) {
    _flightSampler?.cancel();
    _flightSampler = null;
    final source = dataSource;
    if (isLive || source is! NetworkSource) return;
    if (source.videoCandidates case final urls? when urls.isNotEmpty) {
      flightProbeTarget = (urls: List.of(urls), at: DateTime.now());
    }
    if (!FlightLog.recording) return;
    FlightLog.add('open', {
      'q': source.videoQuality,
      'cn': FlightExit.mainland,
      'so': onlyPlayAudio.value,
      'px': _ripperProxy != null,
      'kb': (source.bitrate ?? 0) ~/ 1000,
      'x': _playbackSpeed.value,
    });
    _flightTick = 0;
    _flightPlayed = false;
    _flightStallAt = null;
    _flightSampler = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!identical(_videoPlayerController, player) ||
          !identical(dataSource, source) ||
          !FlightLog.recording) {
        timer.cancel();
        return;
      }
      try {
        _sampleFlight(player);
      } catch (_) {}
    });
  }

  void _sampleFlight(Player player) {
    // Away, nothing is known of the link (and nothing downloads, on iOS):
    // a wait that was under way is not one of the link's.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      _flightStallAt = null;
      return;
    }
    final state = player.state;
    final proxy = _ripperProxy;
    final waiting = state.playing && state.buffering;
    final gone = proxy?.sinceBytes?.inSeconds;

    if (!waiting) {
      if (state.playing && !_flightPlayed) {
        _flightPlayed = true;
        // With its sound alone too, which has no first picture to time
        // (`first`): from the video being set, to the second.
        if (_startup case final trace?) {
          FlightLog.add('play', {'ms': trace.elapsed + trace.before});
        }
      }
      if (_flightStallAt case final from?) {
        _flightStallAt = null;
        FlightLog.add(_flightStallSeek ? 'seek' : 'stall', {
          'ms': _flightClock.elapsedMilliseconds - from,
          'gone': _flightStallGone,
          'pos': state.position.inSeconds,
        });
      }
    } else if (_flightPlayed) {
      if (_flightStallAt == null) {
        _flightStallAt = _flightClock.elapsedMilliseconds;
        _flightStallGone = 0;
        // Within two seconds of a seek: the viewer's doing.
        _flightStallSeek =
            DateTime.now().difference(_appMovedAt) < const Duration(seconds: 2);
      }
      if (_flightLinkGone) _flightStallGone++;
    }

    if (++_flightTick % 10 != 0) return;
    var rx = 0;
    if (proxy != null) {
      final stats = proxy.takeStats();
      rx = stats.bytes * 8 ~/ 10000;
      _gatherProxyStats(stats);
    }
    // A paused video with its cache full says the same thing every time.
    if (state.playing || rx > 0) {
      final ahead = (state.buffer - state.position).inSeconds;
      FlightLog.add('s', {
        'pos': state.position.inSeconds,
        'buf': ahead < 0 ? 0 : ahead,
        'w': waiting,
        'idle': proxy?.playerIdle ?? true,
        'rx': rx,
        'gone': gone ?? -1,
      });
    }
    if (_flightTick % 60 == 0) _writeProxyStats();
  }

  void _gatherProxyStats(RipperLinkStats stats) {
    _pxRequests += stats.requests;
    _pxFailed += stats.failed;
    _pxTimedOut += stats.timedOut;
    _pxCanceled += stats.canceled;
    _pxBytes += stats.bytes;
    if (stats.longestSilenceMs > _pxSilence) {
      _pxSilence = stats.longestSilenceMs;
    }
    if (_pxFirstByte.length < 512) _pxFirstByte.addAll(stats.firstByteMs);
  }

  /// The proxy's requests since this was last written: a line, if any.
  void _writeProxyStats() {
    if (_pxRequests > 0) {
      FlightLog.add('px', {
        'req': _pxRequests,
        'err': _pxFailed,
        'to': _pxTimedOut,
        'cut': _pxCanceled,
        'fb': FlightRecord.spread(_pxFirstByte),
        'sil': _pxSilence,
        'kb': _pxBytes ~/ 1024,
      });
    }
    _pxRequests = _pxFailed = _pxTimedOut = _pxCanceled = 0;
    _pxBytes = _pxSilence = 0;
    _pxFirstByte.clear();
  }

  /// A proxy is about to be closed: what its requests did is taken first.
  void _takeProxyStats(BtrRangeProxy? proxy) {
    if (proxy == null || !FlightLog.recording) return;
    try {
      if (proxy.reusedBytes > 0) {
        FlightLog.add('reuse', {'kib': proxy.reusedBytes ~/ 1024});
        proxy.reusedBytes = 0;
      }
      _gatherProxyStats(proxy.takeStats());
      _writeProxyStats();
    } catch (_) {}
  }

  /// From the old proxy's close to mpv taking the new file: what mpv says of
  /// the old stream meanwhile is not logged ([_noteMpvError]). A time, not
  /// a flag: an open that returns early or throws never came to clear one,
  /// and mpv's errors stayed unlogged from then on.
  DateTime _droppingOldStreamUntil = DateTime(0);
  bool get _droppingOldStream =>
      DateTime.now().isBefore(_droppingOldStreamUntil);

  /// The player is kept from one video to the next, and so is what was set
  /// on it for the one before. A log showed the switch to the next video in
  /// a list with no picture at all (data there, no frame in 15 s), the video
  /// before black as well when switched back to, until the page was left,
  /// which makes a new player.
  /// - [_videoOffFor] names the player, not the file: a track turned off in
  ///   the background for one video kept [_videoOff] from turning it off
  ///   for the next (decoded and drawn in the background then), and the
  ///   return from turning it on.
  /// - mpv keeps a track selection (`options/vid`) and the decoder
  ///   (`options/hwdec`) across files; anything that left them off is put
  ///   right and logged, to see which it was.
  void _freshVideoOptions(Player player) {
    final videoWasOff = identical(_videoOffFor, player);
    _videoOffFor = null;
    String read(String name) {
      try {
        return player.getProperty(name);
      } catch (_) {
        return '?';
      }
    }

    final found = <String>[];
    final vid = read('options/vid');
    if (vid != 'auto' && vid != '?') {
      try {
        player.setProperty('vid', 'auto');
      } catch (_) {}
      // Turned off in the background for the file before: expected.
      if (!videoWasOff) found.add('视频轨 $vid');
    }
    final hw = hwdec;
    if (hw != null &&
        hw != 'no' &&
        !_reseeding &&
        read('options/hwdec') == 'no') {
      try {
        player.setProperty('hwdec', hw);
      } catch (_) {}
      found.add('硬件解码被关着');
    }
    if (found.isNotEmpty) {
      _startup?.mark('上一个视频留下：${found.join('，')}，已恢复');
    }
  }

  /// Reopens the video where its stream broke off: fresh addresses (a long
  /// pause can outlive their signatures) and a fresh thread-ripper proxy. Set
  /// by the page that owns the playback; [refreshPlayer] without one.
  /// [position] is where to resume.
  Future<void>? Function(Duration position)? onStreamBrokeOff;

  ({int position, DateTime at, int count})? _lastBreakOff;

  _StartupTrace? _startup;

  /// What the page did before it set the video (see [noteBeforeOpen]).
  final _beforeOpen = <(DateTime, String)>[];

  /// A step before the video is set (the card pressed, the page opened, the
  /// play address fetched), for the start's log: its time counted from the
  /// player opening the video alone left out the wait before it.
  void noteBeforeOpen(DateTime at, String note) => _beforeOpen.add((at, note));

  /// A start that took longer than 2.5 s goes to the in-app logs (设置 →
  /// 日志) with its timeline, from the video being set to the playhead moving
  /// with a picture: where a black start spends its time, without guessing.
  void _traceStartup(Duration position) {
    final trace = _startup;
    if (trace == null || trace.done) return;
    if (!trace.has('frame') || !trace.has('playing')) return;
    trace
      ..mark('画面开始走 ${position.inMilliseconds}ms')
      ..done = true;
    _ripperProxy?.onTrace = null;
    FlightLog.add('first', {
      'ms': trace.elapsed + trace.before,
      'open': trace.elapsed,
    });
    if (trace.elapsed + trace.before >= 2500) Utils.reportError(trace.report);
    _checkShown(trace);
  }

  DateTime _sizeLookedAt = DateTime(0);

  /// media_kit sets the picture's size to 0 as a file is opened and takes
  /// the new file's from mpv's change of video-out-params; the page shows no
  /// picture while it is 0. mpv tells a client of a change only if the value
  /// differs from the one the client last had: a next video of the same
  /// size, open before the client looked in between (its data downloaded
  /// ahead, the picture there within a tenth of a second), is no change, and
  /// the size stayed 0. Logs showed such starts in a list of videos: sound,
  /// the playhead moving, frames decoded, a size of 0x0 on the page and a
  /// black picture until the video was left. With the playhead moving and
  /// the size still 0, it is read from mpv and given to media_kit here.
  void _mendPictureSize(Player player, Duration position) {
    if (player.state.width > 0 ||
        position <= Duration.zero ||
        onlyPlayAudio.value) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_sizeLookedAt) < const Duration(milliseconds: 250)) {
      return;
    }
    _sizeLookedAt = now;
    int? read(String name) {
      try {
        return int.tryParse(player.getProperty(name));
      } catch (_) {
        return null;
      }
    }

    final dw = read('video-out-params/dw');
    final dh = read('video-out-params/dh');
    if (dw == null || dh == null || dw <= 0 || dh <= 0) return;
    // As media_kit does: turned by 90 or 270 degrees, the sides swap.
    final turned = (read('video-out-params/rotate') ?? 0) % 180 != 0;
    final width = turned ? dh : dw;
    final height = turned ? dw : dh;
    player.state
      ..width = width
      ..height = height;
    // What media_kit does itself on mpv's change of video-out-params.
    // ignore: invalid_use_of_protected_member
    final sizes = player.sizeController;
    if (!sizes.isClosed) sizes.add((width, height));
    _startup
      ?..mark('mpv 没有报新画面的尺寸，已补上')
      ..mark('解码出第一帧 ${dw}x$dh', once: 'frame');
    Utils.reportError(
      '[画面尺寸补报] ${width}x$height，位置 ${_seconds(position)}，'
      '起播 ${_startup?.elapsed ?? -1}ms',
    );
  }

  /// mpv has a picture and plays: a second on, the page should have it to
  /// show. A black picture of that kind is logged with what was missing.
  void _checkShown(_StartupTrace trace) {
    if (onlyPlayAudio.value) return;
    final player = _videoPlayerController;
    Future<void>.delayed(const Duration(seconds: 1), () {
      if (!identical(_startup, trace) ||
          !identical(_videoPlayerController, player) ||
          _playerCount == 0) {
        return;
      }
      // The page is on its way to another video (it hides this one's last
      // picture itself): logs showed that taken for a black picture.
      if (stalePicture.value) return;
      final ctr = _videoController;
      final rect = ctr?.rect.value;
      final shown =
          ctr?.id.value != null &&
          rect != null &&
          rect.width > 1 &&
          rect.height > 1 &&
          ctr!.player.state.width > 0 &&
          !stalePicture.value;
      if (shown) return;
      Utils.reportError(
        '[画面没显示] ${trace.label}，起播 ${trace.elapsed}ms，'
        '${player == null ? '' : _videoState(player)} '
        '${_shownState()} 遮挡 ${stalePicture.value}',
      );
    });
  }

  /// A seek asked for by the user (the progress bar, a gesture, a time in a
  /// comment) until the picture moves again from there, or, paused, until
  /// the data is there: logged when that took 2 s or more, or did not happen
  /// in 15 s. Seeks made in a row are one trace. Logs only showed a seek
  /// after the fact (the playhead at the new place, the cache stuck at the
  /// old), not where the time went.
  _StartupTrace? _seekTrace;
  Duration _seekTarget = Duration.zero;

  void _traceSeek(Player player, Duration to) {
    if (isLive) return;
    // A start still going traces this too.
    if (_startup case final startup? when !startup.done) return;
    _seekTarget = to;
    _seekInCache = _cached(player, to);
    if (_seekTrace case final trace? when !trace.done) {
      trace.mark('又跳到 ${_seconds(to)}');
      return;
    }
    final trace = _seekTrace = _StartupTrace('拖动耗时')
      ..label =
          '${_ripperProxy != null ? '线程撕裂者' : '直连'}，'
          '从 ${_seconds(player.state.position)} 跳到 ${_seconds(to)}'
      ..mark('跳转前 ${_videoState(player)} ${_cacheRanges(player)}');
    _ripperProxy?.onTrace = trace.mark;
    for (final after in const [1, 3, 6]) {
      Future<void>.delayed(Duration(seconds: after), () {
        if (trace.done || !identical(_videoPlayerController, player)) return;
        trace.mark('$after 秒 ${_videoState(player)}');
        // Paused, nothing may change once the seek is over.
        _seekProgress(player);
      });
    }
    Future<void>.delayed(const Duration(seconds: 15), () {
      if (trace.done || !identical(_seekTrace, trace)) return;
      if (identical(_videoPlayerController, player)) {
        trace.mark('15 秒 ${_videoState(player)} ${_stuckState(player)}');
      }
      trace.mark('15 秒内没有恢复');
      _endSeekTrace(trace, report: true);
    });
  }

  /// The seek's target was in mpv's cache as it was asked for: a paused seek
  /// there is over once mpv has done it, however far past the target the
  /// cache reaches. (Logs showed such seeks, the cache 48 s and 61 s past
  /// the target, logged as not recovered in 15 s.)
  bool _seekInCache = false;
  DateTime _seekingLookedAt = DateTime(0);

  static bool _cached(Player player, Duration at) {
    try {
      final state = jsonDecode(player.getProperty('demuxer-cache-state'));
      final seconds = at.inMilliseconds / 1000;
      for (final r in state['seekable-ranges'] as List) {
        if (seconds >= (r['start'] as num) &&
            seconds + 0.3 <= (r['end'] as num)) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Where mpv can seek within its cache (a seek elsewhere goes to the
  /// network): to tell a seek back that reloaded from one the cache had.
  static String _cacheRanges(Player player) {
    try {
      final state = jsonDecode(player.getProperty('demuxer-cache-state'));
      final ranges = [
        for (final r in state['seekable-ranges'] as List)
          '${(r['start'] as num).toStringAsFixed(1)}–'
              '${(r['end'] as num).toStringAsFixed(1)}s',
      ];
      return '缓存可跳 ${ranges.isEmpty ? '无' : ranges.join('、')}';
    } catch (_) {
      return '';
    }
  }

  void _endSeekTrace(_StartupTrace trace, {required bool report}) {
    trace.done = true;
    if (identical(_ripperProxy?.onTrace, trace.mark)) {
      _ripperProxy?.onTrace = null;
    }
    if (report) Utils.reportError(trace.report);
  }

  /// Playing: the playhead just past the target with no spinner. Paused: the
  /// cache reaching just past it. Values from before the seek are far from
  /// the target (a seek back) or short of it (forward), hence the windows.
  void _seekProgress(Player player) {
    final trace = _seekTrace;
    if (trace == null || trace.done) return;
    final state = player.state;
    if (state.buffering) return;
    bool justPast(Duration value, Duration within) =>
        value >= _seekTarget + const Duration(milliseconds: 300) &&
        value <= _seekTarget + within;
    if (state.playing) {
      if (!justPast(state.position, const Duration(seconds: 5))) return;
      trace.mark('画面开始走 ${_seconds(state.position)}');
    } else {
      if ((state.position - _seekTarget).abs() > const Duration(seconds: 1)) {
        return;
      }
      if (_seekInCache) {
        // The cache held the target before the seek and holds it now: mpv
        // saying the seek is over is all there is to wait for.
        if (state.buffer < _seekTarget + const Duration(milliseconds: 300)) {
          return;
        }
        // A synchronous read, and this runs at every position and buffer
        // event: four a second at most.
        final now = DateTime.now();
        if (now.difference(_seekingLookedAt) <
            const Duration(milliseconds: 250)) {
          return;
        }
        _seekingLookedAt = now;
        try {
          if (player.getProperty('seeking') != 'no') return;
        } catch (_) {
          return;
        }
      } else if (!justPast(state.buffer, const Duration(seconds: 30))) {
        return;
      }
      trace.mark('暂停中，数据已到 ${_seconds(state.buffer)}');
    }
    // A seek in the cache still decodes from the keyframe before the target
    // (up to 5 s of pictures): about 0.9 s, as two days of logs showed (41
    // entries that said no more). Logged from 2 s.
    _endSeekTrace(trace, report: trace.elapsed >= 2000);
  }

  // Tries at one place: a network that is still coming back (just back from
  // the background) gets a few seconds; a damaged file ends the third time.
  static const _breakOffRetries = [
    Duration.zero,
    Duration(seconds: 2),
    Duration(seconds: 5),
  ];

  // 弱网模式: a link that is gone comes back in seconds to minutes, and a
  // video left alone after ten seconds stayed dead until it was opened
  // again by hand. Some four minutes of tries at one place.
  static const _flightBreakOffRetries = [
    Duration.zero,
    Duration(seconds: 3),
    Duration(seconds: 6),
    Duration(seconds: 10),
    Duration(seconds: 15),
    Duration(seconds: 20),
    Duration(seconds: 20),
    Duration(seconds: 30),
    Duration(seconds: 30),
    Duration(seconds: 30),
    Duration(seconds: 30),
    Duration(seconds: 30),
  ];

  // The playhead as mpv last reported it, and when and where the app last
  // moved it (a seek, a file opened at a start position).
  Duration _reportedPosition = Duration.zero;
  DateTime _appMovedAt = DateTime(0);
  Duration _appMovedTo = Duration.zero;

  /// A jump to the end held back (see [_holdJumpToEnd]): where playback was
  /// before it. [recovering] once the end that followed is being resumed.
  ({Duration from, DateTime at, bool recovering})? _jumpToEnd;

  void _appMovesPlayhead(Duration to, {Duration before = Duration.zero}) {
    _appMovedAt = DateTime.now();
    _appMovedTo = to;
    _appMovedBefore = before;
    _reportedPosition = to;
    _jumpToEnd = null;
    _lastGoodPosition = to;
    // A seek's own wait is not the picture's doing ([_watchFlightPicture]).
    _flightWaited = 0;
  }

  /// How far before [_appMovedTo] the playhead may land: a video resumed
  /// from the keyframe before where it was left ([_keyframeStartOf]).
  Duration _appMovedBefore = Duration.zero;

  /// [position] is where the app last moved the playhead to, give or take
  /// three seconds.
  bool _whereAppAsked(Duration position) =>
      position <= _appMovedTo + const Duration(seconds: 3) &&
      position >= _appMovedTo - _appMovedBefore - const Duration(seconds: 3);

  /// The player whose file was opened with precise seeking off (hr-seek)
  /// for its start, until that start is over ([_endKeyframeStart]).
  ///
  /// A video resumed where the history says was opened at that very time:
  /// mpv then decodes from the keyframe before it and shows nothing until
  /// it is there, so everything between the two is downloaded and decoded
  /// first, up to five seconds of video (a keyframe every five seconds).
  /// Logs of 28 such starts showed the first megabyte in, then 0.7 s more
  /// to the first picture, 1.6 s for 4K and up to 7 s, where a start from
  /// zero had its picture before that megabyte was complete. Such a start
  /// now begins at the keyframe, some seconds before where it was left.
  Player? _keyframeStartOf;

  /// Keyframes are five seconds apart, and a second for luck.
  static const _keyframeSlack = Duration(seconds: 6);

  /// The start is over (a picture is there), or the app seeks: seeks are
  /// precise again, as mpv has them by default.
  void _endKeyframeStart() {
    final player = _keyframeStartOf;
    if (player == null) return;
    _keyframeStartOf = null;
    try {
      player.setProperty('hr-seek', 'default');
    } catch (_) {}
  }

  /// Set as a file is opened, until it reports a position of its own.
  bool _openingFile = false;

  /// A position the file before reported after the next one was opened:
  /// dropped. Each start of a list's next video (autoplay at the end) went
  /// on for five seconds with a still progress bar and no heartbeat: the
  /// playhead was set to the new start (0), then the old file's last
  /// position (its end) came in, a jump to the end the app had not asked
  /// for, and [_holdJumpToEnd] held every position for five seconds. A
  /// file's own first position is near where it was opened at (ten seconds
  /// at most are waited for it).
  bool _staleFromFileBefore(Duration position) {
    if (!_openingFile) return false;
    if (_whereAppAsked(position) ||
        DateTime.now().difference(_appMovedAt) > const Duration(seconds: 10)) {
      _openingFile = false;
      return false;
    }
    _startup?.mark(
      '丢掉上一个视频晚到的位置 ${_seconds(position)}',
      once: 'stale',
    );
    return true;
  }

  /// Where playback last was. mpv's own position is 0 after a reopen that
  /// failed, and a retry from there started the video over.
  Duration _lastGoodPosition = Duration.zero;

  /// With keep-open, mpv that reaches the end of a stream with no frame on
  /// screen (the stream broke off while the app was in the background) first
  /// seeks to the last frame of the file, then reports the end: the playhead
  /// jumps to the last second, the page leaves fullscreen or moves on, and
  /// the history records the video as watched. A jump forward into the last
  /// two seconds that the app did not ask for is not passed on to the page:
  /// the end that follows resumes from before the jump. Positions stay held
  /// while that recovery runs (half a minute at most: a reopen that failed
  /// must not freeze the playhead); a jump with no end after it is let
  /// through after five seconds.
  ///
  /// A jump the app asked for lands where it asked (within a few seconds,
  /// ten seconds at most after the ask). Any jump in those ten seconds was
  /// taken for the app's own before, and the seek back to where playback
  /// was that rebuilds the decoder after the background (see
  /// [_reseedDecoder]) let a jump to the end through then.
  bool _holdJumpToEnd(NativePlayer player, Duration position) {
    final from = _reportedPosition;
    _reportedPosition = position;
    final now = DateTime.now();
    final askedFor =
        now.difference(_appMovedAt) < const Duration(seconds: 10) &&
        _whereAppAsked(position);
    if (!askedFor && (position - from).abs() > const Duration(seconds: 3)) {
      _bgTrace?.mark(
        '位置从 ${_seconds(from)} 跳到 ${_seconds(position)}（不是 App 发起的），'
        '时长 ${_seconds(player.state.duration)}',
      );
    }
    if (_jumpToEnd case final jump?) {
      final held = now.difference(jump.at);
      if (held < const Duration(seconds: 5) ||
          (jump.recovering && held < const Duration(seconds: 30))) {
        return true;
      }
      _jumpToEnd = null;
    }
    final duration = player.state.duration;
    if (isLive ||
        dataSource is FileSource ||
        duration <= Duration.zero ||
        askedFor ||
        position - from <= const Duration(seconds: 5) ||
        duration - position > const Duration(seconds: 2)) {
      return false;
    }
    _jumpToEnd = (from: from, at: now, recovering: false);
    return true;
  }

  /// mpv ends a file also when its stream breaks off: a connection that died
  /// while the app was in the background, or the thread-ripper proxy's
  /// socket that iOS reclaimed meanwhile. It reads that as the end, and the
  /// page would move on to the next video. An end well before the duration
  /// resumes playback instead (see [_recoverStream] for one that keeps
  /// breaking off at the same place).
  bool _resumeIfStreamBrokeOff(NativePlayer player) {
    if (isLive || dataSource is FileSource) return false;
    final duration = player.state.duration;
    final jump = _jumpToEnd;
    // mpv's playhead is at the end already when it jumped there first.
    final position = jump?.from ?? player.state.position;
    if (duration <= Duration.zero ||
        duration - position <= const Duration(seconds: 5)) {
      _jumpToEnd = null;
      return false;
    }
    if (!_recoverStream(position)) {
      _jumpToEnd = null;
      return false;
    }
    if (jump != null) {
      _jumpToEnd = (from: jump.from, at: DateTime.now(), recovering: true);
    }
    return true;
  }

  /// Reopens at [position] (see [onStreamBrokeOff]). Breaking off again at
  /// the same place within a minute waits a little longer each time (see
  /// [_breakOffRetries]); once those are used up it is left alone, so that a
  /// damaged file cannot loop. Returns whether it reopens.
  bool _recoverStream(Duration position) {
    FlightMode.noteBrokeOff();
    final now = DateTime.now();
    final flight = FlightMode.on;
    final retries = flight ? _flightBreakOffRetries : _breakOffRetries;
    final again = switch (_lastBreakOff) {
      // 弱网模式's tries are up to half a minute apart, and each takes its
      // own time to fail.
      final last? =>
        now.difference(last.at) < Duration(minutes: flight ? 3 : 1) &&
            (position.inSeconds - last.position).abs() <= 5,
      null => false,
    };
    final count = again ? _lastBreakOff!.count + 1 : 1;
    if (count > retries.length) {
      _lastBreakOff = null;
      if (flight) {
        SmartDialog.showToast(
          '网络一直没有回来，先停在这里；网络恢复后点播放或重新进入视频',
          displayTime: const Duration(seconds: 4),
        );
      }
      return false;
    }
    _lastBreakOff = (position: position.inSeconds, at: now, count: count);
    FlightLog.event('broke', {'pos': position.inSeconds, 'try': count});
    SmartDialog.showToast(
      count == 1 ? '视频连接中断，正在恢复' : '视频连接中断，正在重试（$count/${retries.length}）',
      displayTime: const Duration(milliseconds: 800),
    );
    // Not if another video (or none) is playing by then.
    final generation = _ripperGeneration;
    Future.delayed(retries[count - 1], () {
      if (generation != _ripperGeneration || _playerCount == 0) return;
      if (onStreamBrokeOff case final reopen?) {
        reopen(position);
      } else {
        refreshPlayer(at: position);
      }
    });
    return true;
  }

  Future<void>? refreshPlayer({Duration? at}) {
    if (dataSource is FileSource) {
      return null;
    }
    if (_videoPlayerController case final ctr? when (ctr.current.isNotEmpty)) {
      var media = ctr.current.last;
      if (!isLive) {
        final start = at ?? ctr.state.position;
        // The file's options are given again with it. Not the start from a
        // keyframe (that was for its first opening, and nothing would end
        // it here: [_keyframeStartOf]); and the video track it was changed
        // to, where mpv would take the file's first ([switchVideoStream]).
        final extras = {...?media.extras}
          ..remove('hr-seek')
          ..remove('vid');
        if (identical(_qualitiesOf, ctr)) {
          if (_vidWanted case final vid?) extras['vid'] = vid;
        }
        _keyframeStartOf = null;
        media = media.copyWith(start: start, extras: extras);
        _appMovesPlayhead(start);
      }
      _ripperRestarting = true;
      return ctr.open(media, play: true);
    }
    return null;
  }

  // 开始播放
  Future<void> _initializePlayer() async {
    if (_instance == null) return;
    // 设置倍速
    if (_videoPlayerController != null) {
      final speed = isLive ? 1.0 : playbackSpeed;
      if (_videoPlayerController!.state.rate != speed) {
        await setPlaybackSpeed(speed);
      }
    }
    _initVideoFit();

    // 自动播放
    if (_autoPlay) {
      playIfExists();
    }
  }

  List<StreamSubscription>? _subscriptions;
  final Set<ValueChanged<Duration>> _positionListeners = {};
  final Set<ValueChanged<PlayerStatus>> _statusListeners = {};

  Timer? _wakeLockTimer;

  void _startWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = Timer(
      const Duration(milliseconds: 500),
      _stopWakeLock,
    );
  }

  void _stopWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = null;
  }

  void _stopWakeLock() {
    WakelockPlus.disable();
    _updatePlaybackState(debugLabel: 'onVideoPaused');
  }

  void _updatePlaybackState({Duration? position, String? debugLabel}) {
    videoPlayerServiceHandler?.onUpdateState(
      playerStatus,
      isBuffering.value,
      isLive,
      position: position ?? _videoPlayerController!.state.position,
      speed: playbackSpeed,
      debugLabel: debugLabel,
    );
    _updateIOSPip(position);
  }

  /// 播放事件监听
  void _startListeners(NativePlayer player) {
    assert(_subscriptions == null);
    final stream = player.stream;
    _subscriptions = [
      /// playing
      stream.playing.listen((bool playing) {
        if (playing) {
          _startup?.mark('开始播放', once: 'playing');
          _bgTrace?.mark('开始播放');
          if (Platform.isIOS && _videoPlayerController != null) {
            _videoOffIfAway(_videoPlayerController!);
          }
          if (_traceNextPlay) {
            _traceNextPlay = false;
            if (_videoPlayerController case final player?) {
              _sampleLater(player, const Duration(seconds: 1), '开始播放 1 秒');
              _sampleLater(player, const Duration(seconds: 3), '开始播放 3 秒');
              _reportBackgroundLater(const Duration(seconds: 4));
            }
          }
          playerStatus = .playing;
          _stopWakeLockTimer();
          _updatePlaybackState();
          WakelockPlus.enable();

          if (_isAutoEnterPip) {
            if (_isCurrVideoPage) {
              enterPip(autoEnter: true);
            } else {
              _disableAutoEnterPip();
            }
          }
        } else {
          _bgTrace?.mark('暂停');
          playerStatus = .paused;
          _startWakeLockTimer();
          _disableAutoEnterPip();
          _updateIOSPip();
        }

        for (final element in _statusListeners) {
          element(playing ? .playing : .paused);
        }

        final seconds = videoPlayerController!.state.position.inSeconds;
        if (seconds != 0) {
          makeHeartBeat(seconds, type: .status);
        }
      }),

      ///completed
      stream.completed.listen((bool completed) {
        if (completed) {
          _bgTrace?.mark(
            '播放器报告播完，位置 ${_seconds(player.state.position)}'
            '${_jumpToEnd == null ? '' : '（跳到末尾前在 ${_seconds(_jumpToEnd!.from)}）'}'
            ' / 时长 ${_seconds(player.state.duration)}',
          );
        }
        if (completed && _resumeIfStreamBrokeOff(player)) return;
        if (completed && _reopenLive(player)) return;
        if (completed) {
          playerStatus = .completed;
          _startWakeLockTimer();

          for (final element in _statusListeners) {
            element(.completed);
          }

          makeHeartBeat(-1, type: .completed);
        }
      }),

      /// position
      stream.position.listen((Duration position) {
        if (_staleFromFileBefore(position)) return;
        if (_holdJumpToEnd(player, position)) return;
        if (position > Duration.zero) _lastGoodPosition = position;
        _mendPictureSize(player, position);
        _traceStartup(position);
        _checkNearEnd(player, position);
        _seekProgress(player);
        _ripperProxy?.autoConcurrency?.buffer(
          // Seconds of playback left, not of media: at 2x the buffer lasts
          // half as long, and the thresholds (more threads under 6 s, fewer
          // over 15 s) are about how long playback can go on.
          (player.state.buffer - position).inMilliseconds /
              1000 /
              max(player.state.rate, 0.25),
          player.state.playing && !_ripperRestarting,
          // Not player.getProperty('demuxer-cache-idle'): a synchronous mpv
          // read waits for mpv's core, and the whole app freezes while it is
          // busy (returning from the background). The proxy knows the same.
          cacheFull: () => _ripperProxy?.playerIdle ?? false,
        );
        final posInSeconds = position.inSeconds;

        if (posInSeconds != this.position.value) {
          if (posInSeconds == 0 && playerStatus.isPlaying) {
            _updatePlaybackState(position: position);
          }

          this.position.value = posInSeconds;

          makeHeartBeat(posInSeconds);
        }

        for (final element in _positionListeners) {
          element(position);
        }
      }),
      stream.videoParams.listen((VideoParams params) {
        _bgTrace?.mark('画面参数 ${params.dw}x${params.dh}');
        if (params.dw != null) {
          _startup?.mark(
            '解码出第一帧 ${params.dw}x${params.dh}',
            once: 'frame',
          );
          _endKeyframeStart();
          _onNewPicture(player);
        }
      }),
      // In a start's log: the stream is open and read as far as its tracks
      // (the network and ffmpeg's look at the stream before, the decoder
      // and the cache after), which a start without the proxy's notes (a
      // live stream) did not tell apart.
      stream.tracks.listen((Tracks tracks) {
        // More than "auto" and "no".
        if (tracks.video.length > 2 || tracks.audio.length > 2) {
          _startup?.mark('流已打开，识别到音视频轨', once: 'tracks');
        }
      }),
      stream.duration.listen((Duration duration) {
        updateDuration(duration);
        _updateIOSPip();
      }),
      stream.buffer.listen((Duration buffer) {
        buffered.value = buffer.inSeconds;
        _seekProgress(player);
      }),
      stream.buffering.listen((bool buffering) {
        _startup?.mark(buffering ? '开始转圈' : '转圈结束');
        _bgTrace?.mark(buffering ? '开始转圈' : '转圈结束');
        _seekTrace?.mark(buffering ? '开始转圈' : '转圈结束');
        if (!buffering) _seekProgress(player);
        if (buffering &&
            !isBuffering.value &&
            !_ripperRestarting &&
            player.state.playing &&
            player.state.position > Duration.zero) {
          _ripperProxy?.autoConcurrency?.stall();
          _traceFastStall(player);
        }
        if (!buffering) _ripperRestarting = false;
        isBuffering.value = buffering;
        if (!playerStatus.isCompleted) {
          _stopWakeLockTimer();
          _updatePlaybackState();
        }
      }),
      // mpv's own errors (release builds log only those) go to the in-app
      // logs (我的 → 设置 → 关于 → 错误日志) as well: a stalled or frozen
      // player otherwise leaves no trace. The playlist, which holds signed
      // addresses, only in debug builds; an address in mpv's own text without
      // its query (the signature, the account's mid), as users paste these.
      stream.log.listen(((PlayerLog log) {
        if (log.level == 'error' || log.level == 'fatal') {
          _noteMpvError(log);
        } else {
          // Per frame, after the hardware decoder was up: not a video it
          // cannot do (that fails as the decoder is made).
          if (Platform.isIOS &&
              log.prefix == 'vd' &&
              log.text.startsWith('Error while decoding frame (hardware')) {
            _onHwDecodeFailed(player);
          }
          final trace = _bgTrace;
          if (log.level == 'warn' && trace != null && !trace.done) {
            trace.mpv(
              'mpv 警告 ${log.prefix}: '
              '${log.text.replaceAllMapped(_signedQuery, (m) => '${m[1]}?…')}',
            );
          }
          if (kDebugMode) debugPrint(log.toString());
        }
      })),
      stream.error.listen((String event) {
        if (dataSource is FileSource &&
            event.startsWith("Failed to open file")) {
          return;
        }
        if (isLive) {
          final notOpened = event.startsWith("Failed to open https://");
          if (notOpened ||
              event.startsWith('tcp: ffurl_read returned ') ||
              event.startsWith("Can not open external file https://")) {
            // The address did not open: the room's next one, at once.
            if (notOpened && _liveNextLine(event)) return;
            if (!_reopenLive(player)) {
              // mpv says one failure in two lines: one reopening for both.
              _liveReopen ??= Timer(const Duration(milliseconds: 3000), () {
                _liveReopen = null;
                if (identical(_videoPlayerController, player)) refreshPlayer();
              });
            }
          }
          return;
        }
        if (event.startsWith("Failed to open https://") ||
            // thread-ripper serves DASH through its loopback proxy
            event.startsWith("Failed to open http://127.0.0.1:") ||
            event.startsWith("Can not open external file https://") ||
            //tcp: ffurl_read returned 0xdfb9b0bb
            //tcp: ffurl_read returned 0xffffff99
            event.startsWith('tcp: ffurl_read returned ')) {
          EasyThrottle.throttle(
            'controllerStream.error.listen',
            const Duration(milliseconds: 10000),
            () => Timer(const Duration(milliseconds: 3000), () {
              // if (kDebugMode) {
              //   debugPrint("isBuffering.value: ${isBuffering.value}");
              // }
              // if (kDebugMode) {
              //   debugPrint("_buffered.value: ${_buffered.value}");
              // }
              if (isBuffering.value && buffered.value == 0) {
                // Reopening the same address failed again and again when it
                // was the thread-ripper proxy's (its socket gone in the
                // background), each time from position 0. Fresh addresses
                // and a fresh proxy, from where playback was.
                if (dataSource is FileSource) {
                  SmartDialog.showToast(
                    '视频链接打开失败，重试中',
                    displayTime: const Duration(milliseconds: 500),
                  );
                  refreshPlayer();
                } else {
                  _recoverStream(_lastGoodPosition);
                }
              }
            }),
          );
        } else if (event.startsWith('Could not open codec')) {
          SmartDialog.showToast('无法加载解码器, $event，可能会切换至软解');
        } else if (!onlyPlayAudio.value) {
          if (event.startsWith("error running") ||
              event.startsWith("Failed to open .") ||
              event.startsWith("Cannot open") ||
              event.startsWith("Can not open")) {
            return;
          }
          // media_kit makes these of mpv's error lines, which are logged as
          // they come ([_noteMpvError]): only what is not one of them.
          if (!kDebugMode && !_mpvErrorTexts.remove(event)) {
            Utils.reportError('$event\n${player.state.playlist}');
          }
          // SmartDialog.showToast('视频加载错误, $event');
        }
      }),
    ];
  }

  /// 移除事件监听
  void _removeListeners() {
    _subscriptions?.forEach((e) => e.cancel());
    _subscriptions?.clear();
    _subscriptions = null;
  }

  /// mpv's error lines of the last moments, for the error stream to tell its
  /// copies of them by.
  final _mpvErrorTexts = <String>{};

  /// mpv's errors by kind (their numbers left out), with how many of each,
  /// until [_mpvErrorFlush] logs them as one entry.
  final _mpvErrors = <String, (String, int)>{};
  Timer? _mpvErrorFlush;

  /// mpv's own errors (release builds log only those) go to the in-app logs:
  /// a stalled or frozen player otherwise leaves no trace. They come in
  /// bursts (a decoder rebuilt after a trip to the background says the same
  /// thing of every frame up to the next keyframe), and two days of logs
  /// held some 900 entries of them, each with the device's description,
  /// most beside a trip that was logged anyway. Around such a trip they go
  /// into its entry; otherwise a burst is one entry, each kind of line once
  /// with its count. An address in mpv's text goes without its query (the
  /// signature, the account's mid), as users paste these.
  void _noteMpvError(PlayerLog log) {
    if (_mpvErrorTexts.length >= 64) _mpvErrorTexts.clear();
    _mpvErrorTexts.add(log.text);
    // The stream of the video before, cut off on purpose.
    if (_droppingOldStream) return;
    final line =
        '${log.prefix}: '
        '${log.text.replaceAllMapped(_signedQuery, (m) => '${m[1]}?…')}';
    final trace = _bgTrace;
    if (trace != null && !trace.done) {
      trace.mpv('mpv 报错 $line');
      return;
    }
    final kind = line.replaceAll(_digits, 'N');
    final seen = _mpvErrors[kind];
    if (seen != null) {
      _mpvErrors[kind] = (seen.$1, seen.$2 + 1);
    } else if (_mpvErrors.length < 12) {
      _mpvErrors[kind] = (line, 1);
    }
    _mpvErrorFlush ??= Timer(const Duration(seconds: 5), () {
      _mpvErrorFlush = null;
      final lines = [
        for (final (text, count) in _mpvErrors.values)
          count > 1 ? '$text（同类 $count 条）' : text,
      ];
      _mpvErrors.clear();
      if (lines.isNotEmpty) Utils.reportError('[mpv 报错]\n${lines.join('\n')}');
    });
  }

  static final _digits = RegExp(r'-?\d+');

  /// 跳转至指定位置
  Future<void> seekTo(Duration position) async {
    if (_playerCount == 0) return;
    if (position < Duration.zero) position = Duration.zero;

    _heartDuration = position.inSeconds;
    if (_videoPlayerController case final player?) {
      _traceSeek(player, position);
    }

    danmakuController?.clear();
    _ripperRestarting = true;
    _appMovesPlayhead(position);
    // Cleared as the spinner of the seek ends; a seek within the cache
    // (paused, say) may bring none, and the flag stayed set: playback was
    // then taken for not going, and its next wait for data not counted.
    _endKeyframeStart();
    final movedAt = _appMovedAt;
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (identical(_appMovedAt, movedAt) && !isBuffering.value) {
        _ripperRestarting = false;
      }
    });
    try {
      await _videoPlayerController?.seek(position);
      _updateIOSPip(position);
    } catch (e) {
      if (kDebugMode) debugPrint('seek failed: $e');
    }
  }

  /// 设置倍速
  /// The cache was sized for the speed the video was opened at: at a long
  /// press's 2x its seconds of media last half as long, and the download
  /// has to bring twice as much. Held long, playback caught up with the
  /// download and went frame by frame: mpv plays on once a second of media
  /// is back (cache-pause-wait), half a second at 2x, then waits again.
  /// The cache now holds the same playing time at the speed in force, and
  /// a wait gathers more before playback goes on: fewer, longer pauses.
  void _cacheForSpeed(double speed) {
    final player = _videoPlayerController;
    final source = dataSource;
    if (player == null || isLive || source is FileSource) return;
    _cacheSpeed = speed;
    final options = {
      ...Pref.initBuffer(
        speed,
        source is NetworkSource ? source.bitrate : null,
        _aheadNow(),
      ),
      // 弱网模式's is longer than any of these (see [_createVideoController]),
      // and longer still while dry spells come in runs ([_setPace]).
      'cache-pause-wait': FlightMode.on
          ? _pauseWaitNow()
          : (speed > 1 ? (2 * speed).clamp(1.0, 6.0) : 1.0).toStringAsFixed(1),
    }..remove('cache');
    for (final MapEntry(:key, :value) in options.entries) {
      try {
        player.setProperty(key, value);
      } catch (_) {}
    }
  }

  /// mpv decodes every frame and leaves the late ones out at the output
  /// (framedrop=vo, its default). A long press at 3x of a 4K video of 60
  /// frames a second asks the decoder for 180 a second, more than it gives:
  /// a log showed the picture 0.8 s behind the sound and two frames of three
  /// left out, with 15 to 45 s in the cache. Once every frame is late mpv
  /// shows some ten a second.
  /// Above normal speed the decoder may also skip the frames that no other
  /// frame is built from (framedrop=decoder+vo: ffmpeg's skip_frame=nonref,
  /// which leaves them out before the hardware decoder is asked, as an exact
  /// seek does on its way to its target), and only while the picture is
  /// behind (by more than 10 ms and a frame). At normal speed nothing
  /// changes.
  /// ffmpeg does this for H.264 and HEVC. Its AV1 decoder skips nothing
  /// short of every frame but the keyframes, so an AV1 video gains nothing
  /// here; [_pressEnded] says which the video was.
  void _framedropForSpeed(Player player, double speed) {
    try {
      player.setProperty('framedrop', speed > 1 ? 'decoder+vo' : 'vo');
    } catch (_) {}
  }

  static double? _mpvNumber(Player player, String name) {
    try {
      return double.tryParse(player.getProperty(name));
    } catch (_) {
      return null;
    }
  }

  /// The most a long press asks the decoder for, in pixels a second: a 4K
  /// video at 120 frames a second (and a little, for 59.94 and the like).
  /// On an iPhone 17 Pro a 4K video of 60 frames a second was smooth at 2x
  /// and not at 3x, whatever the decoder skipped (see [_framedropForSpeed]:
  /// mpv starts skipping only once the output leaves frames out, and stops
  /// as the picture catches up, so it comes and goes); 1080p at 180 frames
  /// a second, a third of this, was smooth.
  ///
  /// That was ffmpeg waiting for each frame's picture before it gave
  /// VideoToolbox the next (some 125 frames a second of 4K). The library is
  /// now built with ffmpeg patched not to wait (see
  /// packages/media_kit_libs_ios_video/ios/Makefile), and the limit is set
  /// past 3x of such a video to see what that gives: a press the picture
  /// does not keep up with is logged ([_pressEnded]). To be set by what
  /// those logs say.
  static const _pressPixelRate = 3840 * 2160 * 190;

  /// The speed of a long press set to [set]: less, in steps of a quarter,
  /// for a video the decoder cannot give that fast, and never less than the
  /// speed playing now.
  double _pressSpeed(Player player, double set) {
    final width = _mpvNumber(player, 'video-params/w');
    final height = _mpvNumber(player, 'video-params/h');
    final fps = _mpvNumber(player, 'container-fps');
    if (width == null || height == null || fps == null) return set;
    final pixels = width * height * fps;
    if (pixels <= 0) return set;
    final most = _pressPixelRate / pixels;
    if (most >= set) return set;
    return max((most * 4).floor() / 4, min(set, player.state.rate));
  }

  /// The speed of the long press now or last, for its label.
  final Rxn<double> _pressSpeedInForce = Rxn<double>();

  /// What the long press's label says: the speed in force, which is less
  /// than the one set for a video the decoder cannot give that fast.
  double get pressSpeedShown =>
      _pressSpeedInForce.value ??
      (enableAutoLongPressSpeed
          ? (longPressStatus.value ? lastPlaybackSpeed : playbackSpeed) * 2
          : longPressSpeed);

  /// What a long press began with, for [_pressEnded].
  ({
    DateTime at,
    Duration position,
    double shownLate,
    double skipped,
    double rate,
    double set,
  })?
  _press;

  void _pressBegan(Player player, double rate, double set) {
    if (!longPressStatus.value) return;
    _press = (
      at: DateTime.now(),
      position: player.state.position,
      shownLate: _mpvNumber(player, 'frame-drop-count') ?? 0,
      skipped: _mpvNumber(player, 'decoder-frame-drop-count') ?? 0,
      rate: rate,
      set: set,
    );
  }

  DateTime _lastPressLog = DateTime(0);

  /// A long press that the picture did not keep up with, logged as it ends
  /// (once a minute at most): the frames a second it asked for, how many
  /// were shown, and how far the picture was behind the sound. One that kept
  /// up only because the decoder skipped frames is logged too, every ten
  /// minutes at most: it tells that the skipping works, and how much of the
  /// video it can skip. A wait for the download has its own entry
  /// ([_traceFastStall]); this one is the decoder's and the output's.
  void _pressEnded(Player player) {
    final press = _press;
    _press = null;
    if (press == null) return;
    final held = DateTime.now().difference(press.at).inMilliseconds / 1000;
    if (held < 1) return;
    final fps = _mpvNumber(player, 'container-fps') ?? 0;
    final played =
        (player.state.position - press.position).inMilliseconds / 1000;
    final late =
        (_mpvNumber(player, 'frame-drop-count') ?? 0) - press.shownLate;
    final skipped =
        (_mpvNumber(player, 'decoder-frame-drop-count') ?? 0) - press.skipped;
    // A seek during the press starts mpv's counts again.
    if (fps <= 0 || played <= 0 || late < 0 || skipped < 0) return;
    final behind = _mpvNumber(player, 'avsync') ?? 0;
    final asked = played * fps / held;
    final shown = (played * fps - late - skipped) / held;
    final keptUp = behind.abs() < 0.2 && (shown >= 20 || asked < 30);
    // A few frames are skipped in any press (1080p at 3x: one to six of
    // some thousand, an entry each time); a tenth of them is the decoder
    // being helped.
    if (keptUp && skipped < played * fps / 10) return;
    final now = DateTime.now();
    if (now.difference(_lastPressLog) < Duration(minutes: keptUp ? 10 : 1)) {
      return;
    }
    _lastPressLog = now;
    String read(String name) {
      try {
        final value = player.getProperty(name);
        return value.isEmpty ? '-' : value;
      } catch (_) {
        return '?';
      }
    }

    Utils.reportError(
      '[长按倍速] ${keptUp ? '跟上了' : '没跟上'} '
      '${press.rate}x'
      '${press.set == press.rate ? '' : '（设的 ${press.set}x，按解码能力降速）'} '
      '按了 ${held.toStringAsFixed(1)}s，'
      '${read('video-params/w')}x${read('video-params/h')} '
      '${fps.toStringAsFixed(0)}fps ${read('video-format')}'
      '（每秒要 ${asked.toStringAsFixed(0)} 帧），'
      '每秒显示 ${shown.toStringAsFixed(0)} 帧，'
      '输出丢 ${late.toStringAsFixed(0)} 帧、'
      '解码跳过 ${skipped.toStringAsFixed(0)} 帧，'
      '画面落后声音 ${behind.toStringAsFixed(2)}s，'
      '解码器 ${read('hwdec-current')}，'
      '缓存还有 ${_seconds(player.state.buffer - player.state.position)}',
    );
  }

  DateTime _lastFastStall = DateTime(0);

  /// A wait for data above normal speed, logged (once a minute at most) with
  /// what tells the network from the decoder: the cache left, the frames
  /// dropped, the proxy's connections.
  void _traceFastStall(Player player) {
    final rate = player.state.rate;
    if (rate <= 1.1 || isLive) return;
    final now = DateTime.now();
    if (now.difference(_lastFastStall) < const Duration(minutes: 1)) return;
    // With seconds in the cache it is not the download that is waited for:
    // the hardware decoder being built again seeks, and the logs held an
    // entry here (20 to 56 s in the cache) beside each of those.
    final cached = _mpvNumber(player, 'demuxer-cache-duration');
    if (cached != null && cached >= 3) return;
    // Played to the video's end, nothing is left to download: three of
    // twenty-one entries in a log were that (26.6 s of 26.7), not a wait.
    final duration = player.state.duration;
    final reached = player.state.buffer > player.state.position
        ? player.state.buffer
        : player.state.position;
    if (duration > Duration.zero &&
        duration - reached < const Duration(seconds: 1)) {
      return;
    }
    _lastFastStall = now;
    String read(String name) {
      try {
        final value = player.getProperty(name);
        return value.isEmpty ? '-' : value;
      } catch (_) {
        return '?';
      }
    }

    Utils.reportError(
      '[倍速卡顿] ${rate}x '
      '${longPressStatus.value ? '长按 ' : ''}'
      '${_ripperProxy == null ? '直连' : '线程撕裂者 ${_ripperProxy!.concurrency} 线程'} '
      '缓存 ${read('demuxer-cache-duration')}s '
      'cache-secs ${read('cache-secs')} '
      '上限 ${read('demuxer-max-bytes')} '
      '下载速度 ${read('cache-speed')}B/s '
      '${_videoState(player)}',
    );
  }

  Future<void> setPlaybackSpeed(double speed) async {
    lastPlaybackSpeed = playbackSpeed;

    if (speed == _videoPlayerController?.state.rate) return;

    await _videoPlayerController?.setRate(speed);
    _cacheForSpeed(speed);
    if (_videoPlayerController case final player?) {
      _framedropForSpeed(player, speed);
    }
    if (!isLive) _playbackSpeed.value = speed;
    _updatePlaybackState();
    if (danmakuController != null) {
      try {
        danmakuController?.updateOption(
          danmakuController!.option.copyWith(
            duration: DanmakuOptions.danmakuDuration / speed,
            staticDuration: DanmakuOptions.danmakuStaticDuration / speed,
          ),
        );
      } catch (_) {}
    }
  }

  /// 播放视频
  Future<void> play({bool repeat = false, bool hideControls = true}) async {
    if (_playerCount == 0) return;
    // 播放时自动隐藏控制条
    if (hideControls) controls = false;
    // repeat为true，将从头播放
    if (repeat) {
      await seekTo(Duration.zero);
    }

    await _videoPlayerController?.play();

    _activateAudioSession();

    playerStatus = .playing;
  }

  /// The last activation of the audio session that failed, and when: a log
  /// showed it refused (`Session activation failed`), and with no sound
  /// going out mpv's clock may not move either. Shown in the logs of a start
  /// or a seek that never moved ([_stuckState]).
  String? _audioSessionFailure;

  void _activateAudioSession() {
    audioSessionHandler
        ?.setActive(true)
        .then(
          (ok) {
            if (ok) {
              _audioSessionFailure = null;
            } else {
              _audioSessionFailure = '音频会话激活被拒绝 ${DateTime.now()}';
            }
          },
          onError: (Object e, StackTrace s) {
            _audioSessionFailure = '音频会话激活失败 ${DateTime.now()}：$e';
            Utils.reportError(e, s);
          },
        );
  }

  /// What mpv says while the playhead stands still with nothing loading:
  /// whether it waits on the cache, a seek, the sound (audio-pts, the audio
  /// output) or thinks it has ended. Synchronous reads; only when a start or
  /// a seek is given up on.
  String _stuckState(Player player) {
    String read(String name) {
      try {
        final value = player.getProperty(name);
        return value.isEmpty ? '-' : value;
      } catch (_) {
        return '?';
      }
    }

    return 'core-idle ${read('core-idle')} '
        'paused-for-cache ${read('paused-for-cache')} '
        'seeking ${read('seeking')} '
        'pause ${read('pause')} '
        'eof ${read('eof-reached')} '
        'time-pos ${read('time-pos')} '
        'audio-pts ${read('audio-pts')} '
        'ao ${read('current-ao')} '
        '缓存时长 ${read('demuxer-cache-duration')} '
        // No picture: the decoder gave none (video-params), or the output
        // took none (video-out-params), or the page shows none.
        '选轨 ${read('options/vid')} '
        '解码输出 ${read('video-params/w')}x${read('video-params/h')} '
        'vo ${read('current-vo')} '
        'vo输出 ${read('video-out-params/w')}x${read('video-out-params/h')} '
        '${_shownState()} '
        '${_audioSessionFailure ?? '音频会话正常'}';
  }

  /// What the page's video widget has to show the picture with.
  String _shownState() {
    final ctr = _videoController;
    if (ctr == null) return '无画面控制器';
    final rect = ctr.rect.value;
    final state = ctr.player.state;
    return '显示 纹理 ${ctr.id.value ?? '-'} '
        '区域 ${rect == null ? '-' : '${rect.width.toInt()}x${rect.height.toInt()}'} '
        '尺寸 ${state.width}x${state.height}';
  }

  /// 暂停播放
  Future<void> pause({bool notify = true, bool isInterrupt = false}) async {
    await _videoPlayerController?.pause();
    playerStatus = .paused;

    // 主动暂停时让出音频焦点
    if (!isInterrupt) {
      audioSessionHandler?.setActive(false);
    }
  }

  bool tripling = false;

  /// 隐藏控制条
  void hideTaskControls() {
    _timer?.cancel();
    _timer = Timer(showControlDuration, () {
      if (!isSeeking.value && !tripling && hoverDx == null) {
        controls = false;
      }
      _timer = null;
    });
  }

  void onSeekStart(int seekFrom) {
    seekPosition.value = seekFrom;
    isSeeking.value = true;
  }

  void onSeekEnd() {
    hidePreviewIfNeeded();
    hasToasted = false;
    isSeeking.value = false;
    hideTaskControls();
  }

  final RxBool volumeIndicator = false.obs;
  Timer? volumeTimer;
  bool volumeInterceptEventStream = false;

  final double maxVolume = PlatformUtils.isDesktop ? Pref.maxVolume : 1.0;
  Future<void> setVolume(double volume, {bool showIndicator = true}) async {
    if (this.volume.value != volume) {
      this.volume.value = volume;
      try {
        if (PlatformUtils.isDesktop) {
          await setVolumeCapped(_videoPlayerController, volume);
        } else {
          FlutterVolumeController.updateShowSystemUI(false);
          await FlutterVolumeController.setVolume(volume);
        }
      } catch (err) {
        if (kDebugMode) debugPrint(err.toString());
      }
    }
    if (showIndicator) {
      volumeIndicator.value = true;
    }
    volumeInterceptEventStream = true;
    volumeTimer?.cancel();
    volumeTimer = Timer(const Duration(milliseconds: 200), () {
      volumeIndicator.value = false;
      volumeInterceptEventStream = false;
      if (PlatformUtils.isDesktop) {
        setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
      }
    });
  }

  /// Toggle Change the videofit accordingly
  void toggleVideoFit(VideoFitType value) {
    _prefFit = videoFit.value = value;
    video.put(VideoBoxKey.cacheVideoFit, value.index);
  }

  /// 读取fit
  var _prefFit = VideoFitType.values[Pref.cacheVideoFit];
  void _initVideoFit() {
    if (_prefFit == .fill && _isVertical) {
      videoFit.value = .contain;
    } else {
      videoFit.value = _prefFit;
    }
  }

  /// 设置后台播放
  void setBackgroundPlay(bool val) {
    videoPlayerServiceHandler?.enableBackgroundPlay = val;
    if (!tempPlayerConf) {
      setting.put(SettingBoxKey.enableBackgroundPlay, val);
    }
  }

  set controls(bool visible) {
    showControls.value = visible;
    _timer?.cancel();
    if (visible) {
      hideTaskControls();
    }
  }

  Timer? longPressTimer;
  void cancelLongPressTimer() {
    longPressTimer?.cancel();
    longPressTimer = null;
  }

  /// 设置长按倍速状态 live模式下禁用
  Future<void> setLongPressStatus(bool val) async {
    if (isLive) {
      return;
    }
    if (controlsLock.value) {
      return;
    }
    if (longPressStatus.value == val) {
      return;
    }
    if (val) {
      if (playerStatus.isPlaying) {
        final set = enableAutoLongPressSpeed
            ? playbackSpeed * 2
            : longPressSpeed;
        final player = _videoPlayerController;
        final speed = player == null ? set : _pressSpeed(player, set);
        // Before the status: the label is built as that changes.
        _pressSpeedInForce.value = speed;
        longPressStatus.value = val;
        HapticFeedback.lightImpact();
        await setPlaybackSpeed(speed);
        if (player != null && player == _videoPlayerController) {
          _pressBegan(player, speed, set);
        }
      }
    } else {
      // if (kDebugMode) debugPrint('$playbackSpeed');
      longPressStatus.value = val;
      if (_videoPlayerController case final player?) _pressEnded(player);
      await setPlaybackSpeed(lastPlaybackSpeed);
    }
  }

  bool get isCompleted =>
      videoPlayerController!.state.completed ||
      durationInMilliseconds - positionInMilliseconds <= 50;

  // 双击播放、暂停
  Future<void> onDoubleTapCenter() async {
    if (!isLive && isCompleted) {
      _appMovesPlayhead(Duration.zero);
      await videoPlayerController!.seek(Duration.zero);
      await videoPlayerController!.play();
    } else if (videoPlayerController!.state.playing) {
      await pause();
    } else {
      await play(hideControls: false);
    }
  }

  final RxBool mountSeekBackwardButton = false.obs;
  final RxBool mountSeekForwardButton = false.obs;

  void onDoubleTapSeekBackward() {
    mountSeekBackwardButton.value = true;
  }

  void onDoubleTapSeekForward() {
    mountSeekForwardButton.value = true;
  }

  void onForward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position + duration);
  }

  void onBackward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position - duration);
  }

  void multiBackwardStart([_]) {
    isSeeking.value = true;
    seekPosition.value = max(0, seekPosition.value - fastForBackwardInSeconds);
  }

  void multiBackwardEnd() {
    if (isSeeking.value) {
      isSeeking.value = false;
      onForwardBackward(Duration(seconds: seekPosition.value));
    } else {
      onBackward(fastForBackwardDuration);
    }
  }

  void onForwardBackward(Duration duration) {
    seekTo(
      duration.clamp(Duration.zero, videoPlayerController!.state.duration),
    ).whenComplete(play);
  }

  void doubleTapFuc(DoubleTapType type) {
    if (!enableQuickDouble) {
      onDoubleTapCenter();
      return;
    }
    switch (type) {
      case DoubleTapType.left:
        // 双击左边区域 👈
        onDoubleTapSeekBackward();
        break;
      case DoubleTapType.center:
        onDoubleTapCenter();
        break;
      case DoubleTapType.right:
        // 双击右边区域 👈
        onDoubleTapSeekForward();
        break;
    }
  }

  /// 关闭控制栏
  void onLockControl(bool val) {
    feedBack();
    controlsLock.value = val;
    if (!val && showControls.value) {
      showControls.refresh();
    }
    controls = !val;
  }

  void _setFullScreen(bool val) {
    isFullScreen.value = val;
    updateSubtitleStyle();
  }

  double screenRatio = 0.0;
  bool isManualFS = true;
  late final FullScreenMode mode = Pref.fullScreenMode;
  late final horizontalScreen = Pref.horizontalScreen;
  late final removeSafeArea = Pref.removeSafeArea;

  Future<void>? changeOrientation({
    required bool isVertical,
    DeviceOrientation? orientation,
  }) {
    if (orientation == null && (mode == .none || mode == .gravity)) {
      return null;
    }
    if (orientation == null &&
        (mode == .vertical ||
            (mode == .auto && isVertical) ||
            (mode == .ratio && (isVertical || screenRatio < kScreenRatio)))) {
      return portraitUpMode();
    } else {
      // https://github.com/flutter/flutter/issues/73651
      // https://github.com/flutter/flutter/issues/183708
      if (Platform.isAndroid) {
        if ((orientation ?? _orientation) == .landscapeRight) {
          return landscapeRightMode();
        } else {
          return landscapeLeftMode();
        }
      } else {
        if (orientation == .landscapeLeft) {
          return landscapeLeftMode();
        } else {
          return landscapeRightMode();
        }
      }
    }
  }

  // 全屏
  bool _fsProcessing = false;
  Future<void> triggerFullScreen({
    bool status = true,
    bool inAppFullScreen = false,
    DeviceOrientation? orientation,
    bool isManualFS = true,
  }) async {
    if (isDesktopPip) return;
    if (isFullScreen.value == status) return;

    if (_fsProcessing) return;
    _fsProcessing = true;
    this.isManualFS = isManualFS;
    try {
      if (status) {
        if (PlatformUtils.isMobile) {
          hideSystemBar();
          await changeOrientation(
            isVertical: isVertical,
            orientation: orientation,
          );
        } else {
          enterDesktopFullScreen(inAppFullScreen: inAppFullScreen);
        }
      } else {
        if (PlatformUtils.isMobile) {
          if (!removeSafeArea) {
            showSystemBar();
          }
          if (orientation == null && mode == .none) {
            return;
          }
          await resetScreenRotation();
        } else {
          exitDesktopFullScreen();
        }
      }
    } finally {
      _setFullScreen(status);
      _fsProcessing = false;
    }
  }

  void addPositionListener(ValueChanged<Duration> listener) {
    if (_playerCount == 0) return;
    _positionListeners.add(listener);
  }

  void removePositionListener(ValueChanged<Duration> listener) =>
      _positionListeners.remove(listener);

  void addStatusLister(ValueChanged<PlayerStatus> listener) {
    if (_playerCount == 0) return;
    _statusListeners.add(listener);
  }

  void removeStatusLister(ValueChanged<PlayerStatus> listener) =>
      _statusListeners.remove(listener);

  /// The last progress report sent; the one a video page sends as it closes
  /// is still on its way when the page below shows again.
  static Future<void>? _lastHeartBeat;

  /// Once the last progress report is in (two seconds at most): a history
  /// read before that still has the video's place from before.
  static Future<void> heartBeatsSent() async {
    final last = _lastHeartBeat;
    if (last == null) return;
    try {
      await last.timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  static const _flightHeartEvery = Duration(seconds: 15);
  static const _flightHeartRest = Duration(minutes: 1);
  static DateTime _flightHeartFrom = DateTime(0);

  // 记录播放记录
  Future<void>? makeHeartBeat(
    int progress, {
    HeartBeatType type = .playing,
    bool isManual = false,
    dynamic aid,
    dynamic bvid,
    dynamic cid,
    dynamic epid,
    dynamic seasonId,
    dynamic pgcType,
    VideoType? videoType,
  }) {
    if (isLive ||
        !enableHeart ||
        progress == 0 ||
        (playerStatus.isPaused && !isManual)) {
      return null;
    }

    Future<bool> send({bool retry = true}) {
      final sent = VideoHttp.heartBeat(
        aid: aid ?? _aid,
        bvid: bvid ?? _bvid,
        cid: cid ?? this.cid,
        progress: progress,
        epid: epid ?? _epid,
        seasonId: seasonId ?? _seasonId,
        subType: pgcType ?? _pgcType,
        videoType: videoType ?? _videoType,
        retry: retry,
      );
      _lastHeartBeat = sent;
      return sent;
    }

    switch (type) {
      case .playing:
        if (progress - _heartDuration >= 5) {
          // 弱网模式: five seconds of the video are under two at three
          // times its speed, and every report is a request over the
          // satellite; one that fails was tried six times, while the next
          // was already due. There: one in fifteen seconds, tried once,
          // and none for a minute after one that got no answer (the link
          // is gone). The reports that matter most are not these: the one
          // at a pause and the one as the video is left say where it was
          // left, and are tried as before.
          if (FlightMode.on) {
            final now = DateTime.now();
            if (now.isBefore(_flightHeartFrom)) return null;
            _flightHeartFrom = now.add(_flightHeartEvery);
            _heartDuration = progress;
            return send(retry: false).then((answered) {
              if (!answered) {
                _flightHeartFrom = DateTime.now().add(_flightHeartRest);
              }
            });
          }
          _heartDuration = progress;
          return send();
        }
      case .status:
        if (progress - _heartDuration >= 2) {
          _heartDuration = progress;
          return send();
        }
      case .completed:
        if (playerStatus.isCompleted &&
            (durationInMilliseconds - positionInMilliseconds) <= 1000) {
          progress = -1;
        }
        return send();
    }
    return null;
  }

  void setPlayRepeat(PlayRepeat type) {
    playRepeat = type;
    if (!tempPlayerConf) video.put(VideoBoxKey.playRepeat, type.index);
  }

  void putSubtitleSettings() {
    setting.putAllNE({
      SettingBoxKey.subtitleFontScale: subtitleFontScale,
      SettingBoxKey.subtitleFontScaleFS: subtitleFontScaleFS,
      SettingBoxKey.subtitlePaddingH: subtitlePaddingH,
      SettingBoxKey.subtitlePaddingB: subtitlePaddingB,
      SettingBoxKey.subtitleBgOpacity: subtitleBgOpacity,
      SettingBoxKey.subtitleStrokeWidth: subtitleStrokeWidth,
      SettingBoxKey.subtitleFontWeight: subtitleFontWeight,
    });
  }

  bool _isCloseAll = false;
  bool get isCloseAll => _isCloseAll;

  Future<void>? resetScreenRotation() {
    if (horizontalScreen) {
      return fullMode();
    } else {
      return portraitUpMode();
    }
  }

  void onCloseAll() {
    _isCloseAll = true;
    if (PlatformUtils.isDesktop) exitDesktopFullScreen();
    dispose();
    Get.until((route) => route.isFirst);
  }

  void dispose() {
    // 每次减1，最后销毁
    resetScreenRotation();
    cancelLongPressTimer();
    if (!_isCloseAll && _playerCount > 1) {
      _playerCount -= 1;
      _heartDuration = 0;
      return;
    }

    _playerCount = 0;
    _expiryWatch?.cancel();
    _expiryWatch = null;
    _ripperGeneration++;
    _takeProxyStats(_ripperProxy);
    FlightLog.flush();
    _ripperProxy?.close();
    _ripperProxy = null;
    if (removeSafeArea) {
      showSystemBar();
    }
    danmakuController = null;
    _stopOrientationListener();
    _disableAutoEnterPip();
    setPlayCallBack(null);
    _dropNextProxy();
    onNearEnd = null;
    _flightWatch?.cancel();
    _flightWatch = null;
    _flightSampler?.cancel();
    _flightSampler = null;
    onReopenHere = null;
    onFlightLower = null;
    onFlightSpeed = null;
    onLiveNotOpened = null;
    FlightAsk.dismiss();
    _liveRetry?.cancel();
    _liveRetry = null;
    _liveReopen?.cancel();
    _liveReopen = null;
    _linkWatch?.cancel();
    _linkWatch = null;
    dmState.clear();
    if (showSeekPreview) {
      _clearPreview();
    }
    if (Platform.isAndroid) {
      AndroidHelper$ToDart.onUserLeaveHint = null;
    } else if (Platform.isIOS) {
      _endResumeWatch();
      _videoOffFor = null;
      _hwFailWatch?.cancel();
      _hwFailedAway = false;
      IOSPipHelper.dispose();
    }
    _timer?.cancel();
    // _position.close();
    // _playerEventSubs?.cancel();
    // _sliderPosition.close();
    // _sliderTempPosition.close();
    // _isSliderMoving.close();
    // _duration.close();
    // _buffered.close();
    // _showControls.close();
    // _controlsLock.close();

    // playerStatus.close();
    // dataStatus.close();

    if (PlatformUtils.isDesktop && isAlwaysOnTop.value) {
      WindowController.instance.window?.isAlwaysOnTop = false;
    }

    _removeListeners();
    _positionListeners.clear();
    _statusListeners.clear();
    _stopWakeLockTimer();
    WakelockPlus.disable();
    if (kDebugMode) {
      debugPrint('dispose player');
    }
    _videoPlayerController?.dispose();
    _videoPlayerController = null;
    _videoController = null;
    _instance = null;
    videoPlayerServiceHandler?.clear();
  }

  static void updatePlayCount() {
    if (_instance?._playerCount == 1) {
      _instance?.dispose();
    } else {
      _instance?._playerCount -= 1;
    }
  }

  void setContinuePlayInBackground() {
    continuePlayInBackground.toggle();
    if (!tempPlayerConf) {
      setting.put(
        SettingBoxKey.continuePlayInBackground,
        continuePlayInBackground.value,
      );
    }
  }

  late final Map<String, ui.Image?> previewCache = {};
  LoadingState<VideoShotData>? videoShot;
  double? hoverDx;
  late final RxBool showPreview = false.obs;
  late final showSeekPreview = Pref.showSeekPreview;
  late final previewIndex = RxnInt();

  void updatePreviewIndex(int seconds) {
    if (videoShot == null) {
      videoShot = LoadingState.loading();
      getVideoShot();
      return;
    }
    if (videoShot case Success(:final response)) {
      showPreview.value = true;
      final index = max(
        0,
        (response.index.where((item) => item <= seconds).length - 2),
      );
      if (previewIndex.value != index) {
        previewIndex.value = index;
      } else if (hoverDx != null) {
        previewIndex.refresh();
      }
    }
  }

  void hidePreviewIfNeeded() {
    if (showSeekPreview) {
      hidePreview();
    }
  }

  void hidePreview() {
    hoverDx = null;
    showPreview.value = false;
  }

  void _clearPreview() {
    hidePreview();
    previewIndex.value = null;
    videoShot = null;
    for (final i in previewCache.values) {
      i?.dispose();
    }
    previewCache.clear();
  }

  Future<void> getVideoShot() async {
    // Not in 弱网模式 as the viewer set it: sheets of pictures, of the
    // link the video needs.
    if (FlightMode.setByHand) return;
    videoShot = await VideoHttp.videoshot(bvid: bvid, cid: cid!);
  }

  int _screenshotState = 0;
  Future<void> takeScreenshot() async {
    if (_screenshotState > 0) return;
    _screenshotState = 1;
    SmartDialog.showToast('截图中');
    final image = await videoPlayerController?.screenshot();
    if (image != null) {
      SmartDialog.showToast('点击弹窗或按 Enter 保存截图');
      await showDialog(
        context: Get.context!,
        requestFocus: true,
        builder: (context) {
          Future<void> save() async {
            if (_screenshotState > 1) return;
            _screenshotState = 2;
            final bytes = await image.toByteData(format: .png);
            if (bytes != null) {
              final time = DurationUtils.formatDuration(
                positionInMilliseconds / 1000,
              ).replaceAll(':', '-');
              ImageUtils.saveByteImg(
                bytes: bytes.buffer.asUint8List(),
                fileName: 'screenshot_${cid}_$time',
              );
            } else {
              SmartDialog.showToast('保存失败');
            }
            Get.back();
          }

          return Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                final key = event.logicalKey;
                if (key == .keyS || key == .enter || key == .numpadEnter) {
                  save();
                  return .handled;
                }
              }
              return .ignored;
            },
            child: GestureDetector(
              onTap: save,
              child: Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: min(MediaQuery.widthOf(context) / 3, 350),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(
                          width: 5,
                          color: ColorScheme.of(context).surface,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: RawImage(image: image),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
      image.dispose();
    } else {
      SmartDialog.showToast('截图失败');
    }
    _screenshotState = 0;
  }

  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (didPop) {
      if (playerStatus.isPlaying) {
        pause();
      }

      setPlayCallBack(null);

      if (Platform.isAndroid && _playerCount <= 1) {
        _disableAutoEnterPip();
        if (!setSystemBrightness) {
          ScreenBrightnessPlatform.instance.resetApplicationScreenBrightness();
        }
      }

      return;
    }

    if (controlsLock.value) {
      onLockControl(false);
      return;
    }
    if (isDesktopPip) {
      exitDesktopPip();
      return;
    }
    if (isFullScreen.value) {
      triggerFullScreen(status: false);
      return;
    }
    Get.back();
  }
}
