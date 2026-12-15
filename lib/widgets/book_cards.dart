import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/display_settings.dart';
import '../models/book.dart';
import '../utils/format.dart';
import 'book_cover.dart';

/// 网格列数：手机 3 列；横屏平板/车机随宽度增加（遥控器更好定位）
///
/// 车机大屏的问题正好相反：字太小、封面太大。这里用「物理宽度」判断列数
/// （乘回界面缩放系数），放大整体界面时封面不会跟着暴涨；再叠加用户的
/// 封面尺寸系数，系数越大列数越少、封面越大。
///
/// 另外按可用高度反推一次：字号放大后卡片会被撑高，一屏只剩一行显得很空，
/// 所以保证一屏至少露出约 1.5 行卡片（列数只增不减，有上下限兜底）。
int bookGridColumns(BuildContext context, {double? availableHeight}) {
  final ds = DisplaySettings.instance;
  final size = MediaQuery.sizeOf(context);
  // currentZoom = 用户缩放滑杆 × 分辨率智能适配系数（DisplayFrame 每帧回写）
  final w = size.width * ds.currentZoom / ds.coverScale;

  int cols;
  if (w >= 2400) {
    cols = 10;
  } else if (w >= 2100) {
    cols = 9;
  } else if (w >= 1800) {
    cols = 8;
  } else if (w >= 1400) {
    cols = 7;
  } else if (w >= 1100) {
    cols = 6;
  } else if (w >= 900) {
    cols = 5;
  } else if (w >= 640) {
    cols = 4;
  } else {
    cols = 3;
  }

  // 高度兜底：gridHeight 为网格可见高度（不含页面其他元素时的保守估计）
  const spacing = 12.0;
  const aspect = 0.55; // 与 GridView 的 childAspectRatio 保持一致
  final gridH = availableHeight ?? (size.height - 190);
  if (gridH > 160) {
    final usable = w - 32;
    final targetCardH = gridH / 1.55;
    final targetCardW = targetCardH * aspect;
    final byHeight = ((usable + spacing) / (targetCardW + spacing)).floor();
    cols = math.max(cols, byHeight);
  }
  return cols.clamp(3, 10);
}

/// 封面相关间距的自适应系数：随封面尺寸系数等比缩放（0.7~1.6 倍）。
/// 封面放大间距同步放大保证呼吸感，封面缩小也相应收紧。
double coverGapFactor() =>
    DisplaySettings.instance.coverScale.clamp(0.7, 1.6).toDouble();

/// 网格轴间距（列间）：默认基准 12dp
double bookGridCrossSpacing() => 12.0 * coverGapFactor();

/// 网格主间距（行间）：各页基准略有差异（书架/收藏 16、发现 14）
double bookGridMainSpacing({double base = 16.0}) => base * coverGapFactor();

/// 网格卡片：封面 + 书名 + 作者（书架/发现页通用）
///
/// 旋钮/方向键聚焦时描一圈品牌色外框，车机上能看清当前选中项。
class BookGridItem extends StatefulWidget {
  final Book book;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 长按弹出操作层（v5 定稿）：回调携带封面全局矩形用于锚定弹层，
  /// 非空时优先于 onLongPress（书架：书籍详情/移出书架）。
  final void Function(Rect coverRect)? onLongPressMenu;
  final Widget? badge;

  const BookGridItem({
    super.key,
    required this.book,
    required this.onTap,
    this.onLongPress,
    this.onLongPressMenu,
    this.badge,
  });

  @override
  State<BookGridItem> createState() => _BookGridItemState();
}

class _BookGridItemState extends State<BookGridItem> {
  bool _focused = false;
  final GlobalKey _coverKey = GlobalKey();

