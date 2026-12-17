import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/storage/bookmark_store.dart';
import '../core/storage/shelf_store.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/display_settings.dart';
import '../core/theme/wide_mode.dart';
import '../models/book.dart';
import '../models/chapter.dart';
import '../player/book_player.dart';
import '../services/cover_palette.dart';
import '../utils/format.dart';
import '../widgets/book_cover.dart';
import 'book_detail_page.dart';
import 'cache_sheet.dart';

/// 全屏播放页（PiliPlus 风格）
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  double _dragValue = -1;

  /// 播放键是否持有遥控器/键盘焦点（遥控端画描边提示）
  bool _playFocused = false;

  /// 左侧内容块（标题 → 睡眠定时）实测高度：右侧圆形封面的直径与它一致，
  /// 因此调整左侧行距时封面会自动跟着变大变小
  final GlobalKey _leftBlockKey = GlobalKey();
  double? _leftBlockHeight;

  void _measureLeftBlock() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box =
          _leftBlockKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final h = box.size.height;
      if (h <= 0) return;
      final old = _leftBlockHeight;
      if (old == null || (h - old).abs() > 0.5) {
        setState(() => _leftBlockHeight = h);
      }
    });
  }

  /// 提前抓住播放器引用：在 dispose() 里再 context.read 会触发
  /// provider 的「查找已失活 widget 的祖先」断言。
  BookPlayer? _playerRef;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playerRef = context.read<BookPlayer>();
  }

  @override
  void dispose() {
    _playerRef?.flushProgress();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<BookPlayer>();

    if (player.book == null || !player.loaded) {
      return Scaffold(
        backgroundColor: AppTheme.bg,
        appBar: AppBar(
          title: const Text('播放'),
          leading: IconButton(
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 42),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
        body: Center(
          child: player.loading
              ? CircularProgressIndicator(color: AppTheme.accent)
              : Text(
                  player.error ?? '尚未播放任何内容',
                  style: TextStyle(fontSize: 13, color: AppTheme.textSub),
                ),
        ),
      );
    }

    final book = player.book!;
    final chapter = player.currentChapter;

    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: Stack(
        children: [
          // 背景模糊封面
          Positioned.fill(
            child: book.pic.isEmpty
                ? Container(color: AppTheme.surface)
                : Image.network(
                    Book.normalizePic(book.pic),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        Container(color: AppTheme.surface),
                  ),
          ),
          Positioned.fill(
            child: BackdropFilter(
              filter: _playerBlur,
              child: DecoratedBox(
                decoration: BoxDecoration(color: AppTheme.scrim),
              ),
            ),
          ),
          // 透明 Material：让下方各 InkWell/IconButton 的焦点水波画在封面
          // 蒙层之上，否则会被背景 Stack 的不透明图层盖住（聚焦时看不见）
          Material(
            type: MaterialType.transparency,
            child: SafeArea(child: _buildMain(player, book, chapter)),
          ),
        ],
      ),
    );
  }

  /// 主内容：竖屏（手机）保持单列；横屏（平板/车机）左右分栏——
  /// 左侧大封面，右侧标题 + 进度 + 控制，充分利用宽幅空间。
  Widget _buildMain(BookPlayer player, Book book, Chapter? chapter) {
    return LayoutBuilder(
      builder: (context, cons) {
        final landscape =
            cons.maxWidth >= 700 && cons.maxWidth > cons.maxHeight;
        if (!landscape) {
          return Column(
            children: [
              _buildAppBar(player),
              Expanded(child: _buildCover(book)),
              _buildTitle(book, chapter),
              _buildProgress(player, chapter),
              _buildControls(player),
              _buildActionRow(player),
            ],
          );
        }
        _measureLeftBlock();
        return Column(
          children: [
            _buildAppBar(player),
            Expanded(
              child: Row(
                children: [
                  // 车机主驾在左侧：所有播放操作放左边，伸手可及；
                  // 封面移到右侧做视觉焦点，并限制尺寸避免占满半屏
                  Expanded(
                    flex: 6,
                    child: LayoutBuilder(
                      builder: (context, rc) {
                        // 矮横屏（手机横过来）自动收紧间距，保证整屏放下、不滚动
                        final dense = rc.maxHeight < 560;
                        return Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 640),
                            child: Column(
                              key: _leftBlockKey,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildTitle(book, chapter, dense: dense),
                                _buildProgress(player, chapter, dense: dense),
                                _buildControls(player, dense: dense),
                                _buildActionRow(player, dense: dense),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  // 圆形封面：直径取左侧内容块的实测高度，行距一改就跟着变
                  Expanded(
                    flex: 5,
                    child: LayoutBuilder(
                      builder: (context, rc) {
                        final base = _leftBlockHeight ?? rc.maxHeight * 0.68;
                        final d = math.min(
                          rc.maxWidth - 32,
                          math.min(rc.maxHeight, base),
                        );
                        return _buildCover(book, maxSize: d, circle: true);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  static final ImageFilter _playerBlur = ImageFilter.blur(
    sigmaX: 40,
    sigmaY: 40,
  );

  Widget _buildAppBar(BookPlayer player) {
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 42),
          color: AppTheme.textMain,
          onPressed: () => Navigator.of(context).pop(),
        ),
        const SizedBox(width: 4),
        Text(
          player.loading
              ? '加载中…'
              : player.isOffline
              ? '离线播放中'
              : '正在收听',
          style: TextStyle(
            fontSize: 14,
            color: player.isOffline ? AppTheme.accent : AppTheme.textSub,
          ),
        ),
      ],
    );
  }

  void _showChapterSheet(BookPlayer player) {
    final chapters = player.chapters;
    if (chapters.isEmpty) return;
    final shelf = context.read<ShelfStore>();
    final bvid = player.book?.bvid ?? '';
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      scrollControlDisabledMaxHeightRatio: 0.8,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.format_list_bulleted,
                      size: 18,
                      color: AppTheme.accent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '目录 · ${chapters.length} 章',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textMain,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '从头播放',
                      icon: Icon(Icons.replay, color: AppTheme.textSub),
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        player.playChapterIndex(0);
                      },
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: chapters.length,
                  itemBuilder: (ctx, i) {
                    final c = chapters[i];
                    final active = i == player.index;
                    final done =
                        bvid.isNotEmpty && shelf.isChapterDone(bvid, c.cid);
                    return ListTile(
                      dense: true,
                      leading: active
                          ? Icon(
                              Icons.graphic_eq_rounded,
                              size: 18,
                              color: AppTheme.accent,
                            )
                          : SizedBox(
                              width: 18,
                              child: done
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 15,
                                      color: AppTheme.textHint,
                                    )
                                  : Text(
                                      '${i + 1}',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: AppTheme.textSub,
                                      ),
                                    ),
                            ),
                      title: Text(
                        '${c.page} · ${c.part}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: active
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: active
                              ? AppTheme.accent
                              : (done ? AppTheme.textHint : AppTheme.textMain),
                        ),
                      ),
                      trailing: Text(
                        c.durationText,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.textSub,
                        ),
                      ),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        player.playChapterIndex(i);
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCover(
    Book book, {
    double maxSize = double.infinity,
    bool circle = false,
  }) {
    final player = context.watch<BookPlayer>();
    final bounded = maxSize.isFinite;
    // 封面区域尺寸随「封面缩放」设置联动：以设备基准归一的相对系数放大正方形
    // 边长（默认 1.0 = 保持原尺寸），超出可用空间时按可用空间收敛。
    final ds = DisplaySettings.instance;
    final base = ds.isCar ? DisplaySettings.carCoverBase : 1.0;
    final factor = (ds.coverScale / base).clamp(0.5, 1.5).toDouble();
    final hPad = bounded ? 16.0 : 40.0;
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Padding 已扣掉左右内边距，此处拿到的即净可用空间
            final availW = math.max(
              1.0,
              constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : (bounded ? maxSize : 320.0),
            );
            final availH = math.max(
              1.0,
              constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : (bounded ? maxSize : 320.0),
            );
            // 基准边长：有明确上限时用上限（横屏车机圆形封面）；
            // 无上限时（竖屏）取可用空间短边的 92%，留出余量让「封面缩放」
            // 既能放大也能缩小，并与空间上限收敛
            final baseline = bounded
                ? maxSize
                : math.min(availW, availH) * 0.92;
            // 边长 = 基准尺寸 × 封面缩放系数，并收敛到可用空间内，避免溢出
            final side = math
                .min(baseline * factor, math.min(availW, availH))
                .clamp(1.0, double.infinity);

            // 播放页正方形封面：自适应拉伸填满（不裁剪、无底色填充）；
            // 圆形封面 = 同一张正方形按直径裁切四角得到
            final content = Stack(
              fit: StackFit.expand,
              children: [
                circle
                    ? ClipOval(
                        child: BookCover(url: book.pic, fit: BoxFit.fill),
                      )
                    : BookCover(
                        url: book.pic,
                        borderRadius: BorderRadius.circular(24),
                        fit: BoxFit.fill,
                      ),
                if (player.loading)
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.4),
                      shape: circle ? BoxShape.circle : BoxShape.rectangle,
                      borderRadius: circle ? null : BorderRadius.circular(24),
                    ),
                    child: Center(
                      child: CircularProgressIndicator(color: AppTheme.accent),
                    ),
                  ),
              ],
            );
            // 播放中封面流光动画（液态玻璃环+双光弧+呼吸光晕）；
            // 暂停定格在当前相位
            return SizedBox.square(
              dimension: side,
              child: _BreathingCover(
                playing: player.isPlaying,
                isDark: Theme.of(context).brightness == Brightness.dark,
                circle: circle,
                coverUrl: book.pic,
                child: content,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTitle(Book book, dynamic chapter, {bool dense = false}) {
    return Padding(
      padding: dense
          ? const EdgeInsets.fromLTRB(24, 2, 24, 2)
          : const EdgeInsets.fromLTRB(24, 14, 24, 6),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => BookDetailPage(bvid: book.bvid),
                ),
              );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      book.cleanTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textMain,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: AppTheme.textSub,
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: dense ? 3 : 9),
          if (chapter != null)
            Text(
              '第 ${chapter.page} 章 · ${chapter.part}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: AppTheme.textSub),
            ),
        ],
      ),
    );
  }

  /// 进度条：高频位置刷新走 ValueListenable，避免整页重建
  Widget _buildProgress(
    BookPlayer player,
    Chapter? chapter, {
    bool dense = false,
  }) {
    return ValueListenableBuilder<Duration>(
      valueListenable: player.positionTick,
      builder: (context, tick, _) {
        final duration = player.currentDuration > Duration.zero
            ? player.currentDuration
            : Duration(seconds: chapter?.duration ?? 0);
        final position = _dragValue >= 0
            ? Duration(milliseconds: _dragValue.toInt())
            : tick;
        return _buildProgressContent(player, position, duration, dense: dense);
      },
    );
  }

  Widget _buildProgressContent(
    BookPlayer player,
    Duration position,
    Duration duration, {
    bool dense = false,
  }) {
    final progress = duration.inMilliseconds > 0
        ? position.inMilliseconds / duration.inMilliseconds
        : 0.0;
    return Padding(
      padding: dense
          ? const EdgeInsets.fromLTRB(20, 2, 20, 0)
          : const EdgeInsets.fromLTRB(20, 18, 20, 0),
      child: Column(
        children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              activeTrackColor: AppTheme.accent,
              inactiveTrackColor: AppTheme.trackInactive,
              thumbColor: AppTheme.accent,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              overlayColor: AppTheme.accent.withValues(alpha: 0.2),
            ),
            child: Slider(
              value: progress.clamp(0.0, 1.0),
              onChangeStart: (_) {
                _dragValue = position.inMilliseconds.toDouble();
              },
              onChanged: (v) {
                setState(() {
                  _dragValue = v * duration.inMilliseconds;
                });
              },
              onChangeEnd: (v) {
                final target = Duration(
                  milliseconds: (v * duration.inMilliseconds).round(),
                );
                setState(() => _dragValue = -1);
                player.seek(target);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  Fmt.duration(position),
                  style: TextStyle(fontSize: 12, color: AppTheme.textSub),
                ),
                Text(
                  Fmt.duration(duration),
                  style: TextStyle(fontSize: 12, color: AppTheme.textSub),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControls(BookPlayer player, {bool dense = false}) {
    final leanback = WideMode.isLeanback(context);
    // 车机按钮整体放大一档：行车中看不清、也对不准
    final big = leanback || DisplaySettings.instance.isCar;
    final ringSize = big ? 96.0 : (dense ? 64.0 : 74.0);
    final ringIcon = big ? 56.0 : (dense ? 40.0 : 44.0);
    final side = big ? 64.0 : (dense ? 44.0 : 48.0);
    final gap = big ? 24.0 : 8.0;
    return Padding(
      // 车机：上方留白把控制键与进度条分开，下方留白把倍速等功能条再推远
      padding: dense
          ? const EdgeInsets.symmetric(vertical: 2)
          : EdgeInsets.only(top: big ? 24 : 12, bottom: big ? 46 : 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _roundAction(
            size: side,
            onTap: player.hasPrev ? player.previous : null,
            child: Icon(
              Icons.skip_previous_rounded,
              size: side * 0.56,
              color: player.hasPrev ? AppTheme.textMain : AppTheme.textHint,
            ),
          ),
          SizedBox(width: gap),
          _roundAction(
            size: side,
            onTap: () => player.seekRelative(-15),
            tooltip: '后退 15 秒',
            child: _Seek15Icon(
              forward: false,
              color: AppTheme.textMain,
              size: side * 0.5,
            ),
          ),
          SizedBox(width: gap),
          _playButton(player, ringSize, ringIcon),
          SizedBox(width: gap),
          _roundAction(
            size: side,
            onTap: () => player.seekRelative(15),
            tooltip: '前进 15 秒',
            child: _Seek15Icon(
              forward: true,
              color: AppTheme.textMain,
              size: side * 0.5,
            ),
          ),
          SizedBox(width: gap),
          _roundAction(
            size: side,
            onTap: player.hasNext ? player.next : null,
            child: Icon(
              Icons.skip_next_rounded,
              size: side * 0.56,
              color: player.hasNext ? AppTheme.textMain : AppTheme.textHint,
            ),
          ),
        ],
      ),
    );
  }

  /// 亚克力圆形按钮：半透明渐变 + 背景模糊 + 细描边 + 柔和投影。
  /// 车机中控多为深色背景，纯色按钮容易糊在一起，毛玻璃能拉开层次。
  Widget _roundAction({
    required double size,
    required Widget child,
    VoidCallback? onTap,
    String? tooltip,
  }) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final button = InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? [
                        Colors.white.withValues(alpha: 0.18),
                        Colors.white.withValues(alpha: 0.05),
                      ]
                    : [
                        Colors.white.withValues(alpha: 0.88),
                        Colors.white.withValues(alpha: 0.55),
                      ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: dark ? 0.24 : 0.9),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.28 : 0.08),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Center(
              child: onTap == null
                  ? Opacity(opacity: 0.35, child: child)
                  : child,
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  /// 主播放键：强调色渐变 + 发光投影，在车机上一眼能找到
  Widget _playButton(BookPlayer player, double size, double iconSize) {
    return InkResponse(
      onTap: player.togglePlay,
      radius: size / 2,
      // 遥控器/方向键进入播放页时，焦点默认落在播放键上，确认键直接暂停/续播
      autofocus: WideMode.isLeanback(context),
      onFocusChange: (v) {
        if (mounted) setState(() => _playFocused = v);
      },
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AppTheme.accent,
              Color.lerp(AppTheme.accent, Colors.black, 0.3)!,
            ],
          ),
          border: Border.all(
            color: _playFocused
                ? Colors.white
                : Colors.white.withValues(alpha: 0.2),
            width: 3,
          ),
          boxShadow: [
            BoxShadow(
              color: AppTheme.accent.withValues(alpha: 0.45),
              blurRadius: 24,
              spreadRadius: 2,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Icon(
          player.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: Colors.white,
          size: iconSize,
        ),
      ),
    );
  }

  /// 音量弹窗：0~200% 拖动调节，快捷档位
  void _showVolumeSheet(BookPlayer player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final pct = (player.volumePct * 100).round();
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '音量',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textMain,
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (pct > 100)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.accent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '增益',
                              style: TextStyle(
                                fontSize: 10,
                                color: AppTheme.accent,
                              ),
                            ),
                          ),
                        const Spacer(),
                        Text(
                          '$pct%',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: pct != 100
                                ? AppTheme.accent
                                : AppTheme.textMain,
                          ),
                        ),
                      ],
                    ),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 7,
                        ),
                        activeTrackColor: AppTheme.accent,
                        inactiveTrackColor: AppTheme.divider,
                        thumbColor: AppTheme.accent,
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 16,
                        ),
                        overlayColor: AppTheme.accent.withValues(alpha: 0.2),
                      ),
                      child: Slider(
                        min: 0,
                        max: BookPlayer.maxVolumePct,
                        divisions: 40,
                        value: player.volumePct.clamp(
                          0.0,
                          BookPlayer.maxVolumePct,
                        ),
                        onChanged: (v) {
                          player.setVolumePct(v);
                          setSheet(() {});
                        },
                      ),
                    ),
                    Text(
                      pct > 100
                          ? '增益模式：渐进增益+限幅兜底，高音量不破音不发闷'
                          : '拖动调节音量，最高可放大到 200%',
                      style: TextStyle(fontSize: 11, color: AppTheme.textHint),
                    ),
                    const SizedBox(height: 4),
                    // 响度补偿：+3dB 对齐 B 站默认响度；限幅器常驻防破音
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '响度补偿（对齐 B 站音量）',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppTheme.textMain,
                            ),
                          ),
                        ),
                        Switch(
                          value: player.loudnessComp,
                          activeThumbColor: AppTheme.accent,
                          onChanged: (v) {
                            player.setLoudnessComp(v);
                            setSheet(() {});
                          },
                        ),
                      ],
                    ),
                    Text(
                      '关闭后回到原始音量；开启时约提升 70% 响度，最大音量不变',
                      style: TextStyle(fontSize: 11, color: AppTheme.textHint),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final o in const [
                          (0.0, '静音'),
                          (0.5, '50%'),
                          (1.0, '100%'),
                          (1.5, '150%'),
                          (2.0, '200%'),
                        ])
                          ChoiceChip(
                            label: Text(
                              o.$2,
                              style: TextStyle(
                                fontSize: 12,
                                color: (player.volumePct - o.$1).abs() < 0.001
                                    ? Colors.white
                                    : AppTheme.textSub,
                              ),
                            ),
                            selected: (player.volumePct - o.$1).abs() < 0.001,
                            selectedColor: AppTheme.accent,
                            onSelected: (_) {
                              player.setVolumePct(o.$1);
                              setSheet(() {});
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 书签弹窗：添加当前位置的书签、查看跳转、删除
  void _showBookmarkSheet(BookPlayer player) {
    final book = player.book;
    if (book == null) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      scrollControlDisabledMaxHeightRatio: 0.75,
      builder: (ctx) {
        return Consumer<BookmarkStore>(
          builder: (ctx, store, _) {
            final list = store.ofBook(book.bvid);
            return SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 12, 0),
                    child: Row(
                      children: [
                        Icon(
                          Icons.bookmarks_rounded,
                          size: 18,
                          color: AppTheme.accent,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '播放书签',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textMain,
                          ),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () async {
                            final ok = await _addBookmarkNow(player, store);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(ok ? '已记下当前进度' : '这里已经有书签了'),
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          },
                          icon: Icon(
                            Icons.bookmark_add_outlined,
                            size: 18,
                            color: AppTheme.accent,
                          ),
                          label: Text(
                            '加书签',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppTheme.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (list.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                      child: Text(
                        '还没有书签。\n听到关键处点「加书签」，之后在这里一点就能跳回去。',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSub,
                          height: 1.6,
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: list.length,
                        itemBuilder: (ctx, i) {
                          final b = list[i];
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              Icons.bookmark_rounded,
                              size: 18,
                              color: AppTheme.accent,
                            ),
                            title: Text(
                              b.chapterTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: AppTheme.textMain,
                              ),
                            ),
                            subtitle: Text(
                              '${b.positionText} · ${b.createdText}',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppTheme.textHint,
                              ),
                            ),
                            onTap: () {
                              Navigator.of(ctx).pop();
                              player.jumpToBookmark(b);
                            },
                            trailing: IconButton(
                              tooltip: '删除',
                              icon: Icon(
                                Icons.delete_outline,
                                size: 18,
                                color: AppTheme.textSub,
                              ),
                              onPressed: () => store.remove(b.id),
                            ),
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 8),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<bool> _addBookmarkNow(BookPlayer player, BookmarkStore store) async {
    final book = player.book;
    final chapter = player.currentChapter;
    if (book == null || chapter == null) return false;
    return store.add(
      bvid: book.bvid,
      cid: chapter.cid,
      bookTitle: book.cleanTitle,
      chapterTitle: '第 ${chapter.page} 章 · ${chapter.part}',
      positionMs: player.currentPosition.inMilliseconds,
    );
  }

  /// 倍速弹窗：0.5x ~ 3.0x 档位，点一下即选中
  void _showSpeedSheet(BookPlayer player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            return SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                    child: Row(
                      children: [
                        Text(
                          '播放速度',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textMain,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '当前 ${player.rateLabel}',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final r in BookPlayer.speedSteps)
                          _speedTile(ctx, player, setSheet, r),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _speedTile(
    BuildContext ctx,
    BookPlayer player,
    StateSetter setSheet,
    double r,
  ) {
    final active = (r - player.rate).abs() < 0.001;
    return ListTile(
      title: Text(
        _speedLabel(r),
        style: TextStyle(
          fontSize: 15,
          color: active ? AppTheme.accent : AppTheme.textMain,
          fontWeight: active ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
      trailing: active ? const Icon(Icons.check, color: AppTheme.accent) : null,
      onTap: () {
        player.setRate(r);
        setSheet(() {});
      },
    );
  }

  static String _speedLabel(double r) =>
      '${r % 1 == 0 ? r.toStringAsFixed(1) : r.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '')}x';

  Widget _buildActionRow(BookPlayer player, {bool dense = false}) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Theme(
      // 功能按钮统一亚克力观感：半透明底 + 细描边 + 大圆角 + 更大点按区域
      data: Theme.of(context).copyWith(
        chipTheme: ChipThemeData(
          backgroundColor: dark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.white.withValues(alpha: 0.78),
          side: BorderSide(
            color: Colors.white.withValues(alpha: dark ? 0.20 : 0.9),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          labelStyle: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppTheme.textMain,
          ),
        ),
      ),
      child: Padding(
        // 车机追加 24dp 顶距，把辅助按钮行再推远一点，避免与播放控制挤在一起
        padding: EdgeInsets.only(
          top: dense ? 4 : (DisplaySettings.instance.isCar ? 24 : 12),
          bottom: dense ? 4 : 16,
        ),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 16,
          children: [
            ActionChip(
              avatar: Icon(
                Icons.speed_rounded,
                size: 16,
                color: player.rate != 1.0 ? AppTheme.accent : AppTheme.textSub,
              ),
              label: Text(
                '倍速 ${player.rateLabel}',
                style: TextStyle(
                  fontSize: 12,
                  color: player.rate != 1.0 ? AppTheme.accent : null,
                  fontWeight: player.rate != 1.0 ? FontWeight.w700 : null,
                ),
              ),
              onPressed: () => _showSpeedSheet(player),
            ),
            ActionChip(
              avatar: Icon(
                player.volumePct == 0
                    ? Icons.volume_off_rounded
                    : player.volumePct > 1.0
                    ? Icons.volume_up_rounded
                    : Icons.volume_down_rounded,
                size: 16,
                color: player.volumePct != 1.0
                    ? AppTheme.accent
                    : AppTheme.textSub,
              ),
              label: Text(
                '音量 ${(player.volumePct * 100).round()}%',
                style: TextStyle(
                  fontSize: 12,
                  color: player.volumePct != 1.0 ? AppTheme.accent : null,
                  fontWeight: player.volumePct != 1.0 ? FontWeight.w700 : null,
                ),
              ),
              onPressed: () => _showVolumeSheet(player),
            ),
            ActionChip(
              avatar: Icon(
                Icons.format_list_bulleted,
                size: 16,
                color: AppTheme.accent,
              ),
              label: Text(
                '目录 · ${player.chapters.length} 章',
                style: const TextStyle(fontSize: 12),
              ),
              onPressed: () => _showChapterSheet(player),
            ),
            Builder(
              builder: (context) {
                final n = context.watch<BookmarkStore>().countOf(
                  player.book!.bvid,
                );
                return ActionChip(
                  avatar: Icon(
                    Icons.bookmarks_rounded,
                    size: 16,
                    color: n > 0 ? AppTheme.accent : AppTheme.textSub,
                  ),
                  label: Text(
                    n > 0 ? '书签 $n' : '书签',
                    style: TextStyle(
                      fontSize: 12,
                      color: n > 0 ? AppTheme.accent : null,
                      fontWeight: n > 0 ? FontWeight.w700 : null,
                    ),
                  ),
                  onPressed: () => _showBookmarkSheet(player),
                );
              },
            ),
            ActionChip(
              avatar: Icon(
                Icons.bedtime_outlined,
                size: 16,
                color: AppTheme.accent,
              ),
              label: Text(
                player.stopAtChapterEnd
                    ? '播完自动暂停'
                    : player.sleepRemaining > Duration.zero
                    ? '睡眠 ${Fmt.sleepText(player.sleepRemaining)}'
                    : '睡眠定时',
                style: TextStyle(
                  fontSize: 12,
                  color: player.stopAtChapterEnd ? AppTheme.accent : null,
                  fontWeight: player.stopAtChapterEnd ? FontWeight.w700 : null,
                ),
              ),
              onPressed: () => _showSleepSheet(player),
            ),
            ActionChip(
              avatar: Icon(
                Icons.download_for_offline_outlined,
                size: 16,
                color: player.currentCached
                    ? AppTheme.accent
                    : AppTheme.textSub,
              ),
              label: Text(
                player.currentCached ? '已缓存' : '缓存',
                style: TextStyle(
                  fontSize: 12,
                  color: player.currentCached ? AppTheme.accent : null,
                  fontWeight: player.currentCached ? FontWeight.w700 : null,
                ),
              ),
              onPressed: () => CacheSheet.show(context, book: player.book),
            ),
          ],
        ),
      ),
    );
  }

  void _showSleepSheet(BookPlayer player) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        final options = const [
          (Duration.zero, '关闭'),
          (Duration(minutes: 10), '10 分钟'),
          (Duration(minutes: 20), '20 分钟'),
          (Duration(minutes: 30), '30 分钟'),
          (Duration(hours: 1), '1 小时'),
          (Duration(hours: 2), '2 小时'),
        ];
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  '睡眠定时',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textMain,
                  ),
                ),
              ),
              SwitchListTile(
                value: ctx.watch<BookPlayer>().stopAtChapterEnd,
                onChanged: (v) => player.setStopAtChapterEnd(v),
                title: const Text('播完本集自动暂停', style: TextStyle(fontSize: 15)),
                subtitle: const Text(
                  '本集播完即停，不自动播放下一集',
                  style: TextStyle(fontSize: 12),
                ),
                activeThumbColor: AppTheme.accent,
              ),
              const Divider(height: 1),
              ...options.map((o) {
                final active =
                    (player.sleepRemaining > Duration.zero &&
                        (o.$1 > Duration.zero &&
                            player.sleepRemaining <=
                                o.$1 + const Duration(minutes: 1))) ||
                    (o.$1 == Duration.zero &&
                        player.sleepRemaining <= Duration.zero);
                return ListTile(
                  title: Text(
                    o.$2,
                    style: TextStyle(
                      color: active ? AppTheme.accent : AppTheme.textMain,
                    ),
                  ),
                  trailing: active
                      ? Icon(Icons.check, color: AppTheme.accent)
                      : null,
                  onTap: () {
                    if (o.$1 > Duration.zero) {
                      player.setSleepTimer(o.$1);
                    } else {
                      player.cancelSleepTimer();
                    }
                    Navigator.of(ctx).pop();
                  },
                );
              }),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}

/// 快进/快退 15 秒图标：圆形箭头叠加数字
/// forward 用同一个 replay 图标旋转 180°，保证两个方向外观一致
class _Seek15Icon extends StatelessWidget {
  final bool forward;
  final Color color;
  final double size;
  const _Seek15Icon({
    required this.forward,
    required this.color,
    this.size = 30,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.rotate(
            angle: forward ? math.pi : 0,
            child: Icon(Icons.replay_rounded, size: size, color: color),
          ),
          Text(
            '15',
            style: TextStyle(
              fontSize: size * 0.3,
              fontWeight: FontWeight.w700,
              color: color,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}

/// 播放中封面流光动画（液态玻璃方案，仅圆形封面启用）：
///   - 弥散层：封面取色径向渐变直接绘制（无 ImageFilter/saveLayer）
///   - 液态玻璃环：半透明玻璃体包裹圆形封面，边缘亮边 + 内折射高光
///   - 双光弧：SweepGradient 描边圆环旋转流动（一正一反、7s/11s 错相）
///   - 呼吸光晕：取色辅色柔光随播放明灭，夜间增强
/// 暂停时全部定格在当前相位（不归零），恢复播放从定格处继续流动。
class _BreathingCover extends StatefulWidget {
  const _BreathingCover({
    required this.playing,
    required this.isDark,
    required this.circle,
    required this.coverUrl,
    required this.child,
  });

  final bool playing;
  final bool isDark;
  final bool circle;
  final String coverUrl;
  final Widget child;

  @override
  State<_BreathingCover> createState() => _BreathingCoverState();
}

class _BreathingCoverState extends State<_BreathingCover>
    with TickerProviderStateMixin {
  // 主光弧：7s 一圈单向旋转
  late final _arcA = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 7000),
  );
  // 辅光弧：反向 11s，与主弧错相形成液态流动感
  late final _arcB = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 11000),
  );
  // 呼吸：光晕/弥散/描边明灭（2.4s 往复）
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
    value: 0.3,
  );
  // 外层大范围弥散：更慢的呼吸（3.6s）错相，让过渡更绵长
  late final _breathFar = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
    value: 0.4,
  );

  /// 该封面的全部候选配色组：每次开始播放随机抽一组，点击封面手动换组
  List<List<Color>> _variants = const [CoverPalette.fallback];
  int _variantIndex = 0;
  final math.Random _rnd = math.Random();

  void _loadVariants(String url) {
    CoverPalette.variantsOf(url).then((v) {
      if (!mounted) return;
      setState(() {
        _variants = v;
        _variantIndex = _rnd.nextInt(v.length);
      });
    });
  }

  /// 点击封面：随机换一组配色（排除当前组）
  void _shufflePalette() {
    if (_variants.length < 2) return;
    setState(() {
      _variantIndex =
          (_variantIndex + 1 + _rnd.nextInt(_variants.length - 1)) %
          _variants.length;
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.playing) _start();
    _loadVariants(widget.coverUrl);
  }

  @override
  void didUpdateWidget(_BreathingCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.coverUrl != oldWidget.coverUrl) {
      _loadVariants(widget.coverUrl);
    }
    if (widget.playing == oldWidget.playing) return;
    if (widget.playing) {
      _start();
    } else {
      _stop();
    }
  }

  /// 播放：光弧单向旋转、呼吸往复；暂停：全部定格在当前相位
  ///（不归零，恢复播放时从定格处继续流动）
  void _start() {
    _arcA.repeat();
    _arcB.repeat();
    _breath.repeat(reverse: true);
    _breathFar.repeat(reverse: true);
  }

  void _stop() {
    _arcA.stop();
    _arcB.stop();
    _breath.stop();
    _breathFar.stop();
  }

  @override
  void dispose() {
    _arcA.dispose();
    _arcB.dispose();
    _breath.dispose();
    _breathFar.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final night = widget.isDark;
    // 取色对比度校正：浅色封面在白底、深色封面在深底上也能保证流光可见
    final palette = CoverPalette.adjustFor(
      _variants[_variantIndex.clamp(0, _variants.length - 1)],
      night: night,
    );
    final main = palette[0];
    final alt = palette[1];
    final third = palette[2];

    final curve = Curves.easeInOut;
    final ambOpacity = Tween<double>(
      begin: night ? 0.5 : 0.35,
      end: night ? 1.0 : 0.7,
    ).animate(CurvedAnimation(parent: _breath, curve: curve));
    final ambFarOpacity = Tween<double>(
      begin: night ? 0.4 : 0.3,
      end: night ? 0.85 : 0.6,
    ).animate(CurvedAnimation(parent: _breathFar, curve: curve));
    final haloOpacity = Tween<double>(
      begin: night ? 0.35 : 0.2,
      end: night ? 1.0 : 0.75,
    ).animate(CurvedAnimation(parent: _breath, curve: curve));
    final ringOpacity = Tween<double>(
      begin: 0.12,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _breath, curve: curve));

    final layers = <Widget>[
      if (widget.circle) ...[
        // 弥散氛围外层：超大范围柔和径向渐变（慢呼吸错相），拉长过渡带
        Positioned.fill(
          left: -86,
          top: -86,
          right: -86,
          bottom: -86,
          child: FadeTransition(
            opacity: ambFarOpacity,
            child: RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      main.withValues(alpha: 0.18),
                      main.withValues(alpha: 0.10),
                      alt.withValues(alpha: 0.06),
                      third.withValues(alpha: 0.03),
                      main.withValues(alpha: 0),
                    ],
                    stops: const [0, 0.35, 0.62, 0.82, 1],
                  ),
                ),
              ),
            ),
          ),
        ),
        // 弥散氛围内层：四色标径向渐变平滑过渡（无 ImageFilter/saveLayer）
        Positioned.fill(
          left: -44,
          top: -44,
          right: -44,
          bottom: -44,
          child: FadeTransition(
            opacity: ambOpacity,
            child: RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      main.withValues(alpha: 0.40),
                      main.withValues(alpha: 0.22),
                      alt.withValues(alpha: 0.12),
                      third.withValues(alpha: 0.05),
                      main.withValues(alpha: 0),
                    ],
                    stops: const [0, 0.30, 0.56, 0.80, 1],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
      if (widget.circle)
        // 液态玻璃环：置于封面下方，仅外圈 7px 玻璃厚度外露，
        // 不遮挡封面本体（外缘亮边 + 内侧高光 + 外发光）
        Positioned.fill(
          left: -7,
          top: -7,
          right: -7,
          bottom: -7,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Colors.white.withValues(alpha: 0.14),
                    Colors.white.withValues(alpha: 0.03),
                    Colors.white.withValues(alpha: 0.10),
                  ],
                ),
                border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
                boxShadow: [
                  BoxShadow(
                    color: main.withValues(alpha: night ? 0.45 : 0.22),
                    blurRadius: 14,
                  ),
                ],
              ),
            ),
          ),
        ),
      if (widget.circle) ...[
        // 呼吸光晕：五层渐进衰减（20/44/76/110/150px，alpha 逐层减半
        // 模拟平滑光衰减），夜间增强
        Positioned.fill(
          left: -20,
          top: -20,
          right: -20,
          bottom: -20,
          child: IgnorePointer(
            child: FadeTransition(
              opacity: haloOpacity,
              // RepaintBoundary：多层 BoxShadow 的大半径模糊只栅格化一次并缓存，
              // 呼吸动画每帧仅改图层透明度，不再逐帧重算模糊（车机渲染大头）
              child: RepaintBoundary(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: main.withValues(alpha: night ? 0.70 : 0.55),
                        blurRadius: 20,
                        spreadRadius: 4,
                      ),
                      BoxShadow(
                        color: main.withValues(alpha: night ? 0.48 : 0.38),
                        blurRadius: 44,
                        spreadRadius: 14,
                      ),
                      BoxShadow(
                        color: alt.withValues(alpha: night ? 0.34 : 0.26),
                        blurRadius: 76,
                        spreadRadius: 30,
                      ),
                      BoxShadow(
                        color: alt.withValues(alpha: night ? 0.20 : 0.16),
                        blurRadius: 110,
                        spreadRadius: 52,
                      ),
                      BoxShadow(
                        color: third.withValues(alpha: night ? 0.12 : 0.10),
                        blurRadius: 150,
                        spreadRadius: 80,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        // 主光弧：三色长弧（主色渐入→高光→辅色→第三色渐出），单向旋转
        Positioned.fill(
          left: -8,
          top: -8,
          right: -8,
          bottom: -8,
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _arcA,
              builder: (context, _) => CustomPaint(
                painter: _LiquidArcPainter(
                  angle: _arcA.value * 2 * math.pi,
                  colors: [
                    main.withValues(alpha: 0),
                    main.withValues(alpha: 0),
                    main.withValues(alpha: 0.55),
                    night ? Colors.white : third.withValues(alpha: 0.90),
                    alt.withValues(alpha: 0.85),
                    third.withValues(alpha: 0.55),
                    main.withValues(alpha: 0),
                  ],
                  stops: const [0, 0.53, 0.65, 0.77, 0.86, 0.93, 1],
                ),
              ),
            ),
          ),
        ),
        // 辅光弧：反向旋转、短弧错位（辅色→第三色）
        Positioned.fill(
          left: -8,
          top: -8,
          right: -8,
          bottom: -8,
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _arcB,
              builder: (context, _) => CustomPaint(
                painter: _LiquidArcPainter(
                  angle: -_arcB.value * 2 * math.pi,
                  colors: [
                    alt.withValues(alpha: 0),
                    alt.withValues(alpha: 0),
                    alt.withValues(alpha: 0),
                    alt.withValues(alpha: 0.50),
                    third.withValues(alpha: 0.75),
                    night
                        ? Colors.white.withValues(alpha: 0.5)
                        : alt.withValues(alpha: 0.55),
                    alt.withValues(alpha: 0),
                  ],
                  stops: const [0, 0.55, 0.67, 0.79, 0.89, 0.94, 1],
                ),
              ),
            ),
          ),
        ),
      ],
      // 封面本体置顶：弥散/光晕/玻璃环/光弧全部画在封面之下，
      // 封面像素不被任何半透明层覆盖，保证真实清晰。
      // 点击封面区域：手动随机切换动态取色（排除当前组）
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _shufflePalette,
        child: widget.child,
      ),
      if (!widget.circle) ...[
        // 竖屏方形封面：保留描边光环 + 光晕呼吸
        Positioned.fill(
          child: IgnorePointer(
            child: FadeTransition(
              opacity: ringOpacity,
              child: RepaintBoundary(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: main, width: 2),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          left: -8,
          top: -8,
          right: -8,
          bottom: -8,
          child: IgnorePointer(
            child: FadeTransition(
              opacity: haloOpacity,
              child: RepaintBoundary(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(32),
                    boxShadow: [
                      BoxShadow(
                        color: alt.withValues(alpha: night ? 0.85 : 0.7),
                        blurRadius: night ? 34 : 26,
                        spreadRadius: night ? 9 : 4,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ];

    return Stack(clipBehavior: Clip.none, children: layers);
  }
}

/// 液态玻璃光弧：整圆描边 + SweepGradient shader，canvas 旋转驱动流动
///（CustomPainter 直接绘制，无 saveLayer/blur）
class _LiquidArcPainter extends CustomPainter {
  _LiquidArcPainter({
    required this.angle,
    required this.colors,
    required this.stops,
  });

  final double angle;
  final List<Color> colors;
  final List<double> stops;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final mid = size.shortestSide / 2 - 4; // 环带宽 8px：中线内收
    if (mid <= 0) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..shader = SweepGradient(colors: colors, stops: stops).createShader(rect);
    canvas.save();
    final c = rect.center;
    canvas.translate(c.dx, c.dy);
    canvas.rotate(angle);
    canvas.translate(-c.dx, -c.dy);
    canvas.drawCircle(c, mid, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LiquidArcPainter old) => old.angle != angle;
}
