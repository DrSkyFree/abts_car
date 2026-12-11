import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/nav/home_tabs.dart';
import '../core/storage/shelf_store.dart';
import '../core/theme/app_theme.dart';
import '../pages/book_detail_page.dart';
import '../player/book_player.dart';
import '../pages/player_page.dart';

/// 书架进度徽标（百分比）
class ShelfProgressBadge extends StatelessWidget {
  final double percent;
  const ShelfProgressBadge({super.key, required this.percent});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppTheme.accent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '${(percent * 100).round()}%',
        style: const TextStyle(fontSize: 11, color: Colors.white),
      ),
    );
  }
}

/// 空态占位（书架 / 收藏 / 最近收听共用）
class EmptyShelfView extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;

  const EmptyShelfView({
    super.key,
    this.title = '书架还是空的',
    this.subtitle = '去「发现」搜索一本喜欢的书吧',
    this.icon = Icons.library_books_outlined,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 72, color: AppTheme.textHint),
          const SizedBox(height: 16),
          Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppTheme.textSub,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: AppTheme.textHint),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: () {
              Navigator.of(context).maybePop();
              HomeTabs.switchTo(1);
            },
            icon: const Icon(Icons.explore_outlined, size: 18),
            label: const Text('去发现'),
          ),
        ],
      ),
    );
  }
}

/// 书架/我的书架 点击：直接进播放页，加载与兜底都在播放页里完成
///
/// 不在这里先等加载结果再跳转——那样没网或加载慢的时候，用户点一下
/// 会对着书架干等。现在立刻跳转，播放页自己显示进度和错误。
/// 长按仍然走移出书架；要进书籍详情可以在播放页点书名。
Future<void> playFromShelf(BuildContext context, ShelfBook sb) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final player = context.read<BookPlayer>();
  final shelf = context.read<ShelfStore>();
  player.flushProgress();

  // 立刻进播放页
  final route = MaterialPageRoute<void>(builder: (_) => const PlayerPage());
  navigator.push(route);

  final r = await player.playBookWithFallback(sb);
  if (!context.mounted) return;

  switch (r) {
    case ShelfPlayOutcome.ok:
      return;

    case ShelfPlayOutcome.bookGone:
      // 网络是通的但内容没了 → 问用户要不要把这本清掉
      final remove = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            '作品已下架',
            style: TextStyle(color: AppTheme.textMain, fontSize: 17),
          ),
          content: Text(
            '《${sb.book.cleanTitle}》在平台上已无法访问（可能被删除或下架），'
            '本地也没有它的离线缓存。\n\n要把这本书移出书架吗？',
            style: TextStyle(
              color: AppTheme.textSub,
              fontSize: 13,
              height: 1.6,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text('仅关闭', style: TextStyle(color: AppTheme.textSub)),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(
                '移出并关闭',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
            ),
          ],
        ),
      );
      if (!context.mounted) return;
      if (remove == true) {
        await shelf.remove(sb.book.bvid);
        if (!context.mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text('已将《${sb.book.cleanTitle}》移出书架')),
        );
      }
      // 只在播放页还留在最上层时关它，避免用户已手动关掉后误关别的页面
      if (route.isCurrent) navigator.pop();
      return;
    case ShelfPlayOutcome.loadFailed:
      // 播放页里已经显示了具体原因（无网络/没有离线缓存），
      // 这里只补一条提示，用户可以直接关掉播放页
      messenger.showSnackBar(
        const SnackBar(
          content: Text('加载失败：请检查网络，或先缓存这本书再离线收听'),
          duration: Duration(seconds: 3),
        ),
      );
      return;
  }
}

/// 书架长按操作层（v7 定稿）：封面右侧 72×116 卡片（宽高比 ≈1:1.6），
/// 间距 4dp 贴近封面；裸图标 + 小字标签、中缝 1px 细线；卡面应用
/// surface 色，图标日间品牌蓝 / 夜间暮色玫（降饱和）。点空白处关闭；
/// 右侧放不下自动翻到封面左侧（边界兜底），上下随封面居中并收在屏内。
void showShelfBookActions(
  BuildContext context,
  ShelfBook sb, {
  required Rect coverRect,
}) {
  final overlay = Overlay.of(context, rootOverlay: true);
  final size = MediaQuery.sizeOf(context);
  // v7 定稿：72×116（宽高比 ≈1:1.6 黄金比例），间距 4dp 贴近封面
  const cardSize = Size(72, 116);
  const gap = 4.0;
  const margin = 12.0;

  // 水平：默认封面右侧放不下时翻到左侧；垂直：与封面居中后收回屏内
  double dx = coverRect.right + gap;
  if (dx + cardSize.width > size.width - margin) {
    dx = coverRect.left - gap - cardSize.width;
  }
  dx = dx.clamp(margin, size.width - margin - cardSize.width);
  final dy = (coverRect.center.dy - cardSize.height / 2).clamp(
    margin,
    size.height - margin - cardSize.height,
  );

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Stack(
      children: [
        // 点击任意空白处关闭
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => entry.remove(),
          ),
        ),
        Positioned(
          left: dx,
          top: dy,
          width: cardSize.width,
          height: cardSize.height,
          child: _BookActionCard(
            onDetail: () {
              entry.remove();
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => BookDetailPage(bvid: sb.book.bvid),
                ),
              );
            },
            onRemove: () {
              entry.remove();
              confirmRemoveFromShelf(context, sb);
            },
          ),
        ),
      ],
    ),
  );
  overlay.insert(entry);
}

/// 长按操作层卡片：两半分栏，裸图标无底色块，中缝 1px 细线
class _BookActionCard extends StatelessWidget {
  final VoidCallback onDetail;
  final VoidCallback onRemove;

  const _BookActionCard({required this.onDetail, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.isDark;
    final iconColor = dark ? const Color(0xFFC4879F) : AppTheme.accent;
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.divider, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.45 : 0.16),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Expanded(
            child: _BookAction(
              icon: Icons.info_outline_rounded,
              label: '书籍详情',
              iconColor: iconColor,
              onTap: onDetail,
            ),
          ),
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(horizontal: 10),
            color: AppTheme.divider,
          ),
          Expanded(
            child: _BookAction(
              icon: Icons.delete_outline_rounded,
              label: '移出书架',
              iconColor: iconColor,
              onTap: onRemove,
            ),
          ),
        ],
      ),
    );
  }
}

class _BookAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color iconColor;
  final VoidCallback onTap;

  const _BookAction({
    required this.icon,
    required this.label,
    required this.iconColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(13),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 24, color: iconColor),
          const SizedBox(height: 4),
          Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textSub)),
        ],
      ),
    );
  }
}

/// 确认后把书移出书架（收听进度一并清除）
Future<void> confirmRemoveFromShelf(BuildContext context, ShelfBook sb) async {
  final shelf = context.read<ShelfStore>();
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(
        '移出书架',
        style: TextStyle(color: AppTheme.textMain, fontSize: 17),
      ),
      content: Text(
        '确定将《${sb.book.cleanTitle}》移出书架吗？\n收听进度也会一并清除。',
        style: TextStyle(color: AppTheme.textSub, fontSize: 13, height: 1.5),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text('取消', style: TextStyle(color: AppTheme.textSub)),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text('移出', style: TextStyle(color: AppTheme.accent)),
        ),
      ],
    ),
  );
  if (ok != true) return;
  await shelf.remove(sb.book.bvid);
  messenger.showSnackBar(
    SnackBar(content: Text('已将《${sb.book.cleanTitle}》移出书架')),
  );
}
