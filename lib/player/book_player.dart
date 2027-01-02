import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide AudioTrack;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/network/api_config.dart';
import '../core/storage/bookmark_store.dart';
import '../core/storage/cache_store.dart';
import '../core/storage/shelf_store.dart';
import '../models/audio_stream.dart';
import '../models/book.dart';
import '../models/chapter.dart';
import '../services/audio_focus.dart';
import '../services/bili_api.dart';
import '../services/device_service.dart';
import '../services/log_collector.dart';
import '../services/umeng_analytics.dart';

/// 从缓存页播放一集的结果
///
/// 「文件不存在」和「文件在但打不开」是两回事：前者要提示重新缓存，
/// 后者缓存是好的，只需要告诉用户这次改成了在线播放。
enum CachePlayOutcome { okOffline, okOnline, fileMissing, failed }

/// 从书架播放一本书的结果
///
/// 「没网」和「作品已下架」要分开：前者应该退回离线缓存/提示网络，
/// 后者要问用户是否把这本已经听不了的书移出书架。
enum ShelfPlayOutcome { ok, bookGone, loadFailed }

/// 响度补偿增益（线性倍率）：+3dB = 10^(3/20) ≈ 1.4125。
///
/// FFmpeg 的 volume 滤镜用 av_expr 解析表达式，**不支持 dB 后缀**
///（libavfilter/af_volume.c 的 set_volume 直接 av_expr_eval），
/// 写 `volume=3dB` 必然解析失败，只能给线性倍率。
const double kLoudnessGainLinear = 1.4125;

/// mpv softvol 曲线指数：volume 属性值 → 实际线性增益是三次方。
///
/// mpv 0.35.1 的 player/audio.c:168-169 `audio_update_volume`：
///   gain = pow(softvol_volume / 100, 3)
/// —— 所以 volume=141 不是「+3dB（1.4125×）」，而是 1.4125³ = 2.82×
/// （+9dB）；直接写线性倍率会**超放大**。
/// 依据：mpv-0.35.1/player/audio.c:168-169。
const double kMpvVolumeCurveExponent = 3.0;

/// 闪避/探测压低的线性增益倍率（压到三成）。
const double kDuckGainFactor = 0.3;

/// 目标线性增益 → 应下发给 mpv 的 volume 属性值（反解三次方曲线）。
///
/// gain ≤ 0 时返回 0（静音）。gain=1.4125 → 112.19，mpv 实际增益
/// 恰为 1.4125（+3dB），不再被三次方放大成 +9dB。
double volumeValueForGain(double gain) {
  if (gain <= 0) return 0;
  return (math.pow(gain, 1.0 / kMpvVolumeCurveExponent) * 100).toDouble();
}

/// mpv volume 属性值 → 实际线性增益（三次方曲线正向）。
double gainFromVolumeValue(double volumeValue) {
  final g = volumeValue / 100.0;
  if (g <= 0) return 0;
  return math.pow(g, kMpvVolumeCurveExponent).toDouble();
}

/// mpv 的 stream-lavf-o 参数（FFmpeg http 协议层重连策略）。
///
/// reconnect_at_eof=1 是必需的：FFmpeg libavformat/http.c:2038-2065 的判定为
///   if (!(reconnect && is_premature) && !(reconnect_at_eof && EOF))
/// reconnect=1 只覆盖「非 EOF 的断连」；而 CDN 掐流走的正是 EOF
/// （日志 ffurl_read returned 0xdfb9b0bb = AVERROR_EOF），缺 reconnect_at_eof
/// 则透明续读不触发，仍会每 ~3 分钟上抛一次重连。
/// reconnect_delay_max=3 限制退避时长，避免真文件尾无限重连。
const String kStreamLavfOptions =
    'reconnect=1,reconnect_at_eof=1,reconnect_streamed=1,'
    'reconnect_on_network_error=1,reconnect_delay_max=3';

/// 每次开流 mpv 必吐的无害提示（car1080p 实测，与媒体内容/网络无关）：
/// - lavf "No cache data directory supplied." / "Failed to create file cache."
///   （libmpv 未配置 cache 目录，App 走流式 demuxer 缓存，不影响播放）
/// - playlist "Reading plaintext playlist."（media_kit 走 playlist 加载）
/// 照单全收会在关键 buffer 占位并制造「引擎错误」假警报，故精确匹配跳过。
/// 只匹配这三句完整原文，其它 lavf/playlist 日志仍正常保留。
const Set<String> _kMpvBenignNoise = {
  'Reading plaintext playlist.',
  'No cache data directory supplied.',
  'Failed to create file cache.',
};

/// media_kit 是否会把该 mpv 日志转发到 `Player.stream.error`
/// （real.dart MPV_EVENT_LOG_MESSAGE 分支：仅 level=='error'：
/// prefix 为 file/vd/ad/cplayer/stream，或 prefix=='ffmpeg' 且文本以 tcp: 开头）。
/// 这些已被 [Player] 播放器错误记录，引擎侧再记一次就是同一错误的双份日志。
bool _mpvErrorForwardedByKit(String prefix, String level, String normText) {
  if (level != 'error') return false;
  if (prefix == 'file' ||
      prefix == 'vd' ||
      prefix == 'ad' ||
      prefix == 'cplayer' ||
      prefix == 'stream') {
    return true;
  }
  return prefix == 'ffmpeg' && normText.startsWith('tcp:');
}

/// 把 libmpv 引擎日志映射为待落 LogCollector 的（级别, 文案）；null = 不记。
///
/// 纯函数（测试可直达）。只保留 warn/fatal/error：
/// - info/debug/trace 量大且非故障取证所需 → 丢弃；
/// - `prefix=='media_kit' && level=='error'` 是 media_kit API 调用失败
///   （NativePlayer._logError → logController.add，**不会**进 stream.error）
///   → 必须记录，归为引擎错误（media_kit）；
/// - 已由 media_kit 转发到 stream.error 的 mpv error → 丢弃（Player 侧已记）；
///   实测不能靠「等待后到的 stream.error 原文」去重：media_kit 先 logController.add
///   再 errorController.add，[Mpv] 总先到达，旧实现因此仍将同一错误记了两遍；
/// - 三条无害固定提示 → 丢弃；
/// - 其余归一空白、单条超 180 字符截断（保留前缀便于定位哪一层：tls/lavf/…）。
({String level, String msg})? mpvLogLineForCollector({
  required String prefix,
  required String level,
  required String text,
}) {
  final isErr = level == 'error' || level == 'fatal';
  if (!isErr && level != 'warn') return null;
  final norm = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (norm.isEmpty) return null;
  if (_mpvErrorForwardedByKit(prefix, level, norm)) return null;
  if (_kMpvBenignNoise.contains(norm)) return null;
  final short = norm.length > 180 ? '${norm.substring(0, 180)}…' : norm;
  final src = prefix.isEmpty ? 'mpv' : prefix;
  return (
    level: isErr ? 'E' : 'W',
    msg: '引擎${isErr ? "错误" : "告警"}（$src）: $short',
  );
}

/// 听书播放器：按"章节"连播 + 断点续播 + 睡眠定时 + 系统媒体会话
class BookPlayer extends ChangeNotifier {
  BookPlayer._();
  static final BookPlayer instance = BookPlayer._();

  /// 引擎日志级别提到 warn：media_kit 默认只请求 error 级，而 CDN 掐流
  /// （ffmpeg tcp EOF）、解码/音频链告警的细节都在引擎日志里，此前只能靠
  /// adb logcat，真车无 adb 时完全失明。只影响 mpv 日志回调，不改变播放
  /// 行为；量级由 _onMpvLog 过滤 + LogCollector 重复折叠兜底。
  final Player _player = Player(
    configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
  );
  final BiliApi _api = BiliApi.instance;
  final ShelfStore _shelf = ShelfStore.instance;
  final CacheStore _cache = CacheStore.instance;

  BaseAudioHandler? _audioHandler;
  int _lastStatePush = 0;

  /// 本次打开的媒体是否已落过音频链路快照（每次 open/重连重置，暂停恢复不重复记）
  bool _audioSnapshotDone = false;

  Book? _book;
  List<Chapter> _chapters = [];

  /// _chapters 是否来自完整目录（在线/书里带的）。
  /// 离线时目录可能是从缓存索引拼的，只有已缓存的那几集。
  bool _chaptersComplete = true;
  int _index = 0;

  bool _ready = false;
  bool _loading = false;
  bool _loaded = false;
  String? _error;
  String? _playbackUrl;
  BookAudio? _lastAudio;

  final Map<int, ({String url, int ts})> _urlCache = {};
  Timer? _positionTimer;
  Timer? _sleepTimer;
  Duration _sleepRemaining = Duration.zero;

