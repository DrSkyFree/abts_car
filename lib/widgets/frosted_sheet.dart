import 'dart:ui';

import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

/// 磨砂玻璃弹层容器：背景 16px 模糊 + 半透面板 + 顶部高光棱线 + 拖拽把手。
/// 与 MiniPlayer 悬浮胶囊同一套圆角语言：日间白玻璃、夜间深蓝玻璃。
/// 用法：showModalBottomSheet(backgroundColor: Colors.transparent, ...)，
/// builder 里包一层 [FrostedSheet]。
class FrostedSheet extends StatelessWidget {
  final Widget child;

  const FrostedSheet({super.key, required this.child});

  static BorderRadius get _radius =>
      const BorderRadius.vertical(top: Radius.circular(24));

  static Color get _glass => AppTheme.isDark
      ? const Color(0xFF10204A).withValues(alpha: 0.60)
      : Colors.white.withValues(alpha: 0.62);

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: _radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: _glass,
            borderRadius: _radius,
            border: Border(
              top: BorderSide(
                color: AppTheme.isDark
                    ? const Color(0xFF78AAFF).withValues(alpha: 0.25)
                    : Colors.white.withValues(alpha: 0.80),
                width: 1,
              ),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 拖拽把手（showDragHandle 的自绘版，融入玻璃面板）
              Container(
                width: 44,
                height: 4,
                margin: const EdgeInsets.only(top: 10),
                decoration: BoxDecoration(
                  color: AppTheme.textHint.withValues(alpha: 0.50),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}
