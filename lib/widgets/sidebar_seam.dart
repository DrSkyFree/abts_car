import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

/// 侧栏右缘「渐变缝带」（已确认的 v7 定稿）：
/// 两道竖线完全移除（日/夜一致），只保留 8dp 左深右浅的渐变缝带——
/// 日间灰蓝→月白、夜间深藏蓝→亮蓝高对比。
class SidebarSeam extends StatelessWidget {
  const SidebarSeam({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.isDark;
    return CustomPaint(
      size: const Size(8, double.infinity),
      painter: _SeamPainter(
        bandStart: dark ? const Color(0xFF01102E) : const Color(0xFFC9D6EC),
        bandEnd: dark ? const Color(0xFF2E4C8F) : const Color(0xFFEDF2FC),
      ),
    );
  }
}

class _SeamPainter extends CustomPainter {
  final Color bandStart;
  final Color bandEnd;

  _SeamPainter({required this.bandStart, required this.bandEnd});

  @override
  void paint(Canvas canvas, Size size) {
    // 中缝渐变带：左（贴侧栏）深 → 右（朝内容区）浅
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [bandStart, bandEnd],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_SeamPainter old) =>
      old.bandStart != bandStart || old.bandEnd != bandEnd;
}
