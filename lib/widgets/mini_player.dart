import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/wide_mode.dart';
import '../pages/book_detail_page.dart';
import '../pages/player_page.dart';
import '../player/book_player.dart';
import 'marquee_text.dart';

/// 底部迷你播放条：悬浮胶囊形态
///
/// - 宽屏形态（车机/平板/手机横屏）：宽取内容区 61.8%（黄金比）、横向居中、
///   底部悬浮 12px；
/// - 竖屏窄形态：左右 12px 边距、距底导航上沿 10px；
/// - 胶囊高 92，明显大于播放按钮外围直径（62 按钮 + 光晕 ≈76），上下留足
///   呼吸空间，避免「刚刚框住」的局促感；
/// - 明暗双模式：浅色补一圈极淡描边保证白胶囊在浅底上的边界辨识度，
///   深色靠阴影分层；按钮光晕浅色下减弱，可见但不刺眼。
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<BookPlayer>();
    if (!player.loaded || player.book == null) {
      return const SizedBox.shrink();
    }

    final chapter = player.currentChapter;
    final titleStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      color: AppTheme.textMain,
    );
    final subStyle = TextStyle(fontSize: 12.5, color: AppTheme.textSub);

    const capsuleH = 92.0;
    final bar = Material(
      color: Colors.transparent,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () {
          Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const PlayerPage()));
        },
        child: Container(
          height: capsuleH,
          decoration: BoxDecoration(
            color: AppTheme.floatSurface,
            borderRadius: BorderRadius.circular(capsuleH / 2),
            // 日间：淡描边保证强阳光下轮廓清晰；夜间去掉硬线，
            // 改用贴边软光圈与外层光晕自然衔接，看不出描边分界
            border: AppTheme.isDark
                ? null
                : Border.all(color: AppTheme.divider, width: 0.6),
            boxShadow: AppTheme.isDark
                ? [
                    // 贴边软光圈：blur 逐层增大、alpha 逐层衰减，边缘平滑溶出
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.36),
                      blurRadius: 8,
                    ),
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.28),
                      blurRadius: 20,
                    ),
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.20),
                      blurRadius: 42,
                    ),
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.12),
                      blurRadius: 80,
                    ),
                    // 底部双层下坠影：离地悬浮感
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.55),
                      blurRadius: 36,
                      offset: const Offset(0, 14),
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.09),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.16),
                      blurRadius: 12,
                    ),
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.11),
                      blurRadius: 26,
                    ),
                    BoxShadow(
                      color: AppTheme.accent.withValues(alpha: 0.07),
                      blurRadius: 48,
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 36,
                      offset: const Offset(0, 16),
                    ),
                  ],
          ),
          padding: const EdgeInsets.fromLTRB(16, 15, 18, 15),
          child: Row(
            children: [
              // 主驾在左：播放/暂停放最左侧，伸手就能按到
              _MiniPlayButton(player: player),
              // 按钮与文字之间留出足够呼吸感
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MarqueeText(player.book!.cleanTitle, style: titleStyle),
                    if (chapter != null) ...[
                      const SizedBox(height: 3),
                      MarqueeText(
                        '第 ${chapter.page} 章 · ${chapter.part}',
                        style: subStyle,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              // 目录入口：箭头加大到可视 34 / 点击区 48（车机触控规范），
              // 点击跳书籍详情页的章节目录，胶囊本体仍进播放页
              SizedBox(
                width: 48,
                height: 48,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () {
                    final bvid = player.book!.bvid;
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BookDetailPage(bvid: bvid),
                      ),
                    );
                  },
                  child: Icon(
                    Icons.keyboard_arrow_up_rounded,
                    size: 40,
                    color: AppTheme.textSub,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (WideMode.useWideLayout(context)) {
      // 宽屏：黄金比宽度 + 横向居中 + 底部悬浮 12px
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Center(
          child: FractionallySizedBox(widthFactor: 0.618, child: bar),
        ),
      );
    }
    // 竖屏窄形态：左右 12px 边距、距底导航上沿 10px
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: bar,
    );
  }
}

/// 播放/暂停：强调色实心圆按钮，车机上易辨认、易点中
class _MiniPlayButton extends StatelessWidget {
  final BookPlayer player;
  const _MiniPlayButton({required this.player});

  @override
  Widget build(BuildContext context) {
    final loading = player.loading;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: loading ? null : player.togglePlay,
        child: Container(
          width: 62,
          height: 62,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                AppTheme.accent,
                Color.lerp(AppTheme.accent, Colors.black, 0.26)!,
              ],
            ),
            // 光晕：夜间更明显（深底上氛围光），日间减弱避免刺眼
            boxShadow: [
              BoxShadow(
                color: AppTheme.accent.withValues(
                  alpha: AppTheme.isDark ? 0.40 : 0.22,
                ),
                blurRadius: 18,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: loading
              ? const Padding(
                  padding: EdgeInsets.all(19),
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white,
                  ),
                )
              : Icon(
                  player.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 40,
                ),
        ),
      ),
    );
  }
}
