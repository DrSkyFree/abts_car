import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 使用设备：车机（竖屏）/ 车机（横屏）
///
/// - 竖屏：走大屏手机的布局逻辑（底部导航、触屏操作），适用于竖装中控
/// - 横屏：宽屏侧栏布局，预留顶部状态栏空间，字号放大
enum DeviceProfile {
  phone,
  car;

  String get label => switch (this) {
    DeviceProfile.phone => '车机（竖屏）',
    DeviceProfile.car => '车机（横屏）',
  };

  String get desc => switch (this) {
    DeviceProfile.phone => '大屏手机布局，底部导航、触屏操作，适合竖装中控',
    DeviceProfile.car => '宽屏侧栏布局，预留顶部状态栏空间，字号放大',
  };
}

/// 屏幕显示设置：使用设备、整体缩放、字号、封面尺寸与四周边距。
///
/// 车机中控常见问题：系统状态栏/底栏是画在应用之上的覆盖层，应用拿不到
/// `MediaQuery.padding`，于是内容被顶栏压住；同时 1920 宽的大屏按 dp 渲染
/// 会让字显得很小、封面却很大。这里把四周边距（占屏幕百分比）与缩放做成
/// 可调项，由 [main.dart] 的 MaterialApp.builder 统一套用到整棵组件树，
/// 因此改动即时生效。
class DisplaySettings extends ChangeNotifier {
  DisplaySettings._();
  static final DisplaySettings instance = DisplaySettings._();

  static const _channel = MethodChannel('abts/device');

  static const _kDevice = 'display_device';
  static const _kScale = 'display_scale';
  static const _kTextScale = 'display_text_scale';
  static const _kCoverScale = 'display_cover_scale';
  static const _kMarginTop = 'display_margin_top';
  static const _kMarginBottom = 'display_margin_bottom';
  static const _kMarginLeft = 'display_margin_left';
  static const _kMarginRight = 'display_margin_right';
  static const _kFullscreen = 'display_fullscreen';
  static const _kAutoResolution = 'display_auto_resolution';

  /// 旧版封面语义迁移标记：迁移只允许执行一次。
  /// 此前无标记导致每次启动都把存储值再除以 0.85——用户设 120%，
  /// 重启变 141%，表现为「自定义值丢失、恢复到某个固定值」。
  static const _kCoverMigrated = 'display_cover_migrated_v2';

  // 可调范围（界面缩放同时作用于按钮、列表、封面等所有 dp 尺寸）
  static const double minScale = 0.7;
  static const double maxScale = 1.4;
  static const double minTextScale = 0.8;
  static const double maxTextScale = 2.0;
  static const double minCoverScale = 0.5;
  static const double maxCoverScale = 1.5;

  /// 封面尺寸基准：滑杆（50%~150%）在此基准上缩放。
  /// 车机横屏 = 1.53（旧默认 0.85 × 1.8，即 180% 视觉档），手机 = 1.0。
  static const double carCoverBase = 1.53;
  static const double maxMargin = 30;

  // ---- 分辨率智能适配（移植 LMPlayer 方案）----
  // 设计基准：1080p@2x 的逻辑画布 960×540dp。
  // densityScale = clamp(min(宽dp/960, 高dp/540), 0.64, 1.48)，运行时把
  // 任意分辨率/密度归一化到等效画布：720p 元素不至于遮挡、4K 不至于过小。
  static const double adaptBaseW = 960;
  static const double adaptBaseH = 540;
  static const double adaptMinScale = 0.64;
  static const double adaptMaxScale = 1.48;

  // 「缩放」滑杆（0.7~1.4）与智能适配系数（0.64~1.48）互补叠加，
  // 合成后的总缩放再钳制一次，防止两个极值相乘把布局推崩。
  static const double minTotalZoom = 0.45;
  static const double maxTotalZoom = 2.0;

