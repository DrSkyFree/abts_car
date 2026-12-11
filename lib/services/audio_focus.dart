import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'log_collector.dart';

/// Android 音频焦点（走 MainActivity 原生通道）：
/// 播放时抢占焦点（让其他音乐 App 暂停）；
/// 被来电等暂时打断时通知深压音量/暂停，打断结束后通知恢复。
class AudioFocus {
  AudioFocus._();
  static final AudioFocus instance = AudioFocus._();

  static const _method = MethodChannel('abts/audio_focus');
  static const _events = EventChannel('abts/audio_focus_events');

  StreamSubscription<dynamic>? _sub;

  /// 被永久抢占（其他播放器开始播放）：应暂停且不自动恢复
  void Function()? onFocusLost;

  /// 被暂时打断（来电等）：应暂停并等待恢复
  void Function()? onFocusInterrupted;

  /// 短暂闪避（导航/提示音）：只需压低音量，不中断播放
  void Function()? onFocusDucked;

  /// 打断结束、重新拿到焦点：应恢复音量并续播
  void Function()? onFocusGained;

  /// 来电开始（响铃/接听）：听书模式立即暂停
  void Function()? onCallStarted;

  /// 来电结束（挂断/未接）：听书模式恢复播放
  void Function()? onCallEnded;

  /// 轮询探测：音乐流由活跃变中断（车机语音助手不走音频焦点的兜底）
  void Function()? onMusicInactive;

  /// 轮询探测：音乐流恢复活跃
  void Function()? onMusicActive;

  /// 原生探测：有设备开麦（语音助手监听阶段）——听书模式暂停
  void Function()? onMicActive;

  /// 原生探测：开麦结束且防抖 8s 无新录音（助手退出监听）——听书模式续播
  void Function()? onMicIdle;

  /// 原生探测：助手 TTS 播放流活跃（usage=ASSISTANT）——听书模式暂停。
  /// 12-09 日志实锤：助手监听阶段不切音乐流、录音会话被常驻唤醒服务全天占用
  /// （mic 检测恒 busy 失效），TTS 播放流是唯一可靠信号
  void Function()? onAssistantActive;

  /// 原生探测：助手 TTS 静默连续 10s（逐句间隙不误报）——听书模式续播
  void Function()? onAssistantIdle;

  /// 原生探测：导航播报流活跃（usage=NAVIGATION_GUIDANCE）——压低音量继续播放。
  /// 12-10 日志实锤：长安导航播报以 MAY_DUCK 抢焦点，被 duck 方收不到任何
  /// 焦点事件，播报结束才补发 GAIN——焦点事件对播报全程失明，只能靠 usage 探测
  void Function()? onNavigationActive;

  /// 原生探测：导航播报静默连续 3s——还原被压低的音量
  void Function()? onNavigationIdle;

  bool get _isAndroid => Platform.isAndroid;

  /// 订阅焦点事件（与来电事件共用同一通道）
  void start() {
    if (_sub != null) return;
    _sub = _events.receiveBroadcastStream().listen((e) {
      switch (e) {
        case 'lost':
          LogCollector.instance.i('AudioFocus', 'lost（其他播放器永久抢占）');
          onFocusLost?.call();
        case 'interrupted':
          LogCollector.instance.i('AudioFocus', 'interrupted（TRANSIENT 临时打断）');
          onFocusInterrupted?.call();
        case 'ducked':
          LogCollector.instance.i('AudioFocus', 'ducked（CAN_DUCK 闪避音量）');
          onFocusDucked?.call();
        case 'gained':
          LogCollector.instance.i('AudioFocus', 'gained（焦点恢复）');
          onFocusGained?.call();
        case 'callStarted':
          LogCollector.instance.i('AudioFocus', 'callStarted（来电）');
          onCallStarted?.call();
        case 'callEnded':
          LogCollector.instance.i('AudioFocus', 'callEnded（来电结束）');
          onCallEnded?.call();
        case 'musicInactive':
          LogCollector.instance.i('AudioFocus', 'musicInactive（轮询：音乐流中断）');
          onMusicInactive?.call();
        case 'musicActive':
          LogCollector.instance.i('AudioFocus', 'musicActive（轮询：音乐流恢复）');
          onMusicActive?.call();
        case 'micActive':
          LogCollector.instance.i('AudioFocus', 'micActive（探测：设备开麦，助手监听中）');
          onMicActive?.call();
        case 'micIdle':
          LogCollector.instance.i(
            'AudioFocus',
            'micIdle（探测：闭麦防抖 8s 完成，助手已退出监听）',
          );
          onMicIdle?.call();
        case 'assistantActive':
          LogCollector.instance.i(
            'AudioFocus',
            'assistantActive（探测：助手 TTS 播放中）',
          );
          onAssistantActive?.call();
        case 'assistantIdle':
          LogCollector.instance.i(
            'AudioFocus',
            'assistantIdle（探测：助手 TTS 静默 10s）',
          );
          onAssistantIdle?.call();
        case 'navigationActive':
          LogCollector.instance.i(
            'AudioFocus',
            'navigationActive（探测：导航播报 usage=NAVIGATION）',
          );
          onNavigationActive?.call();
        case 'navigationIdle':
          LogCollector.instance.i('AudioFocus', 'navigationIdle（探测：导航播报静默 3s）');
          onNavigationIdle?.call();
        default:
          // 语音/媒体广播取证事件（broadcast:xxx）与其余未知事件
          LogCollector.instance.i('AudioFocus', '原生事件 $e');
      }
    });
  }

  /// 请求焦点（mode: music=音乐 / listen=听书，听书不闪避、系统对其发 TRANSIENT）
  /// 成功返回 true；非 Android 或通道不可用时放行
  Future<bool> request({String mode = 'music'}) async {
    if (!_isAndroid) return true;
    try {
      return await _method.invokeMethod<bool>('request', {'mode': mode}) ??
          false;
    } catch (_) {
      return true;
    }
  }

  /// 当前通话状态：idle / ringing / offhook；无权限或查询失败返回 idle
  Future<String> getCallState() async {
    if (!_isAndroid) return 'idle';
    try {
      return await _method.invokeMethod<String>('getCallState') ?? 'idle';
    } catch (_) {
      return 'idle';
    }
  }

  /// 注册来电状态监听（听书模式来电暂停/挂断恢复）
  Future<void> registerPhoneListener() async {
    if (!_isAndroid) return;
    try {
      await _method.invokeMethod<void>('registerPhoneListener');
    } catch (_) {}
  }

  /// 开关音乐流活跃轮询（isMusicActive watch，原生每秒探测、
  /// 连续 2 次确认迁移后推 musicActive/musicInactive 事件）
  Future<void> setMusicWatch(bool on) async {
    if (!_isAndroid) return;
    try {
      await _method.invokeMethod<void>('setMusicWatch', {'on': on});
    } catch (_) {}
  }

  /// 当前音乐流是否活跃（缓冲瞬断复查用）
  Future<bool> isMusicActive() async {
    if (!_isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('isMusicActive') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> abandon() async {
    if (!_isAndroid) return;
    try {
      await _method.invokeMethod<void>('abandon');
    } catch (_) {}
  }
}
