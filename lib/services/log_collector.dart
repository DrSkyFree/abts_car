import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_meta.dart';

/// 轻量日志抓取单例（默认关闭；主驾遇到播放异常时手动开启）。
///
/// 设计要点：
/// - **默认关**：`enabled` 持久化到 SharedPreferences，App 重启后恢复用户选择
/// - **双缓冲保留策略（覆盖熄火场景）**：
///   - `_entries` 普通 buffer：最近 3000 条 FIFO 滚动，播放期高频日志会淘汰旧条目
///   - `_keyEntries` 关键 buffer：独立 800 条，只收「W/E 级 + 高价值来源」
///     （门闩/音频焦点/生命周期/媒体会话/重连/缓冲/音频链路/原生探测），
///     永不被高频普通日志挤掉——熄火前的播放决策链与故障取证链导出时仍在
///   - 导出 = 关键 buffer 全量 + 普通 buffer 全量，按时间合并去重
/// - **高频重复折叠**：连续相同的（级别+来源+文案）在 5s 窗口内只留一条并累计
///   次数，防止同一句话刷屏挤占缓冲（日志模块自身的兜底，不依赖埋点源头克制）
/// - **现场自证**：导出头带真实版本号/系统/焦点模式；原生尾部只取最近一天的
///   会话，不再混入几天前的旧原生记录
/// - **不阻塞主线程**：内部只做 List.add + StringBuffer，无 async
/// - **导出走 Download 目录**：Android 9+ 车机无分区存储限制，
///   `WRITE_EXTERNAL_STORAGE` 即可；失败时回落到应用私有目录
/// - **埋点风格**：`LogCollector.i('player', 'play start');` 三参
class LogCollector {
  LogCollector._();
  static final LogCollector instance = LogCollector._();

  static const _kEnabled = 'log_capture_enabled';
  // 常规开发日志量级：普通 buffer 2000 条（约覆盖 1~2 小时播放 + 全流程），
  // 关键 buffer 500 条（熄火决策链），内存占用约 0.5MB 以内，对车机无压力
  // v1.4.56 扩容：新增播放状态/缓冲/增益/停滞取证后，长会话写入量上升；
  // 3000+800 条内存开销 <500KB，可覆盖数小时会话的决策链回溯
  static const _kMaxEntries = 3000;
  static const _kMaxKeyEntries = 800;

  /// 关键事件来源白名单：熄火排查的决策链 + 故障取证链（与各埋点文件保持一致）。
  /// 只收低频翻转/快照类来源；Player 的 I 级高频日志仍只进普通 buffer。
  static const _keySources = {
    'Gate', // 播放门闩读写/媒体指令判定
    'AudioFocus', // 音频焦点争夺（点火后暂停的直接证据）
    'Lifecycle', // App 生命周期（熄屏/唤醒）
    'MediaSession', // 系统媒体会话回调（解锁后自动 PLAY 指令）
    'LogCollector', // 自动保存/导出自身
    'MusicWatch', // 原生 usage 探测的复查/忽略判定（挂起与恢复证据链）
    'Reconnect', // 断流重连的放弃/成功/落位偏差（含 I 级成功）
    'Cache', // 缓冲起止翻转（真实水位）/缓存参数降档
    'Audio', // 起播时的解码→输出音频链路快照（音质取证）
    'Cover', // 封面解码尺寸自证（封面发糊归因：解码不足 vs 原图偏小）
  };

  final List<_LogEntry> _entries = [];
  final List<_LogEntry> _keyEntries = [];
  final List<String> _savedFiles = []; // 最近已导出文件列表
  int _seq = 0; // 自增序号：合并导出时去重

  bool _enabled = false;

  /// 开关状态的全局通知（关于页开关与左下角全局提示共用，避免轮询刷新）
  final ValueNotifier<bool> enabledNotifier = ValueNotifier<bool>(false);

  /// 是否正在抓取（持久化值）
  bool get enabled => _enabled;

