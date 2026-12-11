import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/display_settings.dart';
import '../core/theme/theme_controller.dart';
import '../widgets/page_scaffold.dart';
import 'display_tuning_page.dart';

/// 外观模式（独立页面）：配色模式 + 使用设备 + 屏幕缩放与边距
class ThemePage extends StatelessWidget {
  const ThemePage({super.key});

  String _label(ThemeMode m) => switch (m) {
    ThemeMode.system => '跟随系统',
    ThemeMode.light => '浅色',
    ThemeMode.dark => '深色',
  };

  String _desc(ThemeMode m) => switch (m) {
    ThemeMode.system => '自动匹配系统深色/浅色外观',
    ThemeMode.light => '明亮配色，适合白天',
    ThemeMode.dark => '深色护眼，适合夜间收听',
  };

  @override
  Widget build(BuildContext context) {
    final tc = ThemeController.instance;
    final ds = DisplaySettings.instance;
    return PageScaffold(
      title: const Text('外观模式'),
      body: AnimatedBuilder(
        animation: Listenable.merge([tc, ds]),
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.only(top: 4, bottom: 32),
            children: [
              _sectionTitle('外观模式'),
              RadioGroup<ThemeMode>(
                groupValue: tc.mode,
                onChanged: (v) {
                  if (v != null) tc.setMode(v);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final m in const [
                      ThemeMode.system,
                      ThemeMode.light,
                      ThemeMode.dark,
                    ])
                      RadioListTile<ThemeMode>(
                        value: m,
                        activeColor: AppTheme.accent,
                        secondary: Icon(switch (m) {
                          ThemeMode.system => Icons.brightness_auto_rounded,
                          ThemeMode.light => Icons.light_mode_rounded,
                          ThemeMode.dark => Icons.dark_mode_rounded,
                        }, color: AppTheme.textSub),
                        title: Text(
                          _label(m),
                          style: TextStyle(
                            fontSize: 14,
                            color: AppTheme.textMain,
                          ),
                        ),
                        subtitle: Text(
                          _desc(m),
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textHint,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              _sectionTitle('使用设备'),
              RadioGroup<DeviceProfile>(
                groupValue: ds.device,
                onChanged: (v) {
                  if (v != null) _pickDevice(context, v);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final d in DeviceProfile.values)
                      RadioListTile<DeviceProfile>(
                        value: d,
                        activeColor: AppTheme.accent,
                        secondary: Icon(
                          d == DeviceProfile.car
                              ? Icons.directions_car_filled_rounded
                              : Icons.smartphone_rounded,
                          color: AppTheme.textSub,
                        ),
                        title: Text(
                          d.label,
                          style: TextStyle(
                            fontSize: 14,
                            color: AppTheme.textMain,
                          ),
                        ),
                        subtitle: Text(
                          d.desc,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textHint,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _sectionTitle('屏幕'),
              // 分辨率智能适配：按屏幕分辨率自动归一化界面密度。
              // 与下方「屏幕缩放与边距调整」互补——适配管分辨率归一化，
              // 滑杆/边距管个人偏好与安全区，叠加合成互不冲突
              SwitchListTile(
                secondary: Icon(
                  Icons.settings_overscan_rounded,
                  color: AppTheme.accent,
                ),
                title: Text(
                  '分辨率智能适配',
                  style: TextStyle(fontSize: 14, color: AppTheme.textMain),
                ),
                subtitle: Text(
                  ds.autoResolution
                      // 开启后展示实时屏幕画像与生效系数，如 "1080P 横屏 16:9 · 1.13×"
                      ? '${ds.profileSummaryFor(MediaQuery.sizeOf(context))}，'
                            '按分辨率与方向归一化界面大小'
                      : '自动按屏幕分辨率与方向归一化界面大小，防止 720p 车机遮挡、'
                            '4K 过小（横屏推荐）',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSub),
                ),
                value: ds.autoResolution,
                activeThumbColor: AppTheme.accent,
                onChanged: (v) => ds.setAutoResolution(v),
              ),
              ListTile(
                leading: Icon(
                  Icons.aspect_ratio_rounded,
                  color: AppTheme.accent,
                ),
                title: Text(
                  '屏幕缩放与边距调整',
                  style: TextStyle(fontSize: 14, color: AppTheme.textMain),
                ),
                subtitle: Text(
                  _summary(ds),
                  style: TextStyle(fontSize: 12, color: AppTheme.textSub),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: AppTheme.textHint,
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const DisplayTuningPage()),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 切换使用设备：切到车机（横屏）时确认后自动关闭并重启应用
  Future<void> _pickDevice(BuildContext context, DeviceProfile d) async {
    final ds = DisplaySettings.instance;
    if (ds.device == d) return;
    final messenger = ScaffoldMessenger.of(context);
    if (d == DeviceProfile.car) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '切换到车机（横屏）',
            style: TextStyle(color: AppTheme.textMain, fontSize: 17),
          ),
          content: Text(
            '将套用横屏布局：宽屏侧栏、字号放大、封面缩小，并自动避开顶部状态栏。\n\n'
            '切换后应用会自动关闭并重启，播放会中断。',
            style: TextStyle(
              color: AppTheme.textSub,
              fontSize: 13,
              height: 1.6,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text('取消', style: TextStyle(color: AppTheme.textSub)),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text(
                '切换并重启',
                style: TextStyle(color: AppTheme.accent),
              ),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await ds.setDevice(DeviceProfile.car);
      messenger.showSnackBar(const SnackBar(content: Text('正在重启以套用横屏布局…')));
      await ds.restartApp();
      return;
    }
    await ds.setDevice(DeviceProfile.phone);
    if (!context.mounted) return;
    messenger.showSnackBar(const SnackBar(content: Text('已切换为竖屏布局')));
  }

  String _summary(DisplaySettings ds) {
    final parts = <String>[
      if (ds.fullscreen) '全屏',
      '缩放 ${(ds.scale * 100).round()}%',
      '字号 ${(ds.textScale * 100).round()}%',
      // 与「外观调节」页同口径：显示滑杆系数（相对设备基准的百分比）
      '封面 ${(ds.coverScaleSlider * 100).round()}%',
    ];
    if (ds.marginTop > 0) parts.add('上边距 ${ds.marginTop.round()}%');
    if (ds.marginBottom > 0) parts.add('下边距 ${ds.marginBottom.round()}%');
    if (ds.marginLeft > 0) parts.add('左边距 ${ds.marginLeft.round()}%');
    if (ds.marginRight > 0) parts.add('右边距 ${ds.marginRight.round()}%');
    return parts.join(' · ');
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: AppTheme.textMain,
        ),
      ),
    );
  }
}