  DeviceProfile _device = DeviceProfile.phone;
  double _scale = 1.0;
  double _textScale = 1.0;
  double _coverScale = 1.0;
  double _marginTop = 0;
  double _marginBottom = 0;
  double _marginLeft = 0;
  double _marginRight = 0;

  /// 全屏模式：隐藏系统状态栏/导航栏（沉浸式），开启后四周边距不再生效
  bool _fullscreen = false;

  /// 分辨率智能适配：按屏幕分辨率自动归一化界面密度（默认关，
  /// 不影响已手动调好布局的用户；开启后与「缩放」滑杆互补叠加）
  bool _autoResolution = false;

  /// 当前实际生效的总缩放（= 缩放滑杆 × 适配系数，合成后钳制）。
  /// 由 DisplayFrame 在每帧 build 时回写，供封面列数等需要把
  /// 逻辑尺寸换算回物理尺寸的地方读取；不触发 notifyListeners。
  /// 未回写前回退为 scale（等价于未启用适配）。
  double? _effectiveZoom;
  double get currentZoom => _effectiveZoom ?? _scale;

  /// 全屏后仍然存在的系统状态栏高度（逻辑像素）。
  ///
  /// 部分车机的状态栏由厂商常驻覆盖层绘制，应用无法隐藏；此时把内容整体
  /// 下移这么多，避免页面顶栏被状态栏图标压住。正常情况下为 0。
  double _systemBarTop = 0;

  DeviceProfile get device => _device;
  bool get isCar => _device == DeviceProfile.car;
  bool get fullscreen => _fullscreen;
  bool get autoResolution => _autoResolution;

  /// 全屏下需要避让的常驻状态栏高度（逻辑像素）
  double get systemBarTop => _systemBarTop;

  /// 整体界面缩放：1.0 为原始尺寸
  double get scale => _scale;

  /// 字号额外缩放（在系统/车机补偿之上再乘一次）
  double get textScale => _textScale;

  /// 封面尺寸有效系数 = 设备基准 × 滑杆系数。
  /// 滑杆（50%~150%，默认 100%）在设备基准上缩放：车机默认 1.53、手机 1.0。
  /// 所有渲染消费方（列数、间距）都用这个有效值。
  double get coverScale =>
      (_device == DeviceProfile.car ? carCoverBase : 1.0) * _coverScale;

  /// 封面尺寸滑杆原始系数（50%~150%，默认 1.0=100%）——设置页展示/调整用
  double get coverScaleSlider => _coverScale;

  // 边距按屏幕宽高的百分比计算
  double get marginTop => _marginTop;
  double get marginBottom => _marginBottom;
  double get marginLeft => _marginLeft;
  double get marginRight => _marginRight;

  /// 全屏模式下四周边距不生效；
  /// 但厂商常驻状态栏无法隐藏时，自动留出它的高度避免内容被压住。
  EdgeInsets insetsFor(Size viewport) {
    if (_fullscreen) {
      return EdgeInsets.only(top: _systemBarTop);
    }
    return EdgeInsets.fromLTRB(
      viewport.width * _marginLeft / 100,
      viewport.height * _marginTop / 100,
      viewport.width * _marginRight / 100,
      viewport.height * _marginBottom / 100,
    );
  }

