import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/display_settings.dart';
import '../core/theme/wide_mode.dart';
import '../widgets/page_scaffold.dart';

/// 屏幕缩放与边距调整（参考车机版常见做法）
///
/// 每一项点一下即时生效：缩放/字号/封面尺寸改的是全局渲染参数，
/// 四周边距按屏幕百分比留白，用来避开被车机状态栏 / 底栏压住的区域。
class DisplayTuningPage extends StatelessWidget {
  const DisplayTuningPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ds = DisplaySettings.instance;
    return PageScaffold(
      title: const Text('屏幕缩放与边距调整'),
      body: AnimatedBuilder(
        animation: ds,
        builder: (context, _) {
          final wide = WideMode.useWideLayout(context);
          // 全屏时系统栏已隐藏，四周边距不再生效，对应控件置灰
          final marginEnabled = !ds.fullscreen;
          final scaleGroup = <Widget>[
            _Stepper(
              label: '缩放',
              value: _pct(ds.scale),
              onMinus: ds.scale > DisplaySettings.minScale
                  ? () => ds.setScale(ds.scale - 0.05)
                  : null,
              onPlus: ds.scale < DisplaySettings.maxScale
                  ? () => ds.setScale(ds.scale + 0.05)
                  : null,
            ),
            _Stepper(
              label: '字号',
              value: _pct(ds.textScale),
              onMinus: ds.textScale > DisplaySettings.minTextScale
                  ? () => ds.setTextScale(ds.textScale - 0.05)
                  : null,
              onPlus: ds.textScale < DisplaySettings.maxTextScale
                  ? () => ds.setTextScale(ds.textScale + 0.05)
                  : null,
            ),
            _Stepper(
              label: '封面尺寸',
              // 滑杆是相对设备基准（车机 1.53 / 手机 1.0）的百分比，默认 100%
              value: _pct(ds.coverScaleSlider),
              onMinus: ds.coverScaleSlider > DisplaySettings.minCoverScale
                  ? () => ds.setCoverScale(ds.coverScaleSlider - 0.05)
                  : null,
              onPlus: ds.coverScaleSlider < DisplaySettings.maxCoverScale
                  ? () => ds.setCoverScale(ds.coverScaleSlider + 0.05)
                  : null,
            ),
          ];
          final marginGroup = <Widget>[
            if (!marginEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Text(
                  '全屏模式下四周边距不可调；若车机状态栏无法隐藏，会自动下移避让',
                  style: TextStyle(fontSize: 12, color: AppTheme.textHint),
                ),
              ),
            _Stepper(
              label: '屏幕上边距',
              value: _pctInt(ds.marginTop),
              onMinus: marginEnabled && ds.marginTop > 0
                  ? () => ds.setMarginTop(ds.marginTop - 1)
                  : null,
              onPlus: marginEnabled && ds.marginTop < DisplaySettings.maxMargin
                  ? () => ds.setMarginTop(ds.marginTop + 1)
                  : null,
            ),
            _Stepper(
              label: '屏幕下边距',
              value: _pctInt(ds.marginBottom),
              onMinus: marginEnabled && ds.marginBottom > 0
                  ? () => ds.setMarginBottom(ds.marginBottom - 1)
                  : null,
              onPlus:
                  marginEnabled && ds.marginBottom < DisplaySettings.maxMargin
                  ? () => ds.setMarginBottom(ds.marginBottom + 1)
                  : null,
            ),
            _Stepper(
              label: '屏幕左边距',
              value: _pctInt(ds.marginLeft),
              onMinus: marginEnabled && ds.marginLeft > 0
                  ? () => ds.setMarginLeft(ds.marginLeft - 1)
                  : null,
              onPlus: marginEnabled && ds.marginLeft < DisplaySettings.maxMargin
                  ? () => ds.setMarginLeft(ds.marginLeft + 1)
                  : null,
            ),
            _Stepper(
              label: '屏幕右边距',
              value: _pctInt(ds.marginRight),
              onMinus: marginEnabled && ds.marginRight > 0
                  ? () => ds.setMarginRight(ds.marginRight - 1)
                  : null,
              onPlus:
                  marginEnabled && ds.marginRight < DisplaySettings.maxMargin
                  ? () => ds.setMarginRight(ds.marginRight + 1)
                  : null,
            ),
          ];

          final content = wide
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                 children: [
                   _fullscreenTile(ds),
                    const RendererSwitch(),
                   const SizedBox(height: 2),
                   _note(),
                    const SizedBox(height: 4),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: scaleGroup,
                            ),
                          ),
                          Expanded(
                            child: Opacity(
                              opacity: marginEnabled ? 1 : 0.4,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: marginGroup,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // 恢复默认：放在右下角并做成强调色实心按钮，车机上更醒目
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 20, 10),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _resetButton(ds),
                      ),
                    ),
                  ],
                )
              : ListView(
                  padding: const EdgeInsets.only(top: 4, bottom: 24),
                  children: [
                    _fullscreenTile(ds),
                    const SizedBox(height: 4),
                    _note(),
                    const SizedBox(height: 4),
                    ...scaleGroup,
                    const SizedBox(height: 8),
                    Opacity(
                      opacity: marginEnabled ? 1 : 0.4,
                      child: Column(children: marginGroup),
                    ),
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.only(right: 16),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _resetButton(ds),
                      ),
                    ),
                  ],
                );

          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: content,
          );
        },
      ),
    );
  }

  static String _pct(double v) => '${(v * 100).round()}%';
  static String _pctInt(double v) => '${v.round()}%';

  /// 恢复默认：强调色实心按钮，放在右下角，车机上更醒目
  Widget _resetButton(DisplaySettings ds) {
    return FilledButton.icon(
      onPressed: () => ds.resetToPreset(),
      style: FilledButton.styleFrom(
        backgroundColor: AppTheme.accent,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 15),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: const Icon(Icons.restart_alt_rounded, size: 26),
      label: const Text('恢复默认'),
    );
  }

  /// 全屏开关：隐藏系统状态栏/导航栏，内容铺满整屏
  Widget _fullscreenTile(DisplaySettings ds) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        child: SwitchListTile(
          value: ds.fullscreen,
          onChanged: (v) => ds.setFullscreen(v),
          activeThumbColor: AppTheme.accent,
          secondary: Icon(Icons.fullscreen_rounded, color: AppTheme.accent),
          title: Text(
            '全屏模式',
            style: TextStyle(fontSize: 14, color: AppTheme.textMain),
          ),
          subtitle: Text(
            '隐藏系统状态栏 / 导航栏，全屏期间自动重复套用防止被车机改回去；'
            '状态栏实在无法隐藏时会自动下移内容避让。开启后四周边距不可调',
            style: TextStyle(fontSize: 12, color: AppTheme.textSub),
          ),
        ),
      ),
    );
  }

  Widget _note() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.divider),
        ),
        child: Text(
          '请注意！这里的功能属于特殊适配操作。\n'
          '· 调得太大或太小可能导致页面显示异常，右下角的「恢复默认」可一键还原。\n'
          '· 车机顶部状态栏压住内容时，把「屏幕上边距」调到 6%~10% 即可避开；\n'
          '  若状态栏是系统覆盖层、边距也压不住，打开上面的「全屏模式」。\n'
          '· 设置即时生效，无需重启应用。',
          style: TextStyle(fontSize: 12, color: AppTheme.textSub, height: 1.6),
        ),
      ),
    );
  }
}