  /// 当前已采集条目数（UI 展示）
  int get count => _entries.length;

  /// 最近导出的文件（用于 UI 列表）
  List<String> get savedFiles => List.unmodifiable(_savedFiles);

  /// 最近 n 条日志的格式化行（关于页实时状态展示用，与导出格式一致）
  List<String> recentLines([int n = 5]) {
    final start = _entries.length > n ? _entries.length - n : 0;
    return _entries.sublist(start).map(_render).toList();
  }

  // ---------- 输出目录与写权限 ----------

  /// 日志最终落点：公共 Download 目录（与 _writeOut 首选路径一致）
  static const _downloadDir = '/storage/emulated/0/Download';

  /// 公共目录可写性探测：在 Download 真实建/删一个临时探针文件。
  /// 只查权限位不够——车机 ROM 上「运行时权限已授予但 Download 被拒」
  /// （分区存储、只读挂载、目录被占用）并不罕见，权限位不代表一定写得出去；
  /// 反过来不限制运行时权限位也能验证落盘。所以判据是「真的写成功」。
  /// 返回 null=可写；非 null=不可写原因（中文可读）。
  /// 探针文件名以 . 开头、与导出前缀 abts-log- 无关，写完立即删，不留残留。
  static Future<String?> probeDownloadWritable() async {
    final probe = File(
      '$_downloadDir/.abts-log-write-probe-${DateTime.now().millisecondsSinceEpoch}',
    );
    try {
      await probe.writeAsString('probe', flush: true);
      final ok = await probe.exists();
      try {
        await probe.delete();
      } catch (_) {}
      if (!ok) return '写入后文件不存在（存储可能为只读）';
      return null;
    } on FileSystemException catch (e) {
      final c = e.osError?.errorCode;
      if (c == 13 || c == 30) return '没有写入 Download 目录的权限';
      if (c == 28) return '存储空间不足';
      return '无法写入 Download 目录（${e.message}）';
    } catch (e) {
      return '无法写入 Download 目录（$e）';
    }
  }

  // ---------- 生命周期 ----------

  /// App 启动时调一次，恢复开关状态。
  ///
  /// 开启态必须同时满足两条，否则自动回落为关闭并清掉持久化标记：
  /// 1. 运行时存储权限仍被授予（用户可能在系统设置里事后撤销）；
  /// 2. Download 公共目录探针写入成功（对应开启时校验过的落盘能力）。
  /// 这样不会出现「开关亮着、提示抓取中、实际写不出文件」的假象。
  Future<void> init() async {
    var want = false;
    try {
      final sp = await SharedPreferences.getInstance();
      want = sp.getBool(_kEnabled) ?? false;
      if (want) {
        final usable = await _outputUsable();
        if (!usable) {
          want = false;
          await sp.setBool(_kEnabled, false);
        }
      }
    } catch (_) {
      want = false;
    }
    _enabled = want;
    enabledNotifier.value = _enabled;
  }

  /// 存储权限位是否已授予（只查状态，不弹窗）
  static Future<bool> _hasStoragePermission() async {
    try {
      return (await Permission.storage.status).isGranted;
    } catch (_) {
      return false;
    }
  }

  /// 当前是否具备落盘能力：权限位已授予 且 Download 探针可写
  static Future<bool> _outputUsable() async {
    if (!await _hasStoragePermission()) return false;
    return (await probeDownloadWritable()) == null;
  }

