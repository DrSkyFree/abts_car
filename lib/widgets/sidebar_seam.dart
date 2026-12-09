import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

/// 侧栏右缘「贴边弧腰缝」（拟物过渡，已确认的 v4 设计稿）：
/// 双弧腰曲线收在贴边 6dp 内，26dp 渐变折面（暗缘→透明）+
/// 1.6dp 半透明高光；无外扩投影，内容区保持干净。
/// 曲线控制点取自设计稿比例（viewBox 26×190），随高度等比缩放。
class SidebarSeam extends StatelessWidget {
  const SidebarSeam({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.isDark;
    return CustomPaint(
      size: const Size(26, double.infinity),
      painter: _SeamPainter(
        edge: dark
            ? Colors.black.withValues(alpha: 0.68)
            : const Color(0xFF182E5A).withValues(alpha: 0.34),
        highlight: dark
            ? const Color(0xFF78AAFF).withValues(alpha: 0.15)
            : Colors.white.withValues(alpha: 0.28),
      ),
    );
  }
}

class _SeamPainter extends CustomPainter {
  final Color edge;
  final Color highlight;

  _SeamPainter({required this.edge, required this.highlight});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final curve = Path()
      ..moveTo(0, 0)
      ..cubicTo(
        w * 5 / 26,
        h * 0.232,
        w * 1.5 / 26,
        h * 0.39,
        w * 3.5 / 26,
        h * 0.5,
      )
      ..cubicTo(w * 5.5 / 26, h * 0.61, w * 1.5 / 26, h * 0.77, 0, h);
    final fill = Path.from(curve)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [edge, edge.withValues(alpha: 0)],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );
    canvas.drawPath(
      curve,
      Paint()
        ..color = highlight
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
  }

  @override
  bool shouldRepaint(_SeamPainter old) =>
      old.edge != edge || old.highlight != highlight;
}