/// 渲染后端切换（Impeller / Skia）
///
/// 供车机实测后按需启用：部分 Android 9 车机 GPU 驱动与 Impeller(Vulkan)
/// 兼容性不佳，表现为首帧黑屏 / 着色器编译失败 / 滚动掉帧。
/// 切换后需重启 App 生效（渲染后端在引擎创建时固定，运行期不可切）。
class RendererSwitch extends StatelessWidget {
  const RendererSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    final ds = DisplaySettings.instance;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        child: SwitchListTile(
          value: ds.disableImpeller,
          onChanged: (v) async {
            await ds.setDisableImpeller(v);
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  v
                      ? '已切换为 Skia 渲染，重启 App 后生效'
                      : '已切换为 Impeller 渲染，重启 App 后生效',
                ),
              ),
            );
          },
          activeThumbColor: AppTheme.accent,
          secondary: Icon(Icons.speed_rounded, color: AppTheme.accent),
          title: Text(
            '关闭 Impeller（Skia 渲染）',
            style: TextStyle(fontSize: 14, color: AppTheme.textMain),
          ),
          subtitle: Text(
            '部分车机 GPU 驱动与 Impeller 兼容性不佳（黑屏 / 掉帧）。'
            '若车机上出现界面异常可打开此项并重启应用；正常则保持关闭',
            style: TextStyle(fontSize: 12, color: AppTheme.textSub),
          ),
        ),
      ),
    );
  }
}

/// 一行「标签 + ─ 数值 ＋」调节器
class _Stepper extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  const _Stepper({
    required this.label,
    required this.value,
    this.onMinus,
    this.onPlus,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 15, color: AppTheme.textMain),
            ),
          ),
          _StepButton(icon: Icons.remove_rounded, onTap: onMinus),
          SizedBox(
            width: 64,
            child: Center(
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textMain,
                ),
              ),
            ),
          ),
          _StepButton(icon: Icons.add_rounded, onTap: onPlus),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;

  const _StepButton({required this.icon, this.onTap});

  @override
  Widget build(BuildContext context) {
    return IconButton.outlined(
      onPressed: onTap,
      icon: Icon(icon, size: 20),
      tooltip: icon == Icons.add_rounded ? '增大' : '减小',
    );
  }
}