  /// 切换抓取开关。返回 null=成功；否则为失败原因（中文可读）。
  ///
  /// 开启前强制校验 Download 写权限与真实可写性——日志最终写到这里，
  /// 写不进去时抓取没有任何意义且会误导用户。校验不通过时保持关闭、
  /// 不写持久化标记，并返回原因供调用方提示/引导授权。
  /// 关闭不需要任何权限，始终放行（状态已关时幂等返回 null）。
  Future<String?> setEnabled(bool v) async {
    if (v == _enabled) return null;
    if (v) {
      if (!await _hasStoragePermission()) {
        return '尚未授予存储写入权限，无法开启日志抓取';
      }
      final err = await probeDownloadWritable();
      if (err != null) return err;
    }
    _enabled = v;
    enabledNotifier.value = v;
    if (v) {
      _entries.clear(); // 新一轮抓取清空旧日志，避免语义混杂
      _keyEntries.clear();
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kEnabled, v);
    } catch (_) {}
    return null;
  }

  /// 申请存储写权限后开启抓取（关于页开关的唯一入口）。
  /// 流程：弹系统权限请求 → 拒绝则失败；允许则探针验证 Download 可写 →
  /// 可写才真正开启。返回 null=已开启；否则为失败原因。
  Future<String?> requestAndEnable() async {
    if (_enabled) return null;
    bool granted = false;
    try {
      granted = await Permission.storage.request().isGranted;
    } catch (_) {
      granted = false;
    }
    if (!granted) return '未获得存储写入权限，日志抓取保持关闭';
    return setEnabled(true);
  }

  // ---------- 导出 ----------

  /// 原生层日志尾部（媒体按键/熄屏广播——Dart 冻结期间唯一落盘的取证）。
  /// 路径 filesDir/abts-native-log.txt 与 Kotlin NativeLog 对齐
  /// （path_provider 的 getApplicationSupportDirectory 在 Android 即 filesDir）。
  ///
  /// 该文件跨多次上电/熄火持续追加（超 256KB 才截半），整文件尾部 300 行常被
  /// 几天前的旧会话占满，当次运行的原生事件（焦点/MusicWatch/熄屏）只剩零星
  /// 几条。这里只取「与最后一行同一日期」的行：即最近一次运行留下的原生记录。
  /// 行首格式 "MM-dd HH:mm:ss.SSS [Tag] msg"（NativeLog.kt）；全部行都不带
  /// 日期戳（异常格式）时回退为整文件尾部。跨零点仍在运行的会话，零点前的
  /// 原生行不包含在内（Dart 侧同刻日志仍在正文中）。
  static final RegExp _kNativeDatePrefix = RegExp(r'^\d{2}-\d{2} ');

  /// 原生日志里周期性重复的行（如 MediaButton 长按/短按的 action=0/1 交替，
  /// 真车实测每 ~2 小时一组，30 行原生尾部里 26 行是它）会把当次运行真正
  /// 有价值的原生事件（AudioFocus/MusicWatch/ScreenEvent/Gate 锁门闩）挤到
  /// 末尾甚至挤出窗口。对同 tag 的重复行做「连续折叠」：保留首次出现，
  /// 后续同 tag 行只累计次数，最后统一标注。
  /// 原生日志里周期性重复的行（如 MediaButton 长按/短按的 action=0/1 交替，
  /// 真车实测每 ~2 小时一组，30 行原生尾部里 26 行是它）会把当次运行真正
  /// 有价值的原生事件（AudioFocus/MusicWatch/ScreenEvent/Gate 锁门闩）挤到
  /// 末尾甚至挤出窗口。对同 tag 的连续行折叠：保留**每种不同内容**（去掉
  /// 时间戳后按消息体去重、按首次出现顺序保留），末尾标注折叠次数。
  /// 真车实测 MusicWatch「watch on → watch off → watch on」三行里 watch off
  /// 是唯一有意义的翻转——首尾保留会把它丢掉，故按内容去重而非按位置保留。
  static String _foldNativeRepeats(List<String> lines) {
    if (lines.length < 3) return lines.join('\n');
    final out = <String>[];
    var i = 0;
    while (i < lines.length) {
      final tag = _nativeTagOf(lines[i]);
      if (tag == null) {
        out.add(lines[i]);
        i++;
        continue;
      }
      var j = i + 1;
      while (j < lines.length && _nativeTagOf(lines[j]) == tag) {
        j++;
      }
      final run = lines.sublist(i, j);
      // 消息体 = 行首时间戳与 [Tag] 之后的部分；同内容只留首次出现
      final bodies = <String, int>{};
      final kept = <String>[];
      for (final l in run) {
        final body = _nativeBodyOf(l);
        if (!bodies.containsKey(body)) {
          bodies[body] = 0;
          kept.add(l);
        }
        bodies[body] = bodies[body]! + 1;
      }
      if (kept.length == run.length) {
        // 全部内容互不相同：不折叠（避免误伤正常连续事件）
        out.addAll(run);
      } else if (kept.length == 1) {
        out.add('${kept[0]}（同 tag 连续 ${run.length} 行已折叠）');
      } else {
        out.add('${kept[0]}（同 tag 连续 ${run.length} 行，保留 ${kept.length} 种内容）');
        out.addAll(kept.sublist(1));
      }
      i = j;
    }
    return out.join('\n');
  }

  /// 原生日志的消息体（去掉 "MM-dd HH:mm:ss.SSS [Tag] " 前缀）
  static String _nativeBodyOf(String line) {
    final m = RegExp(r'^\d{2}-\d{2} \S+ \[[^\]]+\] ').firstMatch(line);
    return m == null ? line : line.substring(m.end);
  }
  /// 供单测直接调用折叠算法（生产路径走 _readNativeLogTail 内部调用）
  @visibleForTesting
  static String foldNativeRepeatsForTest(List<String> lines) =>
      _foldNativeRepeats(lines);

  /// 取原生行首的 [Tag]；无标签返回 null
  static String? _nativeTagOf(String line) {
    final m = RegExp(r'^\d{2}-\d{2} \S+ \[([^\]]+)\]').firstMatch(line);
    return m?.group(1);
  }

  Future<String?> _readNativeLogTail([int maxLines = 300]) async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}/abts-native-log.txt');
      if (!await f.exists()) return null;
      final text = (await f.readAsString()).trim();
      if (text.isEmpty) return null;
      final lines = text.split('\n');
      // 以最后一条带日期戳的行的日期为准（通常是最近一次上电当天）
      String? lastDay;
      for (var k = lines.length - 1; k >= 0; k--) {
        if (_kNativeDatePrefix.hasMatch(lines[k])) {
          lastDay = lines[k].substring(0, 5);
          break;
        }
      }
      final picked = lastDay == null
          ? lines
          : lines
                .where(
                  (l) =>
                      _kNativeDatePrefix.hasMatch(l) &&
                      l.startsWith(lastDay!),
                )
                .toList();
      if (picked.isEmpty) return null;
      final trimmed = picked.length > maxLines
          ? picked.sublist(picked.length - maxLines)
          : picked;
      return _foldNativeRepeats(trimmed);
    } catch (_) {
      return null;
    }
  }

  /// 请求存储权限并导出到 Download；返回 ("路径", null) 或 (null, "错误信息")
  Future<(String? path, String? error)> export() async {
    // Android 9 车机（API 28）：WRITE_EXTERNAL_STORAGE 即可
    final status = await Permission.storage.request();
    if (!status.isGranted) {
      return (null, '存储写入权限被拒绝');
    }
    return _writeOut();
  }

  /// 熄火/退出时的静默自动保存（best-effort）：
  /// - 不弹权限请求（熄屏瞬间弹窗会打断流程，没授权过就放弃）
  /// - 成功后清空内存日志，开始新一轮采集
  /// - 返回保存路径，失败返回 null
  Future<String?> autoSave() async {
    if (!_enabled || (_entries.isEmpty && _keyEntries.isEmpty)) return null;
    try {
      final status = await Permission.storage.status;
      if (!status.isGranted) return null;
    } catch (_) {
      return null;
    }
    final (path, err) = await _writeOut();
    if (path != null) {
      _entries.clear();
      _keyEntries.clear();
      // 注意：清空后再记，这条属于新一轮采集
      i('LogCollector', '熄火/退出自动保存成功: $path');
    } else {
      // 注意：_writeOut 失败时不清空，下次手动导出还能救回来
      w('LogCollector', '熄火/退出自动保存失败: $err');
    }
    return path;
  }

  /// 把当前日志写出为 txt（export 与 autoSave 共用）：
  /// 内容 = 关键 buffer 全量 + 普通 buffer 全量 + 原生层日志尾部；
  /// 优先 Download，其次应用外部存储，最后应用私有目录
  Future<(String? path, String? error)> _writeOut() async {
    // 原生层日志（媒体按键/熄火广播——Dart 被冻结/被杀时唯一能落盘的取证）
    final nativeTail = await _readNativeLogTail();
    if (_entries.isEmpty && _keyEntries.isEmpty && nativeTail == null) {
      return (null, '还没有日志可以保存');
    }

    // 双 buffer 合并去重：key 全量 + 普通全量，按 seq（采集顺序）排序
    final seen = <int>{};
    final merged = <_LogEntry>[];
    for (final e in [..._keyEntries, ..._entries]) {
      if (seen.add(e.seq)) merged.add(e);
    }
    merged.sort((a, b) => a.seq.compareTo(b.seq));

    // 现场自证头：真车日志没有 adb，版本/系统/焦点模式只能靠头部自带，
    // 否则事后只能按时间与内容猜版本、猜是不是听书模式
    var focusMode = '未知';
    try {
      final sp = await SharedPreferences.getInstance();
      // 与 BookPlayer._focusMode 的持久化键和默认值一致
      focusMode = sp.getString('audio_focus_mode') ?? 'music';
    } catch (_) {}
    final folded = merged.fold<int>(0, (n, e) => n + e.repeat - 1);

    final buffer = StringBuffer();
    buffer.writeln('=== 阿B听书 日志导出 ===');
    buffer.writeln('App 版本: ${AppMeta.version}');
    buffer.writeln(
      '运行系统: ${Platform.operatingSystemVersion.replaceAll(RegExp(r'\s+'), ' ').trim()}',
    );
    buffer.writeln('音频焦点模式: $focusMode');
    buffer.writeln('导出时间: ${_fmtStamp(DateTime.now())}');
    buffer.writeln(
      '条目数: ${merged.length}（关键 ${_keyEntries.length} + 普通 ${_entries.length} 去重）'
      '${folded > 0 ? '；\n高频重复折叠: $folded 次（同一行末尾标「连续重复 ×N」）' : ''}',
    );
    buffer.writeln();
    for (final e in merged) {
      buffer.writeln(_render(e));
    }

    // 原生层取证：ROM 在熄火/上电瞬间投递的媒体按键、熄屏广播
    if (nativeTail != null) {
      buffer.writeln();
      buffer.writeln('=== 原生层日志（媒体按键/熄屏广播/焦点探测，最近会话；同 tag 连续行已折叠）===');
      buffer.writeln(nativeTail);
    }

    final fname = 'abts-log-${_fileStamp()}.txt';
    try {
      // 优先 Download 目录
      final path = '/storage/emulated/0/Download/$fname';
      final f = File(path);
      await f.writeAsString(buffer.toString());
      _savedFiles.insert(0, fname);
      if (_savedFiles.length > 5) _savedFiles.removeLast();
      return (path, null);
    } catch (_) {
      // 回落：应用外部存储
      try {
        final dir = await getExternalStorageDirectory();
        if (dir != null) {
          final path = '${dir.path}/$fname';
          final f = File(path);
          await f.writeAsString(buffer.toString());
          _savedFiles.insert(0, fname);
          if (_savedFiles.length > 5) _savedFiles.removeLast();
          return (path, null);
        }
      } catch (_) {}
      // 最后兜底：应用私有目录
      try {
        final dir = await getApplicationDocumentsDirectory();
        final path = '${dir.path}/$fname';
        final f = File(path);
        await f.writeAsString(buffer.toString());
        _savedFiles.insert(0, fname);
        if (_savedFiles.length > 5) _savedFiles.removeLast();
        return (path, null);
      } catch (e) {
        return (null, '保存失败: $e');
      }
    }
  }

  // ---------- 记录 ----------

  void v(String source, String msg) => _add('V', source, msg);
  void i(String source, String msg) => _add('I', source, msg);
  void w(String source, String msg) => _add('W', source, msg);
  void e(String source, String msg) => _add('E', source, msg);

  /// 高频重复折叠窗口：连续相同（级别+来源+文案）且距上次出现不超过该间隔，
  /// 合并为同一条并累计次数。v1.4.71 之前 persist 刷屏挤占关键 buffer 的
  /// 教训：源头已修，但日志模块自身也必须有兜底，不依赖每个埋点都克制。
  static const _kFoldGap = Duration(seconds: 5);

  void _add(String level, String source, String msg) {
    if (!_enabled) return;
    final now = DateTime.now();
    final last = _entries.isEmpty ? null : _entries.last;
    if (last != null &&
        last.level == level &&
        last.source == source &&
        last.msg == msg &&
        now.difference(last.lastAt) <= _kFoldGap) {
      // 关键 buffer 与普通 buffer 共享同一对象引用，只改计数即可双侧生效，
      // 不新增条目、不占容量；导出时显示首次时间 + 连续重复次数与末次时间
      last.repeat++;
      last.lastAt = now;
      return;
    }
    final entry = _LogEntry(
      seq: _seq++,
      stamp: _fmtStamp(now),
      level: level,
      source: source,
      msg: msg,
      lastAt: now,
    );
    // 普通 buffer：全部日志，3000 条 FIFO
    if (_entries.length >= _kMaxEntries) {
      _entries.removeAt(0);
    }
    _entries.add(entry);
    // 关键 buffer：W/E 级 + 高价值来源，独立 800 条——
    // 熄火排查的决策链不会被播放期高频普通日志挤掉
    final isKey = level == 'W' || level == 'E' || _keySources.contains(source);
    if (isKey) {
      if (_keyEntries.length >= _kMaxKeyEntries) {
        _keyEntries.removeAt(0);
      }
      _keyEntries.add(entry);
    }
  }

  // ---------- 工具 ----------

  /// 单条日志的导出行（关于页实时预览复用同一格式）；
  /// 折叠过的条目在行尾标出连续重复次数与末次时间，保留时间分布信息
  static String _render(_LogEntry e) =>
      '${e.stamp} [${e._levelLabel}] [${e.source}] ${e.msg}'
      '${e.repeat > 1 ? '（连续重复 ×${e.repeat}，末次 ${_fmtStamp(e.lastAt)}）' : ''}';

  static String _fmtStamp(DateTime dt) {
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    final ms = dt.millisecond.toString().padLeft(3, '0');
    return '$mm-$dd $hh:$mi:$ss.$ms';
  }

  static String _fileStamp() {
    final dt = DateTime.now();
    String p(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${p(dt.month)}${p(dt.day)}-${p(dt.hour)}${p(dt.minute)}${p(dt.second)}';
  }
}

class _LogEntry {
  _LogEntry({
    required this.seq,
    required this.stamp,
    required this.level,
    required this.source,
    required this.msg,
    required this.lastAt,
  });
  final int seq; // 采集顺序，双 buffer 合并导出时排序去重用
  final String stamp; // 首次出现时间（折叠时不变）
  final String level;
  final String source;
  final String msg;

  /// 最近一次出现时间（判断是否仍在同一串高频重复里）
  DateTime lastAt;

  /// 连续重复次数（1 = 未折叠）
  int repeat = 1;

  String get _levelLabel => switch (level) {
    'V' => 'VERBOSE',
    'I' => 'INFO',
    'W' => 'WARN',
    'E' => 'ERROR',
    _ => level,
  };
}
