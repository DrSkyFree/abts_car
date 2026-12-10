import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

/// 侧栏右缘「双线缝带」（已确认的 v6 设计稿）：
/// 两道 1.5dp 竖线（上下各内缩 14dp、圆角端部）夹一道 8dp
/// 左深右浅的渐变缝带——日间灰蓝→月白、夜间深藏蓝→亮蓝高对比。
/// 总宽 = 1.5 + 8 + 1.5 = 11dp。
class SidebarSeam extends StatelessWidget {
  const SidebarSeam({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.isDark;
    return CustomPaint(
      size: const Size(11, double.infinity),
      painter: _SeamPainter(
        line: dark ? const Color(0xFF4A73C9) : const Color(0xFFB4C4DF),
        bandStart: dark ? const Color(0xFF01102E) : const Color(0xFFC9D6EC),
        bandEnd: dark ? const Color(0xFF2E4C8F) : const Color(0xFFEDF2FC),
      ),
    );
  }
}

class _SeamPainter extends CustomPainter {
  final Color line;
  final Color bandStart;
  final Color bandEnd;

  _SeamPainter({
    required this.line,
    required this.bandStart,
    required this.bandEnd,
  });

  static const double _lineWidth = 1.5;
  static const double _bandWidth = 8;
  static const int _inset = 14;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 中缝渐变带：左（贴侧栏）深 → 右（朝内容区）浅
    canvas.drawRect(
      Rect.fromLTWH(_lineWidth, 0, _bandWidth, h),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [bandStart, bandEnd],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );

    // 两道竖线：上下端内缩 14dp，圆角端部
    final linePaint = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = _lineWidth
      ..strokeCap = StrokeCap.round;
    final y0 = _inset.toDouble();
    final y1 = h - _inset;
    canvas.drawLine(
      Offset(_lineWidth / 2, y0),
      Offset(_lineWidth / 2, y1),
      linePaint,
    );
    canvas.drawLine(
      Offset(_lineWidth + _bandWidth + _lineWidth / 2, y0),
      Offset(_lineWidth + _bandWidth + _lineWidth / 2, y1),
      linePaint,
    );
  }

  @override
  bool shouldRepaint(_SeamPainter old) =>
      old.line != line || old.bandStart != bandStart || old.bandEnd != bandEnd;
}