  bool get hasTuning =>
      _scale != 1.0 ||
      _textScale != 1.0 ||
      _marginTop != 0 ||
      _marginBottom != 0 ||
      _marginLeft != 0 ||
      _marginRight != 0;

  Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    _device = sp.getString(_kDevice) == DeviceProfile.car.name
        ? DeviceProfile.car
        : DeviceProfile.phone;
    _scale = sp.getDouble(_kScale) ?? 1.0;
    _textScale = sp.getDouble(_kTextScale) ?? 1.0;
    _coverScale = sp.getDouble(_kCoverScale) ?? 1.0;
    // 旧版语义迁移（一次性）：存储值曾是「原始系数」（车机默认 0.85），
    // 新语义是「相对设备基准的滑杆系数」。车机端除以旧默认 0.85，
    // 保留用户相对旧默认的调整比例（未调过的 0.85 → 100%；1.3 → 153%→钳 150%）；
    // 手机端基准 1.0，语义不变无需迁移。迁移后落标记，绝不再重复执行。
    if (_device == DeviceProfile.car && sp.getBool(_kCoverMigrated) != true) {
      if (_coverScale != 1.0) {
        _coverScale = (_coverScale / 0.85).clamp(minCoverScale, maxCoverScale);
      }
      await sp.setBool(_kCoverMigrated, true);
    }
    _marginTop = sp.getDouble(_kMarginTop) ?? 0;
    _marginBottom = sp.getDouble(_kMarginBottom) ?? 0;
    _marginLeft = sp.getDouble(_kMarginLeft) ?? 0;
    _marginRight = sp.getDouble(_kMarginRight) ?? 0;
    _fullscreen = sp.getBool(_kFullscreen) ?? false;
    _autoResolution = sp.getBool(_kAutoResolution) ?? false;
    // 启动时把全屏状态同步给原生（沉浸式需要原生侧设置窗口 flag）
    await _applyFullscreen();
  }

  /// 开关全屏：原生隐藏系统状态栏/导航栏，随后持久化
  Future<void> setFullscreen(bool v) async {
    if (_fullscreen == v) return;
    _fullscreen = v;
    notifyListeners();
    await _persist();
    await _applyFullscreen();
  }

  /// 把全屏状态交给原生 `abts/device` 通道处理
  Future<void> _applyFullscreen() async {
    try {
      await _channel.invokeMethod<bool>('setFullscreen', {'on': _fullscreen});
    } catch (_) {
      // 通道不可用时静默降级：界面仍按无边距绘制
      return;
    }
    if (!_fullscreen) {
      _setSystemBarTop(0);
      return;
    }
    // 系统栏隐藏需要一点时间，稍后再确认是否还有无法隐藏的常驻状态栏
    if (Platform.isAndroid) unawaited(_refreshSystemBarTop());
  }

  /// 回到前台时重新确认避让高度（个别车机的常驻状态栏会重新出现）
  Future<void> refreshSystemBarTop() async {
    if (!Platform.isAndroid || !_fullscreen) return;
    unawaited(_refreshSystemBarTop());
  }

  /// 查询全屏后仍可见的状态栏高度；0 表示已被完全隐藏
  Future<void> _refreshSystemBarTop() async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
    try {
      final px = await _channel.invokeMethod<int>('statusBarInset') ?? 0;
      final dpr =
          WidgetsBinding
              .instance
              .platformDispatcher
              .implicitView
              ?.devicePixelRatio ??
          1.0;
      _setSystemBarTop(px <= 0 ? 0 : px / dpr);
    } catch (_) {
      // 通道不可用时按无避让处理
    }
  }

  void _setSystemBarTop(double v) {
    final next = v < 1 ? 0.0 : v;
    if ((next - _systemBarTop).abs() < 0.5) return;
    _systemBarTop = next;
    notifyListeners();
  }

  /// 切换设备并套用该设备的推荐预设（本次优化：选车机后自动重启）
  Future<void> setDevice(DeviceProfile d) async {
    if (_device == d) return;
    _device = d;
    _applyPresetValues(d);
    notifyListeners();
    await _persist();
  }

  /// 把当前设备的推荐值写回（用于「恢复默认」）
  ///
  /// 同时退出全屏：恢复默认应当回到「带边距避让」的常规形态
  Future<void> resetToPreset() async {
    _applyPresetValues(_device);
    _fullscreen = false;
    notifyListeners();
    await _persist();
    await _applyFullscreen();
  }

  void _applyPresetValues(DeviceProfile d) {
    switch (d) {
      case DeviceProfile.phone:
        _scale = 1.0;
        _textScale = 1.0;
        _coverScale = 1.0;
        _marginTop = 0;
        _marginBottom = 0;
        _marginLeft = 0;
        _marginRight = 0;
      case DeviceProfile.car:
        // 顶部留 7% 避开中控状态栏；字号放大，两者独立可调。
        // 封面滑杆默认 100% → 有效系数 = 车机基准 1.53（旧默认 0.85 的 180%）
        _scale = 1.0;
        _textScale = 1.3;
        _coverScale = 1.0;
        _marginTop = 7;
        _marginBottom = 0;
        _marginLeft = 0;
        _marginRight = 0;
    }
  }

  Future<void> setScale(double v) =>
      _set(() => _scale = _clamp(v, minScale, maxScale));
  Future<void> setTextScale(double v) =>
      _set(() => _textScale = _clamp(v, minTextScale, maxTextScale));
  Future<void> setCoverScale(double v) =>
      _set(() => _coverScale = _clamp(v, minCoverScale, maxCoverScale));
  Future<void> setMarginTop(double v) =>
      _set(() => _marginTop = _clamp(v, 0, maxMargin));
  Future<void> setMarginBottom(double v) =>
      _set(() => _marginBottom = _clamp(v, 0, maxMargin));
  Future<void> setMarginLeft(double v) =>
      _set(() => _marginLeft = _clamp(v, 0, maxMargin));
  Future<void> setMarginRight(double v) =>
      _set(() => _marginRight = _clamp(v, 0, maxMargin));

  double _clamp(double v, double min, double max) =>
      double.parse(v.clamp(min, max).toStringAsFixed(2));

  Future<void> _set(VoidCallback change) async {
    change();
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kDevice, _device.name);
    await sp.setDouble(_kScale, _scale);
    await sp.setDouble(_kTextScale, _textScale);
    await sp.setDouble(_kCoverScale, _coverScale);
    await sp.setDouble(_kMarginTop, _marginTop);
    await sp.setDouble(_kMarginBottom, _marginBottom);
    await sp.setDouble(_kMarginLeft, _marginLeft);
    await sp.setDouble(_kMarginRight, _marginRight);
    await sp.setBool(_kFullscreen, _fullscreen);
    await sp.setBool(_kAutoResolution, _autoResolution);
  }

  /// 分辨率智能适配系数：以 960×540dp 设计基准归一化当前屏幕
  /// （min 取更受限的边；钳制 0.64~1.48 保证极端屏不过分畸变）
  double adaptScaleFor(Size physical) {
    if (!_autoResolution) return 1.0;
    final w = physical.width <= 0 ? 1.0 : physical.width;
    final h = physical.height <= 0 ? 1.0 : physical.height;
    return (math.min(
      w / adaptBaseW,
      h / adaptBaseH,
    )).clamp(adaptMinScale, adaptMaxScale).toDouble();
  }

  /// 实际生效的总缩放 = 用户「缩放」滑杆 × 智能适配系数。
  /// 两者互补叠加（滑杆管个人偏好微调，适配管分辨率归一化），
  /// 合成后钳制防冲突。
  double effectiveZoomFor(Size physical) {
    final total = _scale * adaptScaleFor(physical);
    return total.clamp(minTotalZoom, maxTotalZoom).toDouble();
  }

  /// 供 DisplayFrame 每帧回写当前生效缩放（不触发重建，避免构建循环）
  void updateEffectiveZoom(double v) => _effectiveZoom = v;

  /// 清除回写值（测试隔离用：无 DisplayFrame 时回退为 scale）
  void clearEffectiveZoom() => _effectiveZoom = null;

  /// 开关分辨率智能适配（即时生效：DisplayFrame 响应 notifyListeners 重算缩放）
  Future<void> setAutoResolution(bool v) => _set(() => _autoResolution = v);

  /// 关闭进程并重新拉起应用（车机模式切换后让布局彻底重建）
  Future<void> restartApp() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('restart');
    } catch (_) {
      // 通道不可用时静默降级：用户下次手动启动同样生效
    }
  }
}