  // ---------- 倍速播放 ----------
  /// 倍速档位：0.5x ~ 3.0x；另外支持自定义任意值（0.5~3.0，步进 0.05）
  static const speedSteps = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.25,
    2.5,
    2.75,
    3.0,
  ];
  static const double minRate = 0.5;
  static const double maxRate = 3.0;
  static const _prefRate = 'abts_rate';
  double _rate = 1.0;

  // ---------- 断流自动重连（长音频） ----------
  // 断流看门狗与系统状态校正器在 setup() 里创建后随单例存活，
  // 故意不随 stop() 取消（stop 可由通知栏触发，取消后功能会永久失效）。
  /// 当前是否已成功打开音源（在线 URL 或本地文件都算）。
  /// 用它判断「音源是否还活着」，不能用 _playbackUrl：离线播放时 URL 本来就是 null。
  bool _mediaReady = false;

  /// 会话代号：stop() 会自增，进行中的重连发现代号变了就放弃，避免停止后又被唤醒播放
  int _session = 0;
  Duration _lastPos = Duration.zero;
  DateTime _lastPosAt = DateTime.now();
  bool _stallLogged = false; // 停滞取证去重：每个停滞期只记一次
  bool _reconnecting = false;

  /// 重连窗口对外展示的位置（ms）：open() 会把播放器位置归零，
  /// 系统媒体会话/通知栏在此期间保持重连前位置，避免进度闪 00:00 再跳回。
  int _reconnectKeepPosMs = 0;

  /// 正在执行 stop()：语音/通知栏可能重复下发停止指令
  bool _stopping = false;

  /// 播完本集自动暂停（小宇宙同款）：到结尾停下而不是连播下一章
  bool _stopAtChapterEnd = false;
  bool _markingDone = false;

  /// 播放位置（高频，独立于 notifyListeners，避免整页频繁重建）
  final ValueNotifier<Duration> positionTick = ValueNotifier(Duration.zero);

  /// 因系统打断（来电/其他 App 抢占）而暂停：打断结束后自动续播
  bool _pausedByInterruption = false;

  /// 是否允许自动续播。
  ///
  /// 车机熄火重启后可能自动拉起应用并下发「播放」指令，导致没操作就自己响。
  /// 只有用户真正操作过界面（触屏/按键）才置为 true；熄屏、长时间休眠、
  /// 冷启动都保持 false，媒体指令与焦点恢复都不会自动开播。
  /// 持久化到 SharedPreferences，进程重建后从盘读回。
  bool _playAllowed = false;
  static const String _kPlayAllowed = 'play_allowed';

  /// 门闩从盘加载完成的信号：媒体指令/焦点恢复必须等它读完再判断，
  /// 防止车机解锁瞬间媒体 PLAY 指令早于 SharedPreferences 读盘到达
  final Completer<void> _gateReady = Completer<void>();

  /// 门闩标记文件（与原生 ScreenEventReceiver 约定）：filesDir/abts_play_gate
  /// 原生熄屏/开机时写「locked」，Dart 放开门闩时写「open」
  static const String _gateMarkerName = 'abts_play_gate';

  /// mpv 动态缓存：30 秒 → 稳定 1 分钟后升到 60 秒，避免车机弱网卡顿。
  /// 播放中每 10 秒检查一次，无 buffering 事件则稳定时间 +10s。
  int _stableSecs = 0;
  Timer? _cacheRampTimer;
  bool _bufferedInLastTick = false;

  /// 最近一次存活采样：DST 无影响，用「墙钟增量 − 开机计时增量」判断深度休眠。
  /// 熄火休眠时墙钟继续走、elapsedRealtime 暂停，两者差值就是实际休眠时长；
  /// 普通定时器被系统节流时两者同步增长，不会被误判。
  DateTime _lastWallAt = DateTime.now();
  int _lastElapsedMs = 0;
  bool _checkingSleep = false;

  /// 超过该休眠时长视为车辆熄火过，禁止自动续播
  static const Duration _sleepGap = Duration(seconds: 60);

  /// 闪避增益下限（已接近静音就不再压低）。
  /// 单位是**线性增益**（不是 mpv volume 属性值）：≤5% 即视为近静音。
  static const double _duckGainFloor = 0.05;

  /// 是否正在闪避（提示音期间压低音量）
  bool _ducking = false;
  /// 闪避前的 mpv volume 属性值（还原时原样写回，0 表示无待还原值）
  double _volumeBeforeDuck = 0.0;

  /// 短暂打断窗口：TRANSIENT 先 duck 到 30% 继续播放，超过该时长还没
  /// GAIN 才真正 pause。导航播报 1-3s 内必然 GAIN，来电/语音助手 5s+
  /// 还不会 GAIN——用时间窗口把两类场景区分开。
  Timer? _transientPauseTimer;
  static const Duration _transientPauseDelay = Duration(seconds: 3);

  /// 音频焦点模式（系统设置可选）：
  ///   music = 音乐（默认）：现状行为不变——CAN_DUCK 闪避音量、
  ///           TRANSIENT 先 duck 3s 窗口再 pause
  ///   listen = 听书：不闪避（原生 setWillPauseWhenDucked），导航播报压低
  ///           音量；来电/语音助手唤醒暂停；来电结束或助手退出唤醒（约 5s
  ///           不再说话释放焦点）后自动恢复播放
  String _focusMode = 'music';
  bool get focusModeIsListen => _focusMode == 'listen';

  /// 听书模式打断来源标记：来电（挂断即恢复）/ 语音助手（GAIN 后延迟恢复）
  bool _pausedByCall = false;
  bool _pausedByAssistant = false;

  /// 挂起来源标记：true = 音乐流抢占型挂起（MusicWatch 通道，来源未知——
  /// 可能是助手也可能是导航巡航），音乐流恢复（musicActive）可作为结束
  /// 信号；false = 助手 TTS/麦克风/焦点 TRANSIENT 挂起，恢复只信 idle
  /// 探测（isMusicActive 在助手会话期间抖动，v1.4.56 实锤）。
  bool _suspendedByStreamGrab = false;

  /// 听书模式分流依据：来电查 TelephonyManager；导航播报走 CAN_DUCK
  /// （duck 压低音量）；语音助手走 LOSS_TRANSIENT（立即暂停）。

  /// 听书模式：助手释放焦点（GAIN 到达）后再延迟 5s 恢复，等其彻底退出唤醒
  static const Duration _assistantExitDelay = Duration(seconds: 5);
  Timer? _assistantResumeTimer;

  /// 助手会话兜底：暂停后 90s 内没等到 assistantIdle/micIdle 探测（探测
  /// 失效/系统异常）则强制续播，防止播放永久卡在暂停态。正常路径由
  /// _resumeAfterAssistant 取消。
  static const Duration _assistantFailsafe = Duration(seconds: 90);
  Timer? _assistantFailsafeTimer;

  /// 探测压低（usage 轮询通道）：导航播报与音乐模式助手 TTS 共用。
  /// 计数语义：两路同时活跃只压一次，全部结束才还原，避免互相覆盖。
  int _probeDuckCount = 0;
  /// 探测压低前的 mpv volume 属性值（还原时原样写回，0 表示无待还原值）
  double _probeVolumeBefore = 0.0;

  Player get player => _player;
  Book? get book => _book;
  List<Chapter> get chapters => _chapters;
  int get index => _index;
  bool get loading => _loading;
  bool get loaded => _loaded;
  String? get error => _error;
  String? get playbackUrl => _playbackUrl;
  BookAudio? get lastAudio => _lastAudio;
  Duration get sleepRemaining => _sleepRemaining;
  double get rate => _rate;
  bool get stopAtChapterEnd => _stopAtChapterEnd;

  /// 当前是否正在播本地缓存（离线播放）
  bool _isOffline = false;
  bool get isOffline => _isOffline;

  /// 当前章节是否已缓存
  bool get currentCached {
    final b = _book?.bvid;
    final c = currentChapter?.cid;
    if (b == null || c == null || c == 0) return false;
    return _cache.isCached(b, c);
  }

  /// 查本地缓存文件路径；文件不在则视为未缓存
  Future<String?> _cachedPathOf(String? bvid, int cid) async {
    if (bvid == null || bvid.isEmpty || cid == 0) return null;
    // 路径解析与「文件是否真的在」统一交给 CacheStore 判断，
    // 这里不要自己拼路径查 exists()，否则两处结论会不一致
    if (!_cache.isCached(bvid, cid)) return null;
    return _cache.cacheFilePath(bvid, cid);
  }

  /// 倍速显示文本（如 1.5 → "1.5x"）
  String get rateLabel {
    final r = _rate;
    return '${r % 1 == 0 ? r.toStringAsFixed(1) : r.toStringAsFixed(2).replaceAll(RegExp(r'0$'), '')}x';
  }

  /// 载入持久化的倍速（启动时调用）
  Future<void> loadRate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getDouble(_prefRate);
      if (v != null && v >= 0.5 && v <= 3.0) {
        _rate = v;
        await _player.setRate(v);
      }
    } catch (e) {
      debugPrint('[BookPlayer] load rate failed: $e');
    }
  }

  /// 设置倍速并持久化（听书常用 1.25~1.5）
  Future<void> setRate(double v) async {
    _rate = v.clamp(0.5, 3.0);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_prefRate, _rate);
    } catch (_) {}
    await _player.setRate(_rate);
    _pushState(force: true);
    notifyListeners();
  }

  /// 在档位间循环切换倍速（播放页一键）
  Future<void> cycleSpeed() async {
    final idx = speedSteps.indexWhere((e) => (e - _rate).abs() < 0.001);
    final next = speedSteps[(idx + 1) % speedSteps.length];
    await setRate(next);
  }

  // ---------- 音量（0~200%，超过 100% 走 mpv 增益） ----------
  /// 音量上限倍数：2.0 表示可放大到原始音量的 200%
  static const double maxVolumePct = 2.0;
  static const _prefVolume = 'abts_volume';
  double _volumePct = 1.0;
  /// 当前下发给 mpv 的 volume 属性值（0~130+）——闪避/还原的唯一真源。
  /// 不用 `_player.state.volume`：那是 media_kit 属性观察回调异步回填的
  /// 陈旧值（setVolume 后立刻读会拿到上一次的旧值）。
  double _volumeValue = 100.0;
  bool _volumeMaxRaised = false;
  int _volumeMaxValue = -1; // 已设置的 volume-max 值（变化才重设）

  double get volumePct => _volumePct;

  // ---------- 响度补偿与限幅（音频滤镜链） ----------
  /// 响度补偿开关：默认开，前置 +3dB 增益对齐 B 站客户端默认响度
  /// （本 App 原始直出比 B 站小声，因为 B 站默认做了响度均衡）。
  /// 限幅器常驻与开关无关——它负责让 >100% 增益平滑压顶不破音。
  static const _prefLoudnessComp = 'abts_loudness_comp';
  bool _loudnessComp = true;
  bool get loudnessComp => _loudnessComp;

  Future<void> loadLoudnessComp() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool(_prefLoudnessComp);
      if (v != null) _loudnessComp = v;
    } catch (e) {
      debugPrint('[BookPlayer] load loudness comp failed: $e');
    }
    await _applyVolume();
  }

  Future<void> setLoudnessComp(bool v) async {
    _loudnessComp = v;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefLoudnessComp, v);
    } catch (_) {}
    LogCollector.instance.i(
      'Player',
      '响度补偿 → ${v ? "开（+3dB，线性 $kLoudnessGainLinear）" : "关（原始直出）"}',
    );
    await _applyVolume();
    notifyListeners();
  }

  /// 载入持久化的音量（启动时调用）
  Future<void> loadVolume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getDouble(_prefVolume);
      if (v != null && v >= 0 && v <= maxVolumePct) _volumePct = v;
    } catch (e) {
      debugPrint('[BookPlayer] load volume failed: $e');
    }
    await _applyVolume();
  }

  /// 设置音量并持久化（0.0~2.0，1.0 为原始音量）
  Future<void> setVolumePct(double v) async {
    _volumePct = v.clamp(0.0, maxVolumePct);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_prefVolume, _volumePct);
    } catch (_) {}
    await _applyVolume();
    notifyListeners();
  }

  /// 应用当前音量：把目标**线性增益**反解成 mpv volume 属性值下发。
  ///
  /// 关键：mpv 的 volume 属性是**三次方曲线**（player/audio.c:168-169
  /// `gain = pow(softvol_volume / 100, 3)`）。直接把线性倍率当 volume
  /// 下发会被立方放大——写 141 实际是 1.4125³ = 2.82×（+9dB），而不是
  /// 设计的 +3dB。所以统一走 volumeValueForGain() 反解。
  ///
  /// 高段走渐进增益曲线；闪避期间不动实际音量，恢复时按
  /// _volumeBeforeDuck 还原。
  Future<void> _applyVolume() async {
    try {
      // 生效增益（含响度补偿）可能超 100，先保证 volume-max 足够，
      // 避免其它写入路径（如 set 命令）被上限拒绝。
      await _ensureVolumeMax();
      // 闪避（降低音量播提示音）期间不动实际音量，恢复时按 _volumeBeforeDuck 还原
      if (_ducking) return;
      final gain = _effectiveGainPct;
      final vol = volumeValueForGain(gain);
      await _player.setVolume(vol);
      _volumeValue = vol;
      // 音质诊断线索：滑杆值 → 线性生效增益 → mpv volume 属性值
      // （只在跨过 5% 档位时记，拖动连续滑动不会刷屏）
      final cur = (gain * 100).round();
      if ((cur - _lastLoggedGain).abs() >= 5) {
        _lastLoggedGain = cur;
        // 读回 mpv 真实接受的 volume（绕过 media_kit 的陈旧 state.volume）
        final actual = await _readMpvVolumeValue();
        LogCollector.instance.i(
          'Player',
          '增益 ${(_volumePct * 100).round()}% → 线性 $cur%'
              '${_loudnessComp ? "；含响度补偿 ×1.4125" : "；响度补偿关"}'
              ' → mpv volume ${vol.toStringAsFixed(2)}'
              '（实际 ${actual.toStringAsFixed(2)}）',
        );
      }
    } catch (e) {
      debugPrint('[BookPlayer] apply volume failed: $e');
    }
  }

  /// 读取 mpv 当前实际的 volume 属性值（绕过 media_kit 的陈旧 state.volume）。
  ///
  /// media_kit 的 state.volume 由属性观察回调**异步**回填
  /// （real.dart:1619-1626），setVolume 之后立刻读拿到的是上一次的旧值
  /// ——这正是旧日志里「mpv 实际 100」的假象来源。
  Future<double> _readMpvVolumeValue() async {
    try {
      final p = _player.platform;
      if (p is NativePlayer) {
        final raw = await p.getProperty('volume');
        final v = double.tryParse(raw.trim());
        if (v != null) return v;
      }
    } catch (e) {
      debugPrint('[BookPlayer] read mpv volume failed: $e');
    }
    return _volumeValue;
  }

  /// 读取 mpv 字符串属性（仅 NativePlayer；属性未就绪/不可用/失败返回 null）
  Future<String?> _mpvProp(String name) async {
    try {
      final p = _player.platform;
      if (p is NativePlayer) {
        final v = (await p.getProperty(name)).trim();
        if (v.isNotEmpty &&
            v != 'unknown' &&
            !v.contains('error getting property')) {
          return v;
        }
      }
    } catch (_) {}
    return null;
  }

  /// 起播音频链路快照（每次新开媒体/重连后首次起播记一次，进关键 buffer）：
  /// 解码输入（audio-params）→ 输出（audio-out-params / AO 驱动）→ softvol
  /// 属性。此前音质问题只能靠源码推断哪一侧出问题：实际解码采样率/声道、
  /// 输出格式、volume-max 与 volume 读回值是否一致都没有现场数据。
  Future<void> _logAudioSnapshot() async {
    if (!LogCollector.instance.enabled) return;
    try {
      // 真车实测（2027-01-02 21:40 导出）：playing 翻转瞬间读属性会拿到
      // 一整行「未知」——AO/解码器初始化在车机上比模拟器慢得多，
      // 补读一次 500ms 仍不够。改为**轮询重试**（最多 ~3s），
      // 拿到首个有效值即停；仍拿不到才记「未知」并附上尝试次数，
      // 便于区分「属性确实不可用」与「只是读早了」。
      var codec = await _mpvProp('audio-codec');
      var params = await _mpvProp('audio-params');
      var out = await _mpvProp('audio-out-params');
      var ao = await _mpvProp('current-ao');
      var attempts = 1;
      const maxAttempts = 6;
      const gap = Duration(milliseconds: 500);
      while (attempts < maxAttempts &&
          (codec == null || params == null || out == null)) {
        await Future<void>.delayed(gap);
        attempts++;
        codec ??= await _mpvProp('audio-codec');
        params ??= await _mpvProp('audio-params');
        out ??= await _mpvProp('audio-out-params');
        ao ??= await _mpvProp('current-ao');
      }
      final vol = await _mpvProp('volume');
      final vmax = await _mpvProp('volume-max');
      String norm(String? s) =>
          (s ?? '未知').replaceAll(RegExp(r'\s+'), ' ').trim();
      LogCollector.instance.i(
        'Audio',
        '音频链路快照：解码 ${norm(codec)}｜输入 ${norm(params)}'
            '｜输出 ${norm(out)}${ao != null ? "（AO $ao）" : ""}'
            '｜volume ${norm(vol)}/max ${norm(vmax)}'
            "${attempts > 1 ? '（读取重试 $attempts 次）' : ''}",
      );
    } catch (e) {
      debugPrint('[BookPlayer] audio snapshot failed: $e');
    }
  }

  /// libmpv 引擎日志 → LogCollector：过滤/去重/截断规则见纯函数
  /// [mpvLogLineForCollector]（可单测）。防刷屏另有 LogCollector 重复折叠兜底。
  void _onMpvLog(PlayerLog e) {
    if (!LogCollector.instance.enabled) return;
    final line = mpvLogLineForCollector(
      prefix: e.prefix,
      level: e.level,
      text: e.text,
    );
    if (line == null) return;
    if (line.level == 'E') {
      LogCollector.instance.e('Mpv', line.msg);
    } else {
      LogCollector.instance.w('Mpv', line.msg);
    }
  }

  /// 限幅器从持续压顶变偶发兜底，消除高增益下的发闷感（音质修正）。
  /// 当前生效总增益 = 滑杆增益（>100% 走渐进曲线）× 响度补偿（+3dB）。
  ///
  /// 响度补偿走 mpv 的 volume 属性（softvol，在音频链内生效）——
  /// 不再用 af 滤镜链：实测内置 libmpv（mpv 0.35.1-dirty）下
  /// `lavfi=graph="volume=1.4125"` 在打开媒体时整链初始化失败
  /// （Audio filter initialized failed! → 播放静默死掉，v1.4.69 回归），
  /// plain `volume=...` 又被 af 滤镜表拒绝（Option af: volume doesn't exist）。
  /// volume 属性是 App 音量滑块已在用的成熟路径，折叠进来零风险。
  /// 纯函数版总增益（测试可直达）：滑杆增益 × 响度补偿。
  static double effectiveGainOf(double volumePct, bool loudnessComp) {
    var g = volumePct <= 1.0 ? volumePct : 1.0 + (volumePct - 1.0) * 0.55;
    if (loudnessComp) g *= kLoudnessGainLinear;
    return g;
  }

  double get _effectiveGainPct => effectiveGainOf(_volumePct, _loudnessComp);

  int _lastLoggedGain = -100; // 增益日志去重（≥5% 档位差才记）

  /// 放开 mpv 音量上限（只做一次）
  /// 上限口径 = **最大可能下发的 volume 属性值**（不是线性增益）。
  ///
  /// mpv 的 volume 属性范围是 M_RANGE(-1, 1000)（options/options.c:636），
  /// volume-max 默认 130（options/options.c:972）。滑杆满格 200% + 响度
  /// 补偿时目标增益 2.18875 → 需要 volume 值 129.85，取整 130。
  /// 补偿开关切换后上限也要跟着变（只在值变化时重设）。
  Future<void> _ensureVolumeMax() async {
    final want = volumeValueForGain(
          effectiveGainOf(maxVolumePct, _loudnessComp),
        ).ceil();
    if (_volumeMaxRaised && _volumeMaxValue == want) return;
    try {
      final p = _player.platform;
      if (p is NativePlayer) {
        await p.setProperty('volume-max', '$want');
        _volumeMaxRaised = true;
        _volumeMaxValue = want;
      }
    } catch (e) {
      debugPrint('[BookPlayer] set volume-max failed: $e');
    }
  }

  /// 门闩标记文件路径（filesDir 下，与原生 ScreenEventReceiver 同一个文件）
  Future<File?> _gateMarker() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/$_gateMarkerName');
    } catch (_) {
      return null;
    }
  }

  /// 二道防线：读磁盘 marker（原生 ScreenEventReceiver 在 SCREEN_OFF/BOOT 时写 locked）。
  ///
  /// 场景：熄火瞬间 ROM 投递的 PLAY 早于 Dart 收到 SCREEN_OFF——内存门闩
  /// 还开着，但原生层（静态 receiver，优先级最高）已把 locked 落盘。
  /// 内存开 ∧ 磁盘锁 → 拒绝。读取失败不拦（回落到内存门闩判定）。
  Future<bool> _diskGateLocked() async {
    try {
      final f = await _gateMarker();
      if (f == null || !await f.exists()) return false;
      return (await f.readAsString()).trim() == 'locked';
    } catch (_) {
      return false;
    }
  }

  /// 持久化播放门闩（熄屏/开机/用户操作时写）。
  /// SharedPreferences + 标记文件双写：标记文件是原生 ScreenEventReceiver
  /// 与 Dart 的共享信令，绕开 shared_preferences 文件名/键名的版本差异。
  Future<void> _persistPlayAllowed() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kPlayAllowed, _playAllowed);
      LogCollector.instance.i(
        'Gate',
        'persist playAllowed=$_playAllowed（prefs）',
      );
    } catch (e) {
      LogCollector.instance.w('Gate', 'persist prefs 失败: $e');
    }
    try {
      final f = await _gateMarker();
      await f?.writeAsString(_playAllowed ? 'open' : 'locked');
      LogCollector.instance.i(
        'Gate',
        'persist playAllowed=$_playAllowed（marker）',
      );
    } catch (e) {
      LogCollector.instance.w('Gate', 'persist marker 失败: $e');
    }
  }

  /// 启动时初始化播放门闩：**冷启动一律锁定**。
  ///
  /// 长安 Android 9 车机熄火时 SCREEN_OFF 广播与进程冻结存在竞态，
  /// 盘上的 play_allowed=true 可能是熄火前的残留（锁写没来得及落盘）。
  /// 因此不再跨进程信任盘上的 open 状态——每次进程创建都从「禁止自动播放」
  /// 开始，只有用户真实操作界面（触屏/按键 → markUserActive）才开门。
  /// 代价：进程被系统后台杀死后，方向盘播放键需重新打开 App；
  /// 方向 fail-safe：宁可让用户多点一下，绝不无操作自动响。
  /// （依据 Android for Cars 车载媒体规范：初始状态必须为 STOPPED/PAUSED）
  Future<void> _loadPlayAllowed() async {
    _playAllowed = false;
    // 诊断：熄火时原生锁是否落盘（marker 读取不影响判定，仅观测）
    try {
      final f = await _gateMarker();
      if (f != null && await f.exists()) {
        final marker = (await f.readAsString()).trim();
        LogCollector.instance.i('Gate', '冷启动锁门；盘上 marker=$marker（仅诊断）');
      } else {
        LogCollector.instance.i('Gate', '冷启动锁门；盘上无 marker');
      }
    } catch (_) {}
    // 诊断：列出 shared_prefs 目录，核对 prefs 文件名（一次性排查信息）
    try {
      final dir = await getApplicationSupportDirectory();
      final prefsDir = Directory('${dir.parent.path}/shared_prefs');
      if (await prefsDir.exists()) {
        final names = <String>[];
        await for (final e in prefsDir.list()) {
          names.add(e.uri.pathSegments.last);
        }
        LogCollector.instance.i('Gate', 'shared_prefs: ${names.join(', ')}');
      } else {
        LogCollector.instance.i('Gate', 'shared_prefs 目录不存在');
      }
    } catch (_) {}
    LogCollector.instance.i(
      'Gate',
      'load 完成 playAllowed=$_playAllowed（冷启动强制锁）',
    );
    debugPrint('[BookPlayer] load playAllowed=$_playAllowed');
    if (!_gateReady.isCompleted) _gateReady.complete();
  }

  /// 音频焦点模式：读取持久化设置；两种模式都注册来电监听
  /// （来电暂停/挂断恢复对音乐模式同样生效，TelephonyManager 比焦点事件可靠）
  Future<void> _loadFocusMode() async {
    try {
      final sp = await SharedPreferences.getInstance();
      _focusMode = sp.getString('audio_focus_mode') ?? 'music';
    } catch (_) {}
    LogCollector.instance.i('Gate', '音频焦点模式=$_focusMode');
    unawaited(AudioFocus.instance.registerPhoneListener());
  }

  /// 切换音频焦点模式（系统设置调用）：
  /// listen 模式需 READ_PHONE_STATE 权限用于来电区分，由设置页先申请
  Future<void> setFocusMode(String mode) async {
    if (mode != 'music' && mode != 'listen') return;
    final changed = _focusMode != mode;
    _focusMode = mode;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString('audio_focus_mode', mode);
    } catch (_) {}
    LogCollector.instance.i(
      'Gate',
      '音频焦点模式切换 → $mode${changed ? "" : "（无变化）"}',
    );
    // 来电监听两模式都要；探测轮询（导航/助手压低、听书暂停续播）由
    // 播放状态监听统一开关，切模式不再关闭——音乐模式同样依赖探测
    unawaited(AudioFocus.instance.registerPhoneListener());
    if (_player.state.playing || _pausedByInterruption) {
      unawaited(AudioFocus.instance.setMusicWatch(true));
    }
  }

  /// 缓冲翻转的真实水位：mpv demuxer-cache-duration = 解复用缓存内可播秒数。
  /// buffering=true 时通常≈0（缓存耗尽触发）；恢复时是回填后的实际余量。
  /// 读不到（AO 未就绪/非 NativePlayer/关闭抓取）时记「未知」。
  Future<void> _logBufferingEvent(bool buffering) async {
    if (!LogCollector.instance.enabled) return;
    var secs = '未知';
    // 真车实测：缓冲翻转瞬间 demuxer-cache-duration 常读不到（缓存尚未建立
    // 或刚好耗尽），单次读不到就记「未知」会让卡顿归因失效。短重试几次。
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final raw = await _mpvProp('demuxer-cache-duration');
        final v = raw == null ? null : double.tryParse(raw);
        if (v != null) {
          secs = '${v.toStringAsFixed(1)}s';
          break;
        }
      } catch (_) {}
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    LogCollector.instance.i(
      'Cache',
      buffering ? '缓冲开始（缓存余量 $secs）' : '缓冲恢复（缓存余量 $secs）',
    );
  }

  /// 设置 mpv 缓存参数（open 前调用；NativePlayer.setProperty 动态可调）
  /// 初始即 60 秒缓冲抗 CDN 波动，稳定播放 1 分钟后降低 underrun 灵敏度
  Future<void> _applyMpvCache({bool level1 = false}) async {
    try {
      final p = _player.platform;
      if (p is! NativePlayer) return;
      // CDN 会定期掐断 TCP 流（日志实证 ~3 分钟一次 AVERROR_EOF）：
      // 让 FFmpeg http 协议层透明重连，按当前偏移 Range 续读（沿用
      // UA/Referer 头），落在 60s demuxer 缓存内听感无感；重连失败才
      // 上抛错误走 _reconnect 兜底。
      //
      // 必须同时给 reconnect_at_eof=1：FFmpeg libavformat/http.c:2038-2065
      // 的判定是
      //   if (!(reconnect && is_premature) && !(reconnect_at_eof && EOF))
      // —— reconnect=1 只覆盖「非 EOF 的断连」，而 CDN 掐流走的正是 EOF
      // （日志 ffurl_read returned 0xdfb9b0bb = AVERROR_EOF），单靠
      // reconnect=1 不会触发透明续读，仍会每 ~3 分钟上抛一次重连。
      // 真文件尾的兜底靠 reconnect_delay_max=3（退避上限）+ 现有 _reconnect
      // 兜底链，不用无界参数。
      await p.setProperty('stream-lavf-o', kStreamLavfOptions);
      if (level1) {
        // 稳定后：60 秒缓冲 + underrun 降回 1MB（网络已验证稳定）
        await p.setProperty('demuxer-max-secs', '60');
        await p.setProperty('demuxer-max-bytes', '134217728'); // 128MB
        await p.setProperty('cache-underrun', '1048576'); // 1MB 触发暂停
      } else {
        // 初始：60 秒缓冲 + 4MB 提前触发回填，抗 CDN 限速波动
        await p.setProperty('cache-secs', '60');
        await p.setProperty('demuxer-max-secs', '60');
        await p.setProperty('demuxer-max-bytes', '134217728'); // 128MB
        await p.setProperty('cache-pause', 'yes');
        await p.setProperty('cache-underrun', '4194304'); // 4MB 触发暂停
        await p.setProperty('cache-buffering', 'yes');
      }
    } catch (e) {
      debugPrint('[BookPlayer] mpv cache props failed: $e');
      LogCollector.instance.w('Cache', '缓存参数设置失败: $e');
    }
  }

  /// 动态缓存定时器：每 10 秒检查一次，无 buffering 则稳定时间 +10s
  void _startCacheRamp() {
    _cacheRampTimer?.cancel();
    _stableSecs = 0;
    _cacheRampTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_player.state.playing) return;
      if (_bufferedInLastTick) {
        _stableSecs = 0; // 网络抖动，重置稳定计数
      } else {
        _stableSecs += 10;
      }
      _bufferedInLastTick = false;
      // 30 秒初始 → 稳定 60 秒后升到 60 秒
      if (_stableSecs == 60) {
        debugPrint('[BookPlayer] 稳定播放 60s，mpv 缓存维持 60s，underrun 降回 1MB');
        LogCollector.instance.i(
          'Cache',
          '稳定播放 60s：缓存参数降档（cache-underrun 4MB → 1MB）',
        );
        unawaited(_applyMpvCache(level1: true));
      }
    });
  }

  /// 播完本集自动暂停开关
  void setStopAtChapterEnd(bool v) {
    _stopAtChapterEnd = v;
    notifyListeners();
  }

  Chapter? get currentChapter =>
      _chapters.isNotEmpty && _index < _chapters.length
      ? _chapters[_index]
      : null;

  bool get hasNext => _index < _chapters.length - 1;
  bool get hasPrev => _index > 0;

  /// 绑定系统媒体会话（main() 里 AudioService.init 后调用）
  void attachHandler(BaseAudioHandler h) {
    _audioHandler = h;
  }

  /// 初始化（main() 里调用过一次）
  void setup() {
    if (_ready) return;
    _ready = true;
    unawaited(_loadPlayAllowed());
    unawaited(_loadFocusMode());
    unawaited(loadRate());
    unawaited(loadVolume());
    unawaited(loadLoudnessComp());
    unawaited(_applyMpvCache());
    _startCacheRamp();
    _player.stream.completed.listen((_) async {
      // media_kit 在 open() 换源时可能抛出一次伪 completed，
      // 用「加载中」与「位置未到结尾」两道判断过滤，避免乱跳章节
      if (_loading || !_loaded) return;
      final dur = currentDuration;
      // 断流错误瞬间 mpv 可能把 duration/position 清零后再抛 completed：
      // 拿不到时长就无法区分真结尾，一律视为伪事件忽略，
      // 否则会误标完成、跳下一章开头。
      if (dur <= Duration.zero) return;
      if (dur > Duration.zero &&
          currentPosition < dur - const Duration(seconds: 3)) {
        return;
      }
      flushProgress();
      _markCurrentDone();
      if (_stopAtChapterEnd) {
        // 播完本集自动暂停：不再连播下一章
        _error = null;
        await _rewindTail();
        await pause();
        // 回退片尾是为了「再按播放能重听结尾」，但进度要记到下一章，
        // 否则「继续收听」会把已经打完 ✓ 的这一章又翻出来重播
        _advanceSavedProgress();
        debugPrint('[BookPlayer] 本集播放结束，按设置自动暂停');
        notifyListeners();
        return;
      }
      if (hasNext) {
        await next();
      } else {
        _error = null;
        await _rewindTail();
        await pause();
        notifyListeners();
      }
    });
    _player.stream.error.listen((e) async {
      debugPrint('[BookPlayer] player error: $e');
      // 播放器错误全量落日志（E 级进关键 buffer，崩溃/断流诊断主线索）
      LogCollector.instance.e('Player', '播放器错误: $e');
      // 重连进行中再次报错是重连链路的正常噪声，直接忽略，避免覆盖成功状态
      if (_reconnecting) return;
      _loading = false;
      // 长音频断流：先尝试自动重连，重连失败才报错
      if (_loaded) {
        LogCollector.instance.w('Player', '播放器错误 → 尝试自动重连');
        final ok = await _reconnect();
        if (ok) return;
        LogCollector.instance.e('Player', '自动重连失败，停止恢复');
      }
      _error = '播放失败，请稍后重试';
      notifyListeners();
    });
    // libmpv 引擎日志（warn/error 级）：断流 EOF、解码/音频链告警的底层原文。
    // 旧链路里这些只到 adb logcat，真车无 adb 时断流根因不可见。
    _player.stream.log.listen(_onMpvLog);
    _player.stream.position.listen((p) {
      // 重连窗口内 open() 把位置归零：这期间不向 App UI/落库推送 0，
      // 否则进度条闪 00:00 再跳回（「跳到开头」错觉），还可能污染断点续播。
      if (_reconnecting) return;
      positionTick.value = p;
      _tickSave();
      _pushState();
      _tallyPlayTime();
      _markDoneIfReached(p);
    });
    _player.stream.playing.listen((final playing) {
      final ts = DateTime.now().toIso8601String();
      debugPrint('[BookPlayer] playing=$playing @ $ts');
      // 播放状态流转全量落日志（卡顿/暂停排查主线索）：
      // 标注挂起原因，区分用户操作 / 打断 / 来电 / 助手 / 熄火
      LogCollector.instance.i(
        'Player',
        '播放状态 → ${playing ? "播放" : "暂停"}'
            '（${_pausedByInterruption
                ? "打断挂起"
                : _pausedByCall
                ? "来电挂起"
                : _pausedByAssistant
                ? "助手挂起"
                : _playAllowed
                ? "常规"
                : "门闩未解锁"}）',
      );
      // 每次新开媒体/重连后首次起播：记录真实音频链路（解码→输出→音量属性）
      if (playing && !_audioSnapshotDone) {
        _audioSnapshotDone = true;
        unawaited(_logAudioSnapshot());
      }
      _lastPos = currentPosition;
      _lastPosAt = DateTime.now();
      _pushState(force: true);
      notifyListeners();
      // 原生探测轮询（导航播报/助手 TTS/音乐流/mic）：两种模式都需要——
      // 听书模式用于助手暂停/续播，音乐模式用于导航与助手压低音量、
      // musicActive 兜底；被打断挂起期间保持轮询，用户手动暂停/熄火才关闭
      unawaited(
        AudioFocus.instance.setMusicWatch(playing || _pausedByInterruption ||
            _pausedByAssistant || _pausedByCall),
      );
    });
    _player.stream.buffering.listen((final buffering) {
      debugPrint(
        '[BookPlayer] buffering=$buffering playing=${_player.state.playing}',
      );
      // 缓冲流转落日志（卡顿归因：缓冲 vs 焦点 vs 停滞），带真实缓存余量；
      // 只记状态翻转不记持续，CDN 抖动期不会刷屏。旧实现读 state.buffer
      // 实测恒 0s（media_kit 未回填），改为异步读 mpv demuxer-cache-duration。
      unawaited(_logBufferingEvent(buffering));
      if (buffering) _bufferedInLastTick = true;
      // 重连期间不推系统媒体会话（position 已被 open() 归零）
      if (!_reconnecting) _pushState();
      notifyListeners();
    });
    _player.stream.duration.listen((_) {
      _pushState(force: true);
      notifyListeners();
    });

    // 断流看门狗：播放中且长时间（>40s）无进度推进时自动重连
    Timer.periodic(const Duration(seconds: 5), (_) {
      if (_reconnecting || !_loaded) return;
      if (!_player.state.playing) {
        _lastPosAt = DateTime.now();
        return;
      }
      // 缓冲时位置不推进是正常现象，不要触发重连
      if (_player.state.buffering) return;
      final pos = currentPosition;
      if (pos != _lastPos) {
        _lastPos = pos;
        _lastPosAt = DateTime.now();
        _stallLogged = false;
        return;
      }
      // 中段卡顿取证：非缓冲下进度停滞 5s（0.5~1s 级微卡顿属焦点/duck
      // 周期，走 Focus 日志），每个停滞期只记一次 W 级进关键 buffer
      if (!_stallLogged) {
        _stallLogged = true;
        LogCollector.instance.w('Player', '进度停滞 ≥5s（非缓冲，未达重连阈值）');
      }
      if (DateTime.now().difference(_lastPosAt) > const Duration(seconds: 40)) {
        debugPrint('[BookPlayer] 播放停滞超 40s（非缓冲），触发自动重连');
        LogCollector.instance.w('Player', '播放停滞超 40s → 自动重连');
        unawaited(_reconnect());
      }
    });

    // 系统媒体会话状态校正：App 内实际播放状态与已推送给系统的不一致时补推一次。
    // media_kit 的 playing 状态是异步落地的，来电/锁屏/通知栏操作等竞态下
    // 偶尔会出现系统显示与 App 不一致，这里做兜底自愈。
    Timer.periodic(const Duration(seconds: 2), (_) {
      final h = _audioHandler;
      if (h == null) return;
      final actual = _player.state.playing;
      final remote = h.playbackState.value;
      if (remote.playing == actual) return;
      debugPrint('[BookPlayer] 校正系统播放状态 ${remote.playing} -> $actual');
      _pushState(force: true);
    });

    // 音频焦点：TRANSIENT 先 duck 延迟 pause（时间窗口区分导航 vs 来电），
    // CAN_DUCK 直接 duck 继续，LOSS 立即 pause。
    //   TRANSIENT（车机导航 App 大多违规用这个类型）→ duck 到 30% + 3s 窗口
    //     导航播报 1-3s 内必然 GAIN → 只恢复音量，不暂停
    //     来电/语音助手 5s+ 还没 GAIN → 真正 pause，结束后 resume
    //   CAN_DUCK（系统提示音/部分合规导航）→ duck 到 30% 继续播放
    //   LOSS（其他播放器永久抢占）→ 立即 pause
    AudioFocus.instance
      ..onFocusInterrupted = _onFocusInterrupted
      ..onFocusDucked = () {
        LogCollector.instance.i('Player', '焦点 duck：压低音量 30% 继续播放');
        unawaited(_duckVolume());
      }
      ..onFocusLost = () {
        LogCollector.instance.w('Player', '焦点永久抢占 → pause');
        debugPrint('[BookPlayer] 音频焦点被永久抢占，暂停');
        _transientPauseTimer?.cancel();
        _assistantResumeTimer?.cancel();
        _assistantFailsafeTimer?.cancel();
        _pausedByInterruption = false;
        _pausedByCall = false;
        _pausedByAssistant = false;
        unawaited(pause());
      }
      ..onFocusGained = () {
        LogCollector.instance.i('Player', '焦点 gained：尝试恢复');
        unawaited(_restoreAfterFocusGain());
      }
      ..onCallStarted = () {
        // 两种模式：来电立即暂停（TelephonyManager 比焦点事件可靠——
        // 12-10 日志实锤长安车机焦点派发不完整，TRANSIENT 窗口可能等不到）
        LogCollector.instance.w('Player', '来电 → 立即 pause（$_focusMode 模式）');
        _transientPauseTimer?.cancel();
        _assistantResumeTimer?.cancel();
        _assistantFailsafeTimer?.cancel();
        _pausedByCall = true;
        unawaited(() async {
          await _restoreVolumeIfDucked();
          await _pauseForInterruption();
        }());
      }
      ..onCallEnded = () {
        // 两种模式：来电结束 → 恢复播放（GAIN 事件兜底）
        // 先无条件清 _pausedByCall：通话发生在用户暂停期间时，旧逻辑
        // 的双条件守卫会让该标记永久残留 → 之后 resume() 全部被拒（挂死）
        if (!_pausedByCall) return;
        _pausedByCall = false;
        if (!_pausedByInterruption) return; // 打断前用户已自行暂停 → 不自动恢复
        LogCollector.instance.i('Player', '来电结束 → 恢复播放（$_focusMode 模式）');
        unawaited(_resumeFromInterruption());
      }
      ..onMusicInactive = _onMusicStreamLost
      ..onMusicActive = _onMusicStreamBack
      ..onMicActive = _onMicBusy
      ..onMicIdle = _onMicIdle
      ..onAssistantActive = _onAssistantSpeaking
      ..onAssistantIdle = _onAssistantDone
      ..onNavigationActive = _onNavigationStart
      ..onNavigationIdle = _onNavigationEnd
      ..start();

    // 熄屏（车机熄火休眠）：暂停并禁止后台自动续播，等用户重新打开应用
    DeviceService.instance.bindScreenEvents(
      onScreenOff: () {
        LogCollector.instance.i('Player', 'SCREEN_OFF → handleScreenOff');
        unawaited(handleScreenOff());
      },
      onScreenOn: () {
        LogCollector.instance.i('Player', 'SCREEN_ON → handleAppResumed');
        handleAppResumed();
      },
    );
  }

  /// 用户操作过界面（触屏按下 / 按键）：允许播放。
  /// 已开门直接返回：全局 Listener 每次触屏都走到这里，去重避免
  /// 每次触摸都双写 prefs+marker（真车实测 100s 内 160 条 persist，
  /// 磨损存储并刷爆日志关键 buffer，挤掉熄火决策链取证）。
  void markUserActive() {
    if (_playAllowed) return;
    _playAllowed = true;
    unawaited(_persistPlayAllowed());
  }

  /// 回到前台/亮屏：检查中间是否经历过深度休眠（熄火停车）
  void handleAppResumed() {
    unawaited(_checkSleepGap());
  }

  /// 用「墙钟增量 − 开机计时增量」检测深度休眠；检测到就暂停并禁止自动播放
  Future<void> _checkSleepGap() async {
    if (_checkingSleep) return;
    _checkingSleep = true;
    try {
      final wall = DateTime.now();
      final wallDelta = wall.difference(_lastWallAt).inMilliseconds;
      _lastWallAt = wall;
      final elapsed = await DeviceService.instance.elapsedRealtime();
      if (elapsed <= 0) return;
      if (_lastElapsedMs <= 0) {
        _lastElapsedMs = elapsed;
        return;
      }
      final awakeDelta = elapsed - _lastElapsedMs;
      _lastElapsedMs = elapsed;
      final sleptMs = wallDelta - awakeDelta;
      if (sleptMs > _sleepGap.inMilliseconds) {
        // 无论当前是否在播放：长安类车机断电挂起会「冻结」正在播放的流，
        // 唤醒（解锁/上电）时音频 HAL 直接续播——正是「解锁自动响」的通道。
        // 检测到休眠间隙一律锁门+暂停；NTP/NITZ 对时误判的代价只是
        // 「需要用户再点一下」，方向 fail-safe。
        debugPrint('[BookPlayer] 检测到深度休眠 ${sleptMs ~/ 1000}s，禁止自动播放');
        await handleScreenOff();
      }
    } finally {
      _checkingSleep = false;
    }
  }

  /// 熄屏（车机熄火/休眠）：保存进度、暂停、锁播放门闩（持久化到盘）
  Future<void> handleScreenOff() async {
    LogCollector.instance.i(
      'Player',
      'handleScreenOff()：熄屏/熄火，设 _playAllowed=false',
    );
    // 熄火即退出场景：进程可能随 Activity 销毁被杀，日志立即静默自动保存（best-effort）
    unawaited(LogCollector.instance.autoSave());
    _playAllowed = false;
    // 熄火后不允许自动恢复：清掉全部挂起残留（此前只清 _pausedByInterruption，
    // 助手挂起 _pausedByAssistant 残留 → 亮屏后点击播放被守卫拒绝且无法自愈）
    _clearInterruptionSuspension();
    await _persistPlayAllowed();
    if (_player.state.playing) {
      await pause();
    } else {
      flushProgress();
    }
    _cacheRampTimer?.cancel();
  }

  /// 断流自动重连：用当前章节的备用音轨地址重开并 seek 回原位置。
  /// 返回是否恢复成功。
  Future<bool> _reconnect({int? keepMs}) async {
    if (_reconnecting) return false;
    // 门闩：熄火休眠后（用户未再操作）网络错误可能触发自动重连，
    // 重连成功会 seek 回原位并自动播放——必须在这里拦住，
    // 否则「上车没碰屏幕自己就响」会从这条通道绕过播放门闩。
    if (!_playAllowed) {
      LogCollector.instance.i('Reconnect', '放弃：_playAllowed=false（应用未解锁）');
      debugPrint('[BookPlayer] 应用未解锁，放弃断流自动重连');
      return false;
    }
    if (await _diskGateLocked()) {
      LogCollector.instance.w('Reconnect', '放弃：磁盘 marker=locked（原生已锁熄火）');
      return false;
    }
    _reconnecting = true;
    // 记录会话代号：期间若用户按了停止，这里要放弃，不能把声音又放出来
    final mySession = _session;
    final resumeMs = keepMs ?? currentPosition.inMilliseconds;
    // 重连期间对外（系统媒体会话/通知栏）保持该位置，避免归零闪烁
    _reconnectKeepPosMs = resumeMs;
    try {
      final chapter = currentChapter;
      if (chapter == null) return false;
      // 音源视为已失效：重建失败时 resume() 会据此重新载入
      _playbackUrl = null;
      _loading = true;
      notifyListeners();

      // 已缓存的章节直接重开本地文件，无需重新取流
      final local = await _cachedPathOf(_book?.bvid, chapter.cid);
      if (local != null) {
        try {
          _audioSnapshotDone = false;
          await _player.open(Media(local));
          if (mySession != _session) {
            await _player.stop();
            return false;
          }
          if (_rate != 1.0) await _player.setRate(_rate);
          await _seekToResume(resumeMs);
          _isOffline = true;
          _mediaReady = true;
          _error = null;
          _loading = false;
          _lastPos = currentPosition;
          _lastPosAt = DateTime.now();
          unawaited(AudioFocus.instance.request(mode: _focusMode));
          _pushState(force: true);
          notifyListeners();
          LogCollector.instance.i('Reconnect', '成功（本地缓存重开）@${resumeMs}ms');
          return true;
        } catch (e) {
          debugPrint('[BookPlayer] 本地重开失败: $e');
          await _cache.dropIfBroken(_book?.bvid ?? '', chapter.cid);
        }
      }

      // 换一个候选地址重试（清掉旧地址缓存，强制重新取流）
      _urlCache.remove(chapter.cid);
      final candidates = await _fetchStreamCandidates(chapter.cid);
      if (candidates.isEmpty) return false;

      var opened = false;
      for (final url in candidates) {
        try {
          _audioSnapshotDone = false;
          await _player.open(
            Media(url, httpHeaders: _streamHeaders()),
            play: false,
          );
          if (mySession != _session) {
            debugPrint('[BookPlayer] 重连期间已被停止，放弃');
            await _player.stop();
            return false;
          }
          // open 之后倍速可能被复位，显式恢复
          if (_rate != 1.0) await _player.setRate(_rate);
          await _seekToResume(resumeMs);
          opened = true;
          _playbackUrl = url;
          break;
        } catch (e) {
          debugPrint('[BookPlayer] 重连候选失败: $e');
          await _player.stop();
        }
      }
      if (!opened) return false;

      _error = null;
      _loading = false;
      _mediaReady = true;
      _lastPos = currentPosition;
      _lastPosAt = DateTime.now();
      unawaited(AudioFocus.instance.request(mode: _focusMode));
      _pushState(force: true);
      notifyListeners();
      LogCollector.instance.i('Reconnect', '成功 @${resumeMs}ms');
      debugPrint('[BookPlayer] 自动重连成功 @${resumeMs}ms');
      return true;
    } catch (e) {
      LogCollector.instance.e('Reconnect', '失败: $e');
      debugPrint('[BookPlayer] 重连失败: $e');
      return false;
    } finally {
      _reconnecting = false;
      _loading = false;
    }
  }

  /// 把已保存的进度指向下一章开头（本章已听完时调用）
  void _advanceSavedProgress() {
    final book = _book;
    if (book == null || !hasNext) return;
    if (!_shelf.isOnShelf(book.bvid)) return;
    final nextIndex = _index + 1;
    if (nextIndex < 0 || nextIndex >= _chapters.length) return;
    final nextChapter = _chapters[nextIndex];
    unawaited(
      _shelf.updateProgress(
        book.bvid,
        cid: nextChapter.cid,
        chapterIndex: nextIndex,
        positionMs: 0,
        chapterDurationMs: nextChapter.duration * 1000,
      ),
    );
  }

  /// 播到片尾后回退一小段：否则流已处于 EOF，再按播放会毫无反应
  Future<void> _rewindTail({int seconds = 15}) async {
    try {
      final pos = currentPosition;
      if (pos <= Duration.zero) return;
      final back = pos - Duration(seconds: seconds);
      await _player.seek(back < Duration.zero ? Duration.zero : back);
      // 这里刻意不落库：回退位置只是为了「再按播放能重听结尾」，
      // 不是用户真实的收听进度，落库会把它当成续播点。
      positionTick.value = currentPosition;
    } catch (e) {
      debugPrint('[BookPlayer] 回退片尾失败: $e');
    }
  }

  /// 系统打断（来电等）导致的暂停：不放弃焦点，等待 GAIN 后自动续播
  Future<void> _pauseForInterruption() async {
    if (!_player.state.playing) return;
    _pausedByInterruption = true;
    // 暂停期间探测压低已无意义，先还原，避免恢复播放时音量错误
    await _resetProbeDuck();
    await _player.pause();
    _pushState(force: true);
    flushProgress();
  }

  /// 短暂提示音（CAN_DUCK）：压低音量到 ×0.3，结束后由 onFocusGained 还原
  ///
  /// 压低在**线性增益**域做（×0.3），再经 volumeValueForGain() 反解成
  /// mpv volume 属性值——因为 mpv 的 volume 是三次方曲线，直接把属性值
  /// 乘 0.3 实际只降到 0.3³ = 2.7%（几乎静音）。
  Future<void> _duckVolume() async {
    if (_ducking || !_player.state.playing) return;
    if (_probeDuckCount > 0) return; // 探测压低已生效，还原路径由探测侧走
    final v = _volumeValue;
    final gain = gainFromVolumeValue(v);
    if (gain <= _duckGainFloor) return;
    _ducking = true;
    _volumeBeforeDuck = v;
    final ducked = volumeValueForGain(gain * kDuckGainFactor);
    await _player.setVolume(ducked);
    _volumeValue = ducked;
    // 与探测压低/还原同一滑杆百分比口径，记录实际压到多少（旧日志只有「30%」）
    LogCollector.instance.i(
      'Player',
      '焦点 duck 生效：滑杆音量 ${_sliderPctOf(v)}% → ${_sliderPctOf(ducked)}%',
    );
  }

  /// 探测压低（usage 探测，焦点事件失明时的独立通道）：
  /// 导航播报（两模式）/ 助手 TTS（音乐模式）→ 压到 ×0.3 但不中断播放。
  /// 已被焦点 duck（音量已低）则不再压，还原由焦点侧负责。
  ///
  /// 日志口径：统一用**滑杆百分比**（与 _applyVolume 的「增益 x% → 生效 y%」）
  /// 一致；此前这里直接打印 `_player.state.volume`（mpv 的 0~100+ 倍率
  /// 语义）再 ×100，与同一条日志里的滑杆百分比混用两套单位，极易误读。
  Future<void> _probeDuckStart() async {
    _probeDuckCount++;
    if (_probeDuckCount > 1) return;
    if (_ducking) return;
    final v = _volumeValue;
    final gain = gainFromVolumeValue(v);
    if (gain <= _duckGainFloor) return;
    _probeVolumeBefore = v;
    final ducked = volumeValueForGain(gain * kDuckGainFactor);
    await _player.setVolume(ducked);
    _volumeValue = ducked;
    LogCollector.instance.i(
      'Player',
      '探测压低：滑杆音量 ${_sliderPctOf(v)}% → ${_sliderPctOf(ducked)}%',
    );
  }

  /// 探测还原：全部活跃源结束后把音量还原到压低前的值（幂等）
  Future<void> _probeDuckEnd() async {
    if (_probeDuckCount > 0) _probeDuckCount--;
    if (_probeDuckCount > 0) return;
    if (_ducking) return;
    final v = _probeVolumeBefore;
    _probeVolumeBefore = 0.0;
    if (v > 0) {
      await _player.setVolume(v);
      _volumeValue = v;
      LogCollector.instance.i(
        'Player',
        '探测还原：滑杆音量 → ${_sliderPctOf(v)}%',
      );
    }
  }

  /// 线性增益（含响度补偿）→ 滑杆百分比（纯函数，测试可直达）。
  ///
  /// App 滑杆是 0~200% 且 >100% 走渐进曲线（effectiveGainOf），与线性
  /// 增益不是线性对应：先除掉响度补偿倍率，再反解渐进曲线；
  /// ≤100% 的区段直接线性映射。
  static double sliderPctForGain(double gain, bool loudnessComp) {
    var g = gain;
    if (loudnessComp) g /= kLoudnessGainLinear;
    if (g <= 1.0) return g * 100;
    // 反解渐进曲线：gain = 1 + (pct - 1) * 0.55
    return (1.0 + (g - 1.0) / 0.55) * 100;
  }

  /// 把 mpv volume 属性值换算回滑杆百分比（与用户看到的滑杆一致）。
  ///
  /// mpv 的 volume 属性值 → 线性增益是**三次方**（player/audio.c:168-169），
  /// 所以这里必须先开三次方根还原线性增益，不能直接除以 100。
  int _sliderPctOf(double volumeValue) {
    final gain = gainFromVolumeValue(volumeValue);
    return sliderPctForGain(gain, _loudnessComp).round();
  }

  /// 系统打断暂停时清掉探测压低：暂停期间压低无意义，
  /// 恢复播放时音量必须是用户设定值。焦点 duck（_ducking）由焦点侧自还原。
  Future<void> _resetProbeDuck() async {
    _probeDuckCount = 0;
    final v = _probeVolumeBefore;
    _probeVolumeBefore = 0.0;
    if (!_ducking && v > 0) {
      await _player.setVolume(v);
      _volumeValue = v;
    }
  }

  /// TRANSIENT 打断：先 duck 到 30% 继续播放，给 GAIN 一个短窗口。
  /// 导航播报 1-3s 内必然 GAIN（只会触发 ducking→恢复，不会 pause）；
  /// 来电/语音助手 5s+ 还没 GAIN（计时器到期才真正 pause，GAIN 后 resume）。
  void _onFocusInterrupted() {
    if (_focusMode == 'listen') {
      unawaited(_onFocusInterruptedListen());
      return;
    }
    LogCollector.instance.i(
      'Player',
      'TRANSIENT 打断：先 duck，${_transientPauseDelay.inSeconds}s 后未恢复才 pause',
    );
    debugPrint(
      '[BookPlayer] TRANSIENT 打断：先 duck，${_transientPauseDelay.inSeconds}s 后未恢复才 pause',
    );
    unawaited(_duckVolume());
    _transientPauseTimer?.cancel();
    _transientPauseTimer = Timer(_transientPauseDelay, () async {
      if (_player.state.playing) {
        LogCollector.instance.w(
          'Player',
          'TRANSIENT 打断超 ${_transientPauseDelay.inSeconds}s 未恢复（来电/语音助手），真正 pause',
        );
        debugPrint(
          '[BookPlayer] TRANSIENT 打断超 ${_transientPauseDelay.inSeconds}s 未恢复（来电/语音助手），暂停',
        );
        await _pauseForInterruption();
      }
    });
  }

  /// 听书模式 TRANSIENT 打断：先查来电状态精确分流——
  ///   来电（ringing/offhook）→ 立即暂停，挂断由 callEnded 事件恢复
  ///   非来电（语音助手唤醒）→ 立即暂停；助手释放焦点（GAIN）后再等 5s
  ///     （其不再说话约 5s 自动退出唤醒）恢复播放。
  ///   实车教训（长安车机）：助手唤醒仅 5s 左右就退出，此前「8s 超时才 pause」
  ///   的窗口永远等不到，导致唤醒交互期间完全不暂停——故改为立即 pause。
  ///   导航播报走 CAN_DUCK 分支（duck 压低音量），不经此处。
  Future<void> _onFocusInterruptedListen() async {
    _assistantResumeTimer?.cancel();
    final cs = await AudioFocus.instance.getCallState();
    if (cs != 'idle') {
      LogCollector.instance.w('Player', '听书模式：TRANSIENT + 通话中($cs) → 来电暂停');
      debugPrint('[BookPlayer] 听书模式：来电打断，暂停');
      _transientPauseTimer?.cancel();
      _assistantFailsafeTimer?.cancel();
      _pausedByCall = true;
      await _restoreVolumeIfDucked();
      await _pauseForInterruption();
      return;
    }
    LogCollector.instance.w('Player', '听书模式：非来电 TRANSIENT → 语音助手唤醒，立即暂停');
    debugPrint('[BookPlayer] 听书模式：语音助手唤醒，暂停');
    _transientPauseTimer?.cancel();
    _armAssistantFailsafe();
    _pausedByAssistant = true;
    await _restoreVolumeIfDucked();
    await _pauseForInterruption();
  }

  /// 轮询探测：音乐流中断（true→false 连续 2 次）。
  /// 长安车机语音助手唤醒不走音频焦点（日志实锤），这是唯一可靠信号。
  /// 缓冲瞬断防误判：3s 后复查仍无音乐流、且确在播放中，才按助手唤醒暂停。
  Future<void> _onMusicStreamLost() async {
    if (_focusMode != 'listen') return;
    // 有挂起的恢复计时先取消：本流又被抢占（巡航连播）时不让旧恢复落空
    _assistantResumeTimer?.cancel();
    if (!_player.state.playing) {
      LogCollector.instance.i(
        'MusicWatch',
        'musicInactive 但未在播放（用户暂停/系统暂停）→ 忽略',
      );
      return;
    }
    LogCollector.instance.w('MusicWatch', '音乐流中断，3s 后复查…');
    await Future.delayed(const Duration(seconds: 3));
    if (!_player.state.playing) return;
    if (await AudioFocus.instance.isMusicActive()) {
      LogCollector.instance.i('MusicWatch', '复查音乐流已恢复（瞬断/缓冲）→ 不暂停');
      return;
    }
    LogCollector.instance.w('Player', '听书模式：音乐流中断复查确认（语音助手/导航抢占）→ 暂停');
    debugPrint('[BookPlayer] 轮询探测到打断（焦点未通知），暂停');
    _assistantResumeTimer?.cancel();
    _armAssistantFailsafe();
    _pausedByAssistant = true;
    _suspendedByStreamGrab = true;
    await _restoreVolumeIfDucked();
    await _pauseForInterruption();
  }

  /// 原生探测：设备开麦（语音助手监听阶段）。
  /// 助手监听用户说话时不切音乐流（日志实锤），isMusicActive 对监听阶段
  /// 失明；开麦即暂停，唤醒立刻能听清指令。仅听书模式生效。
  Future<void> _onMicBusy() => _pauseForAssistant('设备开麦（助手监听）');

  /// 原生探测：助手 TTS 播放流活跃（usage=ASSISTANT）。
  /// 听书模式：主信号——mic 开麦检测在本车被常驻唤醒服务压制（恒 busy），
  /// TTS 流可靠 → 暂停，等 idle 探测恢复。
  /// 音乐模式：压低音量不中断播放，TTS 静默 10s 后还原（12-10 轮询实锤）。
  Future<void> _onAssistantSpeaking() async {
    if (_focusMode == 'listen') {
      await _pauseForAssistant('助手 TTS 播放（usage=ASSISTANT）');
      return;
    }
    if (!_player.state.playing) return;
    LogCollector.instance.i('Player', '音乐模式：助手 TTS 播放 → 压低音量，播放不中断');
    await _probeDuckStart();
  }

  /// 助手交互导致听书暂停（共用路径）：不放弃焦点，等待恢复事件续播
  Future<void> _pauseForAssistant(String reason) async {
    if (_focusMode != 'listen') return;
    // 无论是否已在播放都先取消挂起的恢复计时：防止上一会话的 2s 恢复
    // 落进新会话（助手连续说话时会在 TTS 间隙错误起播）
    _assistantResumeTimer?.cancel();
    if (!_player.state.playing) return;
    if (_pausedByCall) return;
    LogCollector.instance.w('Player', '听书模式：检测到$reason → 暂停');
    _armAssistantFailsafe();
    _pausedByAssistant = true;
    _suspendedByStreamGrab = false;
    await _restoreVolumeIfDucked();
    await _pauseForInterruption();
  }

  /// 原生探测：闭麦且防抖 8s 无新录音（助手退出监听）。
  /// 原生侧已完成 8s 防抖（覆盖助手说完话 5-8s 自动退出 + TTS 间隙），
  /// Dart 侧再给 2s 缓冲后续播；与 musicActive 的 5s 续播共用计时器，
  /// 后到的事件覆盖先到的调度，避免双重恢复。
  Future<void> _onMicIdle() => _resumeAfterAssistant('闭麦防抖 8s 完成');

  /// 原生探测：助手 TTS 静默连续 10s（原生防抖完成）
  /// 听书模式：2s 后续播；音乐模式：还原被压低的音量
  Future<void> _onAssistantDone() async {
    if (_focusMode != 'listen') {
      LogCollector.instance.i('Player', '音乐模式：助手 TTS 静默 10s → 还原音量');
      await _probeDuckEnd();
      return;
    }
    await _resumeAfterAssistant('助手 TTS 静默 10s');
  }

  /// 助手会话兜底计时：探测失效时防播放永久卡在暂停态
  void _armAssistantFailsafe() {
    _assistantFailsafeTimer?.cancel();
    _assistantFailsafeTimer = Timer(_assistantFailsafe, () {
      // 以 _pausedByAssistant 为权威标记：_pausedByInterruption 可能已被
      // 用户点击/熄屏合法清掉，只看它会让兜底失效（真车挂死根因之一）
      // 只兜底「真的因挂起而暂停过」的会话（_pausedByInterruption）：
      // 用户自行暂停 + 助手抢占的场景不自动续播（用户暂停语义优先）
      if (!_pausedByInterruption || _pausedByCall || !_playAllowed) {
        return;
      }
      LogCollector.instance.w(
        'Player',
        '助手会话超 ${_assistantFailsafe.inSeconds}s 未收到 idle 探测（兜底）→ 强制续播',
      );
      unawaited(_resumeFromInterruption());
    });
  }

  /// 助手交互结束的续播（共用路径）
  Future<void> _resumeAfterAssistant(String reason) async {
    if (_focusMode != 'listen') return;
    // 只恢复「真的因挂起而暂停过」的会话（_pausedByInterruption）。
    // 用户自行暂停后助手抢占的 _pausedByAssistant 不触发自动恢复——
    // 用户暂停语义优先。挂死已由各清理路径同步清两标记根除。
    if (!_pausedByInterruption) return;
    if (_pausedByCall) {
      LogCollector.instance.i('MusicWatch', '$reason 但来电中 → 等 callEnded');
      return;
    }
    if (!_playAllowed) return;
    LogCollector.instance.i('Player', '听书模式：助手交互结束（$reason），2s 后续播');
    _assistantResumeTimer?.cancel();
    _assistantFailsafeTimer?.cancel();
    _assistantResumeTimer = Timer(const Duration(seconds: 2), () {
      unawaited(_resumeFromInterruption());
    });
  }

  /// 轮询探测：音乐流恢复活跃（false→true）。
  /// 12-10 日志实锤：助手会话期间 isMusicActive 随系统流状态抖动交替，
  /// 该信号对「助手是否退出」毫无判别力——助手暂停期间一律忽略，
  /// 恢复只信 assistantIdle / micIdle 探测。
  Future<void> _onMusicStreamBack() async {
    if (_focusMode != 'listen') return;
    if (!_pausedByInterruption) return;
    if (_pausedByCall) {
      LogCollector.instance.i('MusicWatch', '音乐流恢复但来电中 → 等 callEnded');
      return;
    }
    if (_pausedByAssistant && !_suspendedByStreamGrab) {
      LogCollector.instance.i(
        'MusicWatch',
        '音乐流恢复但助手会话未结束（isMusicActive 抖动）→ 忽略，等 idle 探测',
      );
      return;
    }
    if (!_playAllowed) return;
    LogCollector.instance.i(
      'Player',
      '听书模式：音乐流恢复（打断结束），${_assistantExitDelay.inSeconds}s 后续播',
    );
    debugPrint('[BookPlayer] 轮询探测到打断结束，${_assistantExitDelay.inSeconds}s 后恢复');
    _assistantResumeTimer?.cancel();
    _assistantResumeTimer = Timer(_assistantExitDelay, () {
      unawaited(_resumeFromInterruption());
    });
  }

  /// 还原被闪避的音量（幂等）
  Future<void> _restoreVolumeIfDucked() async {
    if (!_ducking) return;
    _ducking = false;
    if (_volumeBeforeDuck > 0) {
      await _player.setVolume(_volumeBeforeDuck);
      _volumeValue = _volumeBeforeDuck;
      LogCollector.instance.i(
        'Player',
        '焦点 duck 还原：滑杆音量 → ${_sliderPctOf(_volumeBeforeDuck)}%',
      );
    }
  }

  /// 原生探测：导航播报流活跃（usage=NAVIGATION_GUIDANCE）→ 压低音量 30%，
  /// 播放不中断。音乐/听书两种模式都生效（与 CAN_DUCK 语义一致）。
  /// 12-10 日志实锤：长安导航播报以 MAY_DUCK 抢焦点，被 duck 方收不到
  /// 任何焦点事件，播报结束才补发 GAIN——焦点事件对播报全程失明。
  void _onNavigationStart() {
    LogCollector.instance.i('Player', '导航播报探测：压低音量，播放不中断');
    unawaited(_probeDuckStart());
  }

  /// 原生探测：导航播报静默 3s → 还原音量
  void _onNavigationEnd() {
    LogCollector.instance.i('Player', '导航播报结束（静默 3s）：还原音量');
    unawaited(_probeDuckEnd());
  }

  /// 焦点恢复：取消延迟暂停计时器，还原音量，若之前已 pause 则续播
  Future<void> _restoreAfterFocusGain() async {
    _transientPauseTimer?.cancel();
    await _restoreVolumeIfDucked();
    // 等门闩从盘读完再判定，防止熄火后焦点恢复事件早于读盘到达
    await _gateReady.future;
    if (!_playAllowed) {
      // 熄火休眠/冷启动后还没打开应用：焦点恢复也不能自己响
      LogCollector.instance.i(
        'Player',
        '焦点 gained 但 _playAllowed=false（熄火未开）→ 跳过恢复',
      );
      _pausedByInterruption = false;
      return;
    }
    // 二道防线：熄火瞬间的焦点/媒体事件早于 SCREEN_OFF 时，原生已落盘 locked
    if (await _diskGateLocked()) {
      LogCollector.instance.w(
        'Player',
        '焦点 gained 但磁盘 marker=locked（原生已锁熄火）→ 跳过恢复',
      );
      _pausedByInterruption = false;
      return;
    }
    if (!_pausedByInterruption) {
      LogCollector.instance.i(
        'Player',
        '焦点 gained 但 _pausedByInterruption=false（之前是 DUCK，没 pause 过）',
      );
      return;
    }
    // 通话检查两模式通用：通话未结束绝不恢复（等 callEnded 事件）
    final cs = await AudioFocus.instance.getCallState();
    if (_pausedByCall || cs != 'idle') {
      LogCollector.instance.i(
        'Player',
        'gained 但通话挂起中(_pausedByCall=$_pausedByCall, state=$cs) → 等 callEnded 恢复',
      );
      return;
    }
    if (_focusMode == 'listen' && _pausedByAssistant) {
      // 12-10 日志实锤：助手会话期间系统反复补发 GAIN（焦点归还误报），
      // 与助手是否退出毫无关联——gained 不再触发恢复计时器，恢复只信
      // assistantIdle / micIdle 探测（usage 轮询）；此处置 90s 兜底。
      LogCollector.instance.i(
        'Player',
        '听书模式：gained 但助手会话未结束（焦点归还误报）→ 等 idle 探测恢复',
      );
      _armAssistantFailsafe();
      return;
    }
    LogCollector.instance.i('Player', '焦点 gained + 被打断 pause 过 → resume()');
    debugPrint('[BookPlayer] 音频焦点恢复，继续播放');
    await _resumeFromInterruption();
  }

  /// 从打断中恢复播放（清掉来源标记后续播）
  Future<void> _resumeFromInterruption() async {
    LogCollector.instance.i('Player', '打断挂起恢复 → resume()');
    _pausedByInterruption = false;
    _pausedByCall = false;
    _pausedByAssistant = false;
    _suspendedByStreamGrab = false;
    await resume();
  }

  /// 累积的真实播放时长：满 1 分钟才自动加入书架（未手动加入时）
  Duration _playTally = Duration.zero;
  Book? _playTallyBook;
  bool _autoShelved = false;
  bool _notificationAsked = false;

  /// 首次播放时按需申请通知权限（Android 13+ 媒体通知需要）。
  /// 放在播放动作里而不是启动时：弹窗有明确上下文，且不阻塞进入应用。
  void _ensureNotificationPermission() {
    if (_notificationAsked || !Platform.isAndroid) return;
    _notificationAsked = true;
    unawaited(() async {
      try {
        await Permission.notification.request();
      } catch (_) {}
    }());
  }

  /// 开始听书：自动从上次进度继续。失败时回滚，保持原播放状态
  /// 返回是否成功进入播放
  Future<bool> playBook(
    Book book, {
    int resumeIndex = 0,
    int resumeMs = 0,
  }) async {
    _ensureNotificationPermission();
    List<Chapter> chapters;
    if (_book?.bvid == book.bvid && _chapters.isNotEmpty) {
      chapters = _chapters; // 同本书复用列表
    } else {
      chapters = book.chapters ?? await _api.pageList(book.bvid);
    }

    if (chapters.isEmpty) {
      _error = '这本书没有可播放的分P';
      _book = book;
      _loaded = false;
      notifyListeners();
      return false;
    }

    // 换本书时重置「播放 1 分钟自动入书架」的累计
    if (_playTallyBook?.bvid != book.bvid) {
      _playTally = Duration.zero;
      _playTallyBook = book;
      _autoShelved = false;
    }

    final idx = resumeIndex >= 0 && resumeIndex < chapters.length
        ? resumeIndex
        : 0;
    return _loadTarget(
      idx,
      resumeMs: resumeMs,
      newBook: book,
      newChapters: chapters,
    );
  }

  /// 从书架/离线入口播放一本书：在线优先，取不到就退回本地缓存
  ///
  /// 三种结局分得很清楚，UI 才能给出对的提示：
  /// - [ShelfPlayOutcome.ok]：播上了（可能是在线，也可能是本地缓存）
  /// - [ShelfPlayOutcome.bookGone]：**网络正常但接口返回空**，说明作品被删/下架
  /// - [ShelfPlayOutcome.loadFailed]：请求本身失败（多半没网）且没有离线数据
  Future<ShelfPlayOutcome> playBookWithFallback(ShelfBook sb) async {
    _ensureNotificationPermission();
    final book = sb.book;

    // ① 拿章节列表：已加载的 → 书里带的 → 在线接口
    var chapters = const <Chapter>[];
    var networkOk = false;
    try {
      if (_book?.bvid == book.bvid && _chapters.isNotEmpty) {
        chapters = _chapters;
        networkOk = true;
      } else if (book.chapters != null && book.chapters!.isNotEmpty) {
        chapters = book.chapters!;
        networkOk = true;
      } else {
        chapters = await _api.pageList(book.bvid);
        networkOk = true; // 请求成功（哪怕是空列表）
      }
    } catch (_) {
      networkOk = false; // 网络不可用 / 请求异常
    }

    // ② 在线拿到了章节：正常播放（命中缓存的集自动播本地文件）
    if (chapters.isNotEmpty) {
      final idx =
          sb.lastChapterIndex >= 0 && sb.lastChapterIndex < chapters.length
          ? sb.lastChapterIndex
          : 0;
      final ok = await _loadTarget(
        idx,
        resumeMs: sb.positionMs,
        newBook: book,
        newChapters: chapters,
      );
      if (ok) return ShelfPlayOutcome.ok;
      // 没播起来（多半是没网，且要续听的那一集没缓存）→ 退回本地已缓存的集
    }

    // ③ 看本地有没有离线数据，有就直接离线听
    final cached = _cache.chaptersOf(book.bvid);
    if (cached.isNotEmpty) {
      // 上次听的那一集优先；它文件没了就依次试其它已缓存的集
      final ordered = <Chapter>[
        ...cached.where((c) => c.cid == sb.lastCid),
        ...cached.where((c) => c.cid != sb.lastCid),
      ];
      for (final c in ordered) {
        final r = await playCachedEntry(book.bvid, c.cid, book);
        if (r == CachePlayOutcome.okOffline || r == CachePlayOutcome.okOnline) {
          return ShelfPlayOutcome.ok;
        }
        if (r == CachePlayOutcome.failed) return ShelfPlayOutcome.loadFailed;
        // fileMissing：这一集文件没了，继续试下一集
      }
      return ShelfPlayOutcome.loadFailed;
    }

    // ④ 在线没有、本地也没有：让播放页显示这本书和可读的原因
    _book = book;
    _chapters = const [];
    _loaded = false;
    _error = networkOk ? '作品已下架或无法播放' : '网络不可用，且没有离线缓存';
    notifyListeners();
    return networkOk ? ShelfPlayOutcome.bookGone : ShelfPlayOutcome.loadFailed;
  }

  /// 从书架进度继续收听
  Future<bool> resumeShelf(ShelfBook sb) async {
    return playBook(
      sb.book,
      resumeIndex: sb.lastChapterIndex,
      resumeMs: sb.positionMs,
    );
  }

  /// 切换到指定章节（index），可选偏移
  Future<void> playChapterIndex(int index, {int offsetMs = 0}) async {
    if (_chapters.isEmpty || index < 0 || index >= _chapters.length) return;
    await _loadTarget(index, resumeMs: offsetMs);
  }

  /// 加载并打开音源：成功才提交新状态，任何一步失败都滚回旧状态
  Future<bool> _loadTarget(
    int index, {
    int resumeMs = 0,
    Book? newBook,
    List<Chapter>? newChapters,

    /// 本次传入的章节列表是否是**完整目录**（在线列表＝完整；
    /// 离线时从缓存索引拼出来的只有已缓存的那几集，不能当整本书的章节数）
    bool chaptersComplete = true,
  }) async {
    final prevBook = _book;
    final prevChapters = _chapters;
    final prevIndex = _index;
    final prevLoaded = _loaded;
    final prevUrl = _playbackUrl;
    final prevAudio = _lastAudio;
    final prevOffline = _isOffline;

    if (newBook != null) _book = newBook;
    if (newChapters != null) {
      _chapters = newChapters;
      _chaptersComplete = chaptersComplete;
    }
    _loading = true;
    _error = null;
    notifyListeners();

    var ok = false;
    try {
      if (_chapters.isEmpty || index < 0 || index >= _chapters.length) {
        throw StateError('章节索引越界：$index');
      }
      final chapter = _chapters[index];
      // 注意：换章时 newBook 为 null，必须用已提交的 _book 判定缓存
      final curBvid = _book?.bvid;
      final localPath = await _cachedPathOf(curBvid, chapter.cid);

      if (localPath != null) {
        // 已缓存：直接播本地文件，不需要网络地址
        var opened = false;
        try {
          _audioSnapshotDone = false;
          await _player.open(Media(localPath));
          opened = true;
        } catch (e) {
          // open 在播放器忙（比如刚被通知栏/耳机事件打断）时会抛瞬时异常，
          // 重试一次再决定，否则白白回退在线、浪费流量还丢掉离线播放的意义
          debugPrint('[BookPlayer] 本地缓存打开失败，重试一次: $e');
          await Future<void>.delayed(const Duration(milliseconds: 350));
          try {
            _audioSnapshotDone = false;
            await _player.open(Media(localPath));
            opened = true;
          } catch (e2) {
            debugPrint('[BookPlayer] 本地缓存打开仍失败，回退在线: $e2');
          }
        }
        if (opened) {
          // 只有「打开文件」本身失败才认为缓存坏了；
          // 之后的设置倍速/跳转失败都可能是瞬时问题，不能删用户的离线文件。
          try {
            if (_rate != 1.0) await _player.setRate(_rate);
            if (resumeMs > 0) await _seekToResume(resumeMs);
          } catch (e) {
            debugPrint('[BookPlayer] 缓存播放参数设置失败: $e');
          }
          ok = true;
          _playbackUrl = null;
          _mediaReady = true;
          _isOffline = true;
          _pausedByInterruption = false;
        } else {
          // 打开失败先确认文件是否真的坏了，不能因为一次 open 异常就删掉离线文件
          await _cache.dropIfBroken(curBvid ?? '', chapter.cid);
        }
      }

      if (!ok) {
        final candidates = await _fetchStreamCandidates(chapter.cid);
        if (candidates.isEmpty) {
          throw StateError('获取音频链接失败（章节可能无法播放）');
        }

        for (var i = 0; i < candidates.length; i++) {
          final url = candidates[i];
          try {
            _audioSnapshotDone = false;
            // 有续播位置时先打开再精确跳转，保证落点准确到秒
            await _player.open(
              Media(url, httpHeaders: _streamHeaders()),
              play: resumeMs <= 0,
            );
            // open 后倍速可能被播放器复位，这里显式恢复
            if (_rate != 1.0) await _player.setRate(_rate);
            if (resumeMs > 0) {
              await _seekToResume(resumeMs);
            }
            if (_error != null) _error = null;
            ok = true;
            _playbackUrl = url;
            _mediaReady = true;
            _isOffline = false;
            _pausedByInterruption = false;
            break;
          } catch (e) {
            debugPrint('[BookPlayer] 候选音轨 $i 打开失败: $e');
            if (i < candidates.length - 1) {
              await _player.stop();
            }
          }
        }
      }

      if (!ok) {
        throw StateError('无法播放该章节');
      }
      // 在线与离线两条路径都要抢占音频焦点
      unawaited(AudioFocus.instance.request(mode: _focusMode));
      _index = index;
      _loaded = true;
      AppAnalytics.onEvent('play_start');
    } catch (e) {
      _error = '播放失败，请稍后重试';
      debugPrint('[BookPlayer] 加载失败: $e');
    } finally {
      if (!ok) {
        _book = prevBook;
        _chapters = prevChapters;
        _index = prevIndex;
        _loaded = prevLoaded;
        _playbackUrl = prevUrl;
        _lastAudio = prevAudio;
        _isOffline = prevOffline;
        _mediaReady = false;
      }
      _loading = false;
      _pushNowPlaying();
      notifyListeners();
    }
    return ok;
  }

  /// 精确续播：等媒体就绪后跳转，确认落点后才起播。
  /// 旧实现「seek→play→等600ms才校验」存在竞态：首次 seek 被播放器忽略时，
  /// play() 会从 0 起播数百毫秒再补 seek 跳回——听感正是「跳到开头又立刻
  /// 恢复到原进度」。现改为暂停态落位（可重试），落点确认后才起播。
  Future<void> _seekToResume(int resumeMs) async {
    final target = Duration(milliseconds: resumeMs);
    await _waitForDuration();
    var landed = false;
    for (var i = 0; i < 3 && !landed; i++) {
      await _player.seek(target);
      landed = await _waitSeekLanded(target, attempt: i + 1);
    }
    if (!landed) {
      LogCollector.instance.w('Reconnect', '续播落位未确认（重试耗尽），按当前位置起播');
    }
    await _player.play();
    final off = (_player.state.position - target).inMilliseconds.abs();
    if (off > 5000) {
      LogCollector.instance.w('Reconnect', '续播落点偏差 ${off}ms，重新跳转');
      await _player.seek(target);
    }
  }

  /// 等待暂停态 seek 落点（position 到达目标 ±2s 内），单次最多等 1.2s
  Future<bool> _waitSeekLanded(Duration target, {required int attempt}) async {
    const toleranceMs = 2000;
    final deadline = DateTime.now().add(const Duration(milliseconds: 1200));
    while (DateTime.now().isBefore(deadline)) {
      final off = (_player.state.position - target).inMilliseconds.abs();
      if (off <= toleranceMs) return true;
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    debugPrint('[BookPlayer] 续播落位等待超时（第 $attempt 次 seek）');
    return false;
  }

  /// 等待播放器拿到时长（最多 4 秒）
  Future<void> _waitForDuration() async {
    if (_player.state.duration > Duration.zero) return;
    try {
      await _player.stream.duration
          .firstWhere((d) => d > Duration.zero)
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      // 超时继续，交由落点校验兜底
    }
  }

  /// media_kit 请求流媒体时需要的请求头（否则 B 站 CDN 返回 403/412）
  Map<String, String> _streamHeaders() => const {
    'User-Agent': BiliEndpoints.userAgent,
    'Referer': BiliEndpoints.home,
  };

  /// 候选音频地址列表：AAC 优先（稳定），flac/dolby 兜底；http 地址统一转 https
  Future<List<String>> _fetchStreamCandidates(int cid) async {
    final cached = _urlCache[cid];
    if (cached != null) {
      final ageMs = DateTime.now().millisecondsSinceEpoch - cached.ts;
      if (ageMs < 90 * 60 * 1000) return [cached.url];
    }
    final audio = await _api.playUrl(_book!.bvid, cid);
    _lastAudio = audio;
    debugPrint(
      '[BookPlayer] 拿到音频: ${audio.tracks.length}条AAC '
      'flac=${audio.flac?.baseUrl.isNotEmpty} dolby=${audio.dolby?.baseUrl.isNotEmpty}',
    );

    final list = <String>[];
    void add(AudioTrack? t) {
      if (t == null) return;
      String toHttps(String u) =>
          u.startsWith('http://') ? 'https://${u.substring(7)}' : u;
      if (t.baseUrl.isNotEmpty) list.add(toHttps(t.baseUrl));
      for (final b in t.backupUrls) {
        if (b.isNotEmpty) list.add(toHttps(b));
      }
    }

    final aac = [...audio.tracks]
      ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    for (final t in aac) {
      add(t);
    }
    add(audio.flac);
    add(audio.dolby);

    final uniq = list.toSet().toList();
    if (uniq.isNotEmpty) {
      _urlCache[cid] = (
        url: uniq.first,
        ts: DateTime.now().millisecondsSinceEpoch,
      );
      if (_urlCache.length > 6) {
        final eldest = _urlCache.keys.first;
        _urlCache.remove(eldest);
      }
    }
    return uniq;
  }

  // ---------- 系统媒体会话 ----------
  void _pushNowPlaying() {
    final h = _audioHandler;
    if (h == null) return;
    final chapter = currentChapter;
    if (chapter == null || _book == null) return;
    final dur = currentDuration;
    final pic = Book.normalizePic(_book!.pic);
    h.mediaItem.add(
      MediaItem(
        id: '${_book!.bvid}/${chapter.cid}',
        title: '第 ${chapter.page} 章 · ${chapter.part}',
        artist: _book!.cleanTitle,
        album: _book!.cleanTitle,
        artUri: pic.isEmpty ? null : Uri.tryParse(pic),
        duration: dur > Duration.zero
            ? dur
            : Duration(seconds: chapter.duration),
      ),
    );
    _pushState(force: true);
  }

  void _pushState({bool force = false}) {
    final h = _audioHandler;
    if (h == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    // 1s 节流：playbackState.add 会连带刷新系统媒体通知（进度条），
    // 推得过频在车机上产生持续 IPC/通知开销；秒级刷新肉眼不可感知。
    if (!force && now - _lastStatePush < 1000) return;
    _lastStatePush = now;

    final playing = _player.state.playing;
    // 重连窗口内播放器位置已被 open() 归零：对外保持重连前位置，
    // 避免车机屏/通知栏进度闪 00:00 再跳回。
    final pos = _reconnecting
        ? Duration(milliseconds: _reconnectKeepPosMs)
        : currentPosition;
    // 真实缓冲位置：之前误传总时长，会让通知栏进度条/状态显示错位
    final buffered = _player.state.buffer;
    final buf = buffered > pos ? buffered : pos;

    // 只有「切章/换源」这种真正的加载过程才上报 buffering。
    // 注意：网络抖动引起的短暂缓冲不能上报 buffering —— Android 会把
    // PLAYBACK_STATE_BUFFERING 当作「未在播放」，锁屏/通知栏就会显示暂停图标，
    // 而 App 内实际还在放，造成两边状态不一致。
    // 缓冲状态由 App 内的 loading 提示负责表达，不污染系统媒体会话。
    final processing = _loading
        ? AudioProcessingState.buffering
        : _error != null
        ? AudioProcessingState.error
        : _loaded
        ? AudioProcessingState.ready
        : AudioProcessingState.idle;

    h.playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          MediaControl.rewind,
          playing ? MediaControl.pause : MediaControl.play,
          MediaControl.fastForward,
          MediaControl.skipToNext,
        ],
        systemActions: {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.play,
          MediaAction.pause,
          MediaAction.stop,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processing,
        playing: playing,
        updatePosition: pos,
        bufferedPosition: buf,
      ),
    );
  }

  // ---------- 播放控制 ----------
  /// 清掉全部打断挂起标记与挂起计时器（用户显式接管/熄屏收尾共用）。
  void _clearInterruptionSuspension() {
    _pausedByInterruption = false;
    _pausedByAssistant = false;
    _pausedByCall = false;
    _suspendedByStreamGrab = false;
    _assistantResumeTimer?.cancel();
    _assistantFailsafeTimer?.cancel();
  }

  void togglePlay() {
    final willPlay = !_player.state.playing;
    if (willPlay) {
      // 用户显式接管 = 逃生门：清掉全部挂起标记与挂起计时器后再续播。
      // 此前这里只清 _pausedByInterruption 且发生在 resume() 守卫之前——
      // 助手挂起中点击播放：resume() 被守卫拒绝，_pausedByInterruption 已
      // 被清空，assistantIdle/failsafe 恢复路径全部失效，播放器永久卡在
      // 暂停态（真车实锤，只能重启 App）。媒体指令仍走 resumeFromMediaCommand
      // 的挂起守卫（车机助手会在自己说话时下发 play()），不受影响。
      _clearInterruptionSuspension();
      unawaited(resume());
    } else {
      unawaited(pause());
    }
    _pushState(force: true);
  }

  Future<void> resume() async {
    LogCollector.instance.i('Player', 'resume()');
    // 助手会话 / 来电挂起期间，拒绝 UI 直接触发的 resume（车机助手会在自己说话时下发 play()）
    if (_pausedByAssistant || _pausedByCall) {
      LogCollector.instance.w(
        'Gate',
        'UI resume() 被拒：打断挂起中（_pausedByAssistant=$_pausedByAssistant, _pausedByCall=$_pausedByCall）→ 等助手/通话结束自动恢复',
      );
      notifyListeners();
      return;
    }
    _pausedByInterruption = false;
    await _restoreVolumeIfDucked();
    // 音源确实不在了（重连彻底失败）时重新载入当前章节再播。
    // 注意用 _mediaReady 判断，不能用 _playbackUrl：离线播放时 URL 本来就是 null，
    // 否则每次恢复都会重新开一次本地文件（多一次 loading 与跳转延迟）。
    if (_loaded && !_mediaReady && !_reconnecting) {
      final ok = await _reconnect();
      if (ok) return;
    }
    await _player.play();
    unawaited(AudioFocus.instance.request(mode: _focusMode));
    _pushState(force: true);
  }

  /// 媒体会话（车机语音 / 方向盘 / 蓝牙按键）发起的「播放」。
  ///
  /// - 已有音源：正常继续；
  /// - 没有任何音源（刚被语音「停止」、进程被回收后重开、从未播放过）：
  ///   接着上次的位置继续——优先当前这本，其次书架里最近在听的一本。
  ///
  /// 返回是否真的播起来，供媒体会话决定是否更新状态。
  Future<bool> resumeFromMediaCommand() async {
    // 等门闩从盘读完再判定，防止解锁瞬间媒体 PLAY 早于读盘到达
    await _gateReady.future;
    if (!_playAllowed) {
      // 车机重启后的自动「播放」指令：用户还没打开应用，不响
      LogCollector.instance.w('Gate', '媒体播放指令被拒：_playAllowed=false（应用未解锁/熄火）');
      debugPrint('[BookPlayer] 应用未打开，忽略媒体播放指令');
      return false;
    }
    // 助手会话 / 来电挂起期间，拒绝媒体播放指令（车机助手会在自己说话时下发 play()）
    if (_pausedByAssistant || _pausedByCall) {
      LogCollector.instance.w(
        'Gate',
        '媒体播放指令被拒：打断挂起中（_pausedByAssistant=$_pausedByAssistant, _pausedByCall=$_pausedByCall）→ 等助手/通话结束自动恢复',
      );
      return false;
    }
    // 二道防线：熄火瞬间 PLAY 早于 SCREEN_OFF 时，原生已把 locked 落盘
    if (await _diskGateLocked()) {
      LogCollector.instance.w(
        'Gate',
        '媒体播放指令被拒：磁盘 marker=locked（原生已锁熄火，PLAY 先于 SCREEN_OFF）',
      );
      debugPrint('[BookPlayer] 磁盘门闩已锁，忽略媒体播放指令');
      return false;
    }
    LogCollector.instance.i('Gate', '媒体播放指令放行：_playAllowed=true，marker 未锁');
    if (_loaded) {
      await resume();
      return true;
    }
    // ① 当前这本还在内存里（多半是刚被语音「停止」）：按保存的进度续播
    final current = _book;
    if (current != null && _chapters.isNotEmpty) {
      final saved = _shelf.byBvid(current.bvid);
      final rawIdx = saved?.lastChapterIndex ?? _index;
      final idx = rawIdx.clamp(0, _chapters.length - 1).toInt();
      final ok = await playBook(
        current,
        resumeIndex: idx,
        resumeMs: saved?.positionMs ?? 0,
      );
      if (ok) return true;
    }
    // ② 冷启动 / 从未播放：续书架里最近在听的一本
    for (final b in _shelf.books) {
      if (!b.hasProgress) continue;
      final outcome = await playBookWithFallback(b);
      if (outcome == ShelfPlayOutcome.ok) return true;
    }
    debugPrint('[BookPlayer] 媒体键播放：没有可续播的书');
    return false;
  }

  Future<void> pause() async {
    LogCollector.instance.i('Player', 'pause()：用户/媒体主动暂停，清除打断挂起标记');
    _pausedByInterruption = false;
    // 用户/媒体键主动暂停意味着放弃「打断结束自动恢复」，清掉残留标记与定时恢复
    _pausedByAssistant = false;
    _pausedByCall = false;
    _suspendedByStreamGrab = false;
    _assistantResumeTimer?.cancel();
    _assistantFailsafeTimer?.cancel();
    await _player.pause();
    unawaited(AudioFocus.instance.abandon());
    _pushState(force: true);
    flushProgress();
  }

  Future<void> next() async {
    if (!hasNext) return;
    await playChapterIndex(_index + 1);
  }

  Future<void> previous() async {
    if (!hasPrev) return;
    await playChapterIndex(_index - 1);
  }

  Future<void> seek(Duration to) async {
    await _player.seek(to);
    _pushState(force: true);
  }

  Future<void> seekRelative(int seconds) async {
    final target = currentPosition + Duration(seconds: seconds);
    await seek(target < Duration.zero ? Duration.zero : target);
  }

  /// 跳到某条书签：同一集直接定位，别的集先切章再定位
  Future<void> jumpToBookmark(Bookmark bm) async {
    final idx = _chapters.indexWhere((c) => c.cid == bm.cid);
    if (idx < 0) return;
    if (idx == _index && _loaded && !_loading) {
      await seek(Duration(milliseconds: bm.positionMs));
      if (!_player.state.playing) await resume();
      return;
    }
    await playChapterIndex(idx, offsetMs: bm.positionMs);
  }

  /// 从书签开播：同一本书且目录已就绪时直接定位，
  /// 否则先拉取书籍详情再切到对应章节与时间点。
  /// 失败时保持当前播放状态不变，返回 false 交给页面提示。
  Future<bool> playBookmark(Bookmark bm) async {
    _ensureNotificationPermission();
    if (_book?.bvid == bm.bvid && _chapters.isNotEmpty) {
      final idx = _chapters.indexWhere((c) => c.cid == bm.cid);
      if (idx >= 0) {
        return await _loadTarget(idx, resumeMs: bm.positionMs);
      }
      // 目录完整但不含这条书签：章节确实已不存在
      if (_chaptersComplete) return false;
    }
    try {
      final book = await _api.detail(bm.bvid);
      var chapters = book.chapters ?? const <Chapter>[];
      if (chapters.isEmpty) chapters = await _api.pageList(bm.bvid);
      final idx = chapters.indexWhere((c) => c.cid == bm.cid);
      if (idx < 0) return false;
      if (_playTallyBook?.bvid != book.bvid) {
        _playTally = Duration.zero;
        _playTallyBook = book;
        _autoShelved = false;
      }
      return await _loadTarget(
        idx,
        resumeMs: bm.positionMs,
        newBook: book,
        newChapters: chapters,
      );
    } catch (e) {
      debugPrint('[BookPlayer] play bookmark failed: $e');
      return false;
    }
  }

  Future<void> stop() async {
    // 语音/通知栏的「停止」可能先后触发两次：第二次进来时播放器已停在 0，
    // 再存一次进度就会把刚保存的位置覆盖成 0，所以这里既做幂等也只在有音源时存
    if (_stopping) return;
    _stopping = true;
    _pausedByInterruption = false;
    _pausedByCall = false;
    _pausedByAssistant = false;
    // 用户主动停止：打断恢复链路全部作废，防「停了又自己响」
    _transientPauseTimer?.cancel();
    _assistantResumeTimer?.cancel();
    // 先留存进度：此时播放器还没停，位置有效
    if (_loaded) flushProgress();
    // 会话代号自增：让进行中的重连立即作废，避免「按了停止声音又出来」
    _session++;
    try {
      await _player.stop();
    } catch (e) {
      debugPrint('[BookPlayer] stop failed: $e');
    }
    unawaited(AudioFocus.instance.abandon());
    _loaded = false;
    _playbackUrl = null;
    _mediaReady = false;
    _reconnecting = false;
    positionTick.value = Duration.zero;
    _positionTimer?.cancel();
    _transientPauseTimer?.cancel();
    // 注意：不要取消 _watchdog / _stateReconciler。
    // 它们在 setup() 里只创建一次，而 stop() 可以被通知栏的「停止」触发，
    // 一旦在这里取消，断流重连与系统状态校正就永久失效了。
    final h = _audioHandler;
    if (h != null) {
      h.mediaItem.add(null);
      h.playbackState.add(
        h.playbackState.value.copyWith(
          processingState: AudioProcessingState.idle,
          playing: false,
          updatePosition: Duration.zero,
        ),
      );
    }
    _stopping = false;
    notifyListeners();
  }

  /// 书籍启用中（真实播放超过 1 分钟）自动加入书架
  static const Duration _autoShelfAfter = Duration(minutes: 1);

  /// 正在计数的是哪个 bvid
  String? _tallyBvid;

  /// 上次出现的位置，用来累计增量
  Duration _lastTallyPos = Duration.zero;

  /// 累计真实播放时长；满 1 分钟且不在书架上时自动加入
  void _tallyPlayTime() {
    final book = _book;
    if (book == null || !_loaded) return;
    if (currentDuration <= Duration.zero) return;

    final pos = currentPosition;
    if (_tallyBvid != book.bvid) {
      _tallyBvid = book.bvid;
      _lastTallyPos = pos;
      return;
    }
    final delta = pos - _lastTallyPos;
    _lastTallyPos = pos;
    // 忽略异常跳变（seek / 换章位置归零 / 暂停期间无输出）
    if (delta <= Duration.zero || delta > const Duration(seconds: 60)) {
      return;
    }
    _playTally += delta;
    if (_playTally >= _autoShelfAfter && !_autoShelved) {
      _autoShelved = true;
      if (!_shelf.isOnShelf(book.bvid)) {
        unawaited(_shelf.add(book));
        AppAnalytics.onEvent('shelf_add_auto');
      }
    }
  }

  /// 把当前章节标记为「已听完」并入库
  void _markCurrentDone() {
    if (_markingDone) return;
    _markingDone = true;
    final chapter = currentChapter;
    final book = _book;
    _markingDone = false;
    if (chapter == null || book == null) return;
    if (!_shelf.isOnShelf(book.bvid)) return;
    _shelf.markChapterDone(book.bvid, chapter.cid);
  }

  /// 播到接近结尾（>=95%）自动打「已听」标记，不等 completed 事件
  void _markDoneIfReached(Duration pos) {
    final chapter = currentChapter;
    final book = _book;
    final dur = currentDuration;
    if (chapter == null || book == null || dur <= Duration.zero) return;
    if (pos < dur * 0.95) return;
    if (!_shelf.isOnShelf(book.bvid)) return;
    _shelf.markChapterDone(book.bvid, chapter.cid);
  }

  Map<String, String> get downloadHeaders => _streamHeaders();

  /// 取某本书的章节列表：在线取全书，取不到就用本地数据兜底
  ///
  /// 离线不是另一套逻辑，只是数据源换了。所以这里的顺序是
  /// 「已加载的完整列表 → 在线接口 → 书架里存的 → 缓存索引」，
  /// 保证任何情况下目录里都是**真实章节**，而不是一条占位项。
  Future<({List<Chapter> chapters, bool complete})> resolveChapters(
    String bvid,
  ) async {
    if (_book?.bvid == bvid && _chapters.isNotEmpty) {
      return (chapters: [..._chapters], complete: _chaptersComplete);
    }

    try {
      final list = await _api.pageList(bvid);
      if (list.isNotEmpty) return (chapters: list, complete: true);
    } catch (_) {
      // 无网络 / 接口失败，继续用本地数据兜底
    }

    final saved = _shelf.byBvid(bvid)?.book.chapters;
    if (saved != null && saved.isNotEmpty) {
      return (chapters: [...saved], complete: true);
    }

    // 缓存索引里只有已缓存的那几集，不是完整目录
    return (chapters: _cache.chaptersOf(bvid), complete: false);
  }

  /// 从离线缓存入口播放某一集
  ///
  /// **刻意不自己 open 文件**：直接复用 [_loadTarget]，和在线播放走同一条路。
  /// 这样章节列表、上一篇/下一篇、倍速、断点续播、进度保存全部与在线一致，
  /// 离线仅仅是「这一集的音源恰好在本地」。
  ///
  /// 返回结果要区分「文件真的没了」和「其它原因打不开」——
  /// 两者对用户是完全不同的处境，不能一律提示「缓存文件已失效」。
  Future<CachePlayOutcome> playCachedEntry(
    String bvid,
    int cid,
    Book book,
  ) async {
    _ensureNotificationPermission();

    // 文件得真的在，否则没有「离线播放」这回事
    final local = await _cachedPathOf(bvid, cid);
    if (local == null) {
      _cache.logEvent('播放缓存失败：文件不存在 $bvid/$cid');
      return CachePlayOutcome.fileMissing;
    }

    final resolved = await resolveChapters(bvid);
    final chapters = resolved.chapters;
    var index = chapters.indexWhere((c) => c.cid == cid);
    if (index < 0) {
      // 离线时列表来自缓存索引，理论上必然包含这一集；兜底补一条，
      // 免得出现「目录里找不到自己点的这一集」
      final fromCache = _cache
          .entriesOf(bvid)
          .firstWhere(
            (e) => e.cid == cid,
            orElse: () => CacheEntry(
              bvid: bvid,
              cid: cid,
              bookTitle: book.cleanTitle,
              chapterTitle: '',
            ),
          );
      chapters.add(fromCache.toChapter());
      index = chapters.length - 1;
    }

    // 优先用书架里存的完整书籍信息（合成的 Book 缺作者/章节等字段）
    var shelf = _shelf.byBvid(bvid);
    final target = shelf?.book ?? book;
    // 书架里没有这本书时补一条：否则 updateProgress 会直接返回，
    // 离线听了几十秒退出再进来又从头开始，等于没有续播
    if (shelf == null) {
      await _shelf.add(target);
      shelf = _shelf.byBvid(bvid);
    }
    // 离线播放同样要续播：只有当书架记录的就是这一集时才恢复进度
    final resumeMs = (shelf != null && shelf.lastCid == cid)
        ? shelf.positionMs
        : 0;

    // 交给统一加载路径：这一集命中缓存就播本地，否则照常走在线
    final ok = await _loadTarget(
      index,
      resumeMs: resumeMs,
      newBook: target,
      newChapters: chapters,
      chaptersComplete: resolved.complete,
    );

    if (!ok) {
      // 文件在却没能起播：交给统一路径已经尝试过在线回退，这里只报「没播成」
      _cache.logEvent('缓存入口播放失败 $bvid/$cid');
      return CachePlayOutcome.failed;
    }
    // 能起播时，用实际音源判断是离线还是在线（回退成功也算正常收听）
    return _isOffline ? CachePlayOutcome.okOffline : CachePlayOutcome.okOnline;
  }

  /// 取任意 (bvid, cid) 的下载地址（详情页缓存单集时用）
  Future<String?> resolveUrlFor(String bvid, int cid) async {
    try {
      final cached = _urlCache[cid];
      if (cached != null &&
          DateTime.now().millisecondsSinceEpoch - cached.ts < 90 * 60 * 1000) {
        return cached.url;
      }
      final audio = await _api.playUrl(bvid, cid);
      final urls = <String>[];
      String toHttps(String u) =>
          u.startsWith('http://') ? 'https://${u.substring(7)}' : u;
      void add(AudioTrack? t) {
        if (t == null) return;
        if (t.baseUrl.isNotEmpty) urls.add(toHttps(t.baseUrl));
        for (final b in t.backupUrls) {
          if (b.isNotEmpty) urls.add(toHttps(b));
        }
      }

      final aac = [...audio.tracks]
        ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
      for (final t in aac) {
        add(t);
      }
      add(audio.flac);
      add(audio.dolby);
      final uniq = urls.toSet().toList();
      if (uniq.isEmpty) return null;
      _urlCache[cid] = (
        url: uniq.first,
        ts: DateTime.now().millisecondsSinceEpoch,
      );
      if (_urlCache.length > 12) {
        _urlCache.remove(_urlCache.keys.first);
      }
      return uniq.first;
    } catch (e) {
      debugPrint('[BookPlayer] 取下载地址失败: $e');
      return null;
    }
  }

  /// 缓存播放位置（用于离线时恢复进度不依赖网络）
  Duration? get position =>
      _player.state.duration > Duration.zero ? _player.state.position : null;
  Duration get currentPosition => _player.state.position;
  Duration get currentDuration => _player.state.duration;
  bool get isPlaying => _player.state.playing;
  bool get buffering => _player.state.buffering;

  /// 进度落库（节流，每 ~2 秒持久化一次；取值在落库时刻读取，保证精确）
  Timer? _lastSaveTimer;
  void _tickSave() {
    if (currentChapter == null || _book == null) return;
    _lastSaveTimer?.cancel();
    _lastSaveTimer = Timer(const Duration(seconds: 2), _saveNow);
  }

  void _saveNow() {
    // 没有音源时不落库：停止后播放器位置会归零，若此时再保存，
    // 会把停止前刚存好的进度覆盖成 0，语音「开始播放」就只能从头听
    if (!_loaded) return;
    if (_loading) return; // 切章过程中不落库，避免记录错章节
    final chapter = currentChapter;
    final book = _book;
    if (chapter == null || book == null) return;
    final pos = currentPosition;
    // 媒体时长可能还没解析出来（刚点开就退出）。这时用章节列表里带的
    // 时长兜底，否则这一章的进度会被整条丢弃——「点开就退，进度不存」。
    var durMs = currentDuration.inMilliseconds;
    if (durMs <= 0) durMs = chapter.duration * 1000;
    if (durMs <= 0) return;
    _shelf.updateProgress(
      book.bvid,
      cid: chapter.cid,
      chapterIndex: _index,
      positionMs: pos.inMilliseconds,
      chapterDurationMs: durMs,
      // 目录不全时不要写总章节数，否则整本进度会被算歪
      totalChapters: _chaptersComplete ? _chapters.length : 0,
    );
  }

  /// 手动留存进度（章节切换/退后台/退出时调用）
  void flushProgress() {
    _lastSaveTimer?.cancel();
    _saveNow();
  }

  // ---------- 睡眠定时 ----------
  void setSleepTimer(Duration d) {
    _sleepTimer?.cancel();
    _sleepRemaining = d;
    AppAnalytics.onEvent('sleep_timer_use', {'minutes': d.inMinutes});
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      _sleepRemaining -= const Duration(seconds: 1);
      if (_sleepRemaining <= Duration.zero) {
        t.cancel();
        _sleepRemaining = Duration.zero;
        pause();
      }
      notifyListeners();
    });
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepRemaining = Duration.zero;
    notifyListeners();
  }
}