  void _handleLongPress() {
    if (widget.onLongPressMenu == null) {
      widget.onLongPress?.call();
      return;
    }
    final rb = _coverKey.currentContext?.findRenderObject() as RenderBox?;
    if (rb == null || !rb.attached) return;
    final rect = rb.localToGlobal(Offset.zero) & rb.size;
    widget.onLongPressMenu!(rect);
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _focused ? AppTheme.accent : Colors.transparent,
          width: 2,
        ),
      ),
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: _handleLongPress,
        onFocusChange: (v) {
          if (mounted && v != _focused) setState(() => _focused = v);
        },
        borderRadius: BorderRadius.circular(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              // 悬浮立体感：三层阴影（远影拉开悬浮落差 + 中影过渡 + 贴边暗晕勾轮廓）。
              // 阴影形状跟随封面不对称圆角（左 3dp / 右 7dp），不再出现直角阴影
              // 探出圆角之外。日间底层亮 → 阴影较深拉开对比；夜间底层暗 → 提高
              // 不透明度、收紧模糊，避免糊成一片黑，同时保持边缘清晰可辨。
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(3),
                    bottomLeft: Radius.circular(3),
                    topRight: Radius.circular(7),
                    bottomRight: Radius.circular(7),
                  ),
                  boxShadow: [
                    // 远影：偏移大、模糊大 → 封面明显浮起
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: AppTheme.isDark ? 0.59 : 0.33,
                      ),
                      blurRadius: AppTheme.isDark ? 16 : 22,
                      offset: const Offset(0, 8),
                      spreadRadius: AppTheme.isDark ? -2 : -1,
                    ),
                    // 中影：衔接远影与贴边暗晕
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: AppTheme.isDark ? 0.47 : 0.24,
                      ),
                      blurRadius: AppTheme.isDark ? 8 : 10,
                      offset: const Offset(0, 3),
                      spreadRadius: AppTheme.isDark ? -1 : 0,
                    ),
                    // 贴边暗晕：紧贴书缘，勾出书籍边缘轮廓（日夜均可辨）
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: AppTheme.isDark ? 0.59 : 0.35,
                      ),
                      blurRadius: 5,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: Stack(
                  key: _coverKey,
                  clipBehavior: Clip.none,
                  children: [
                    // 封面本体：占满整个封面区域，不做右侧开口；
                    // 不对称圆角暗示书脊方向在左，边缘光影用 CustomPaint
                    Positioned.fill(
                      child: ClipRRect(
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(3),
                          bottomLeft: Radius.circular(3),
                          topRight: Radius.circular(7),
                          bottomRight: Radius.circular(7),
                        ),
                        child: Stack(
                          // 必须 expand：loose fit 下封面图按原始宽高比只占
                          // 顶部，下半截露出灰色占位（实车截图 bug）
                          fit: StackFit.expand,
                          children: [
                            BookCover(
                              url: book.pic,
                              borderRadius: BorderRadius.zero,
                              // 立体封面 fill 拉伸填满：按封面区域当前宽高比
                              // 决定拉伸方向（区域偏扁→上下拉伸补齐、区域偏
                              // 窄→左右拉伸补齐），不裁剪、无底色；区域尺寸
                              // 随界面缩放与封面缩放设置联动
                              fit: BoxFit.fill,
                            ),
                            CustomPaint(painter: _BookEdgeShadePainter()),
                          ],
                        ),
                      ),
                    ),
                    // 进度角标（保持原位）
                    if (widget.badge != null)
                      Positioned(bottom: 6, right: 6, child: widget.badge!),
                  ],
                ),
              ),
            ),
            // 封面-文字、标题-作者间距随封面尺寸系数自适应（8~12 / 4~6）
            SizedBox(height: (8.0 * coverGapFactor()).clamp(8.0, 12.0)),
            Text(
              book.cleanTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: AppTheme.textMain,
                // 深色/浅色主题下都压一层极淡的阴影，保证在壁纸、渐变底上也能看清
                shadows: [
                  Shadow(
                    color: Colors.black.withValues(
                      alpha: AppTheme.isDark ? 0.5 : 0.14,
                    ),
                    blurRadius: 3,
                  ),
                ],
              ),
            ),
            SizedBox(height: (8.0 * coverGapFactor()).clamp(8.0, 12.0)),
            Text(
              book.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: AppTheme.textMain.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 列表行：横向封面 + 信息（搜索/书架详情列表）
///
/// 同样带焦点描边，遥控器上下移动时高亮可见。
class BookListTile extends StatefulWidget {
  final Book book;
  final VoidCallback onTap;
  final String? subtitle;
  final String? trailing;

  const BookListTile({
    super.key,
    required this.book,
    required this.onTap,
    this.subtitle,
    this.trailing,
  });

  @override
  State<BookListTile> createState() => _BookListTileState();
}

class _BookListTileState extends State<BookListTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _focused ? AppTheme.accent : Colors.transparent,
          width: 2,
        ),
      ),
      child: InkWell(
        onTap: widget.onTap,
        onFocusChange: (v) {
          if (mounted && v != _focused) setState(() => _focused = v);
        },
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              BookCover(url: book.pic, width: 96, height: 60),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.cleanTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textMain,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(
                          book.pages > 1
                              ? Icons.library_books_outlined
                              : Icons.menu_book_outlined,
                          size: 14,
                          color: AppTheme.textSub,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          widget.subtitle ??
                              '${book.pages} 章 · ${book.durationText}',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSub,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (widget.trailing != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    widget.trailing!,
                    style: TextStyle(fontSize: 12, color: AppTheme.textSub),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 封面边缘光影：柔和渐变过渡，不做硬线条（v1.4.65 收敛）。
///
/// - 左/上边缘 2dp 白色渐变高光（光照来自左上，柔和过渡）
/// - 右/下边缘 2~3dp 黑色渐变暗晕（厚度暗示，与外层投影衔接）
class _BookEdgeShadePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    // 左缘高光：白 0.18 → 0 的 2dp 渐变
    final leftHi = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Colors.white.withValues(alpha: 0.18),
          Colors.white.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, 2, size.height))
      ..style = PaintingStyle.fill;
    canvas.drawRect(Rect.fromLTWH(0, 0, 2, size.height), leftHi);

    // 顶缘高光：同款横向渐变
    final topHi = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.18),
          Colors.white.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, 2))
      ..style = PaintingStyle.fill;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, 2), topHi);

    // 右缘暗晕：黑 0 → 0.30 的 2dp 渐变（衔接书口厚度）
    final rightShade = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Colors.black.withValues(alpha: 0),
          Colors.black.withValues(alpha: 0.30),
        ],
      ).createShader(Rect.fromLTWH(size.width - 2, 0, 2, size.height))
      ..style = PaintingStyle.fill;
    canvas.drawRect(
      Rect.fromLTWH(size.width - 2, 0, 2, size.height),
      rightShade,
    );

    // 底缘暗晕：黑 0 → 0.30 的 3dp 渐变
    final bottomPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.black.withValues(alpha: 0),
          Colors.black.withValues(alpha: 0.30),
        ],
      ).createShader(Rect.fromLTWH(0, size.height - 3, size.width, 3))
      ..style = PaintingStyle.fill;
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - 3, size.width, 3),
      bottomPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 播放量标签（放在封面角落）
class PlayBadge extends StatelessWidget {
  final int play;
  const PlayBadge({super.key, required this.play});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.play_arrow_rounded, size: 12, color: Colors.white),
          Text(
            Fmt.count(play),
            style: const TextStyle(fontSize: 10, color: Colors.white),
          ),
        ],
      ),
    );
  }
}
