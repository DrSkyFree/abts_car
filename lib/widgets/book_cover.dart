import 'dart:ui';

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/network/api_config.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/display_settings.dart';
import '../services/log_collector.dart';
import '../models/book.dart';

/// 封面解码宽度（物理像素）：显示长边 × dpr × 全局缩放系数，clamp[64,1024]。
///
/// 纯函数（测试可直达）。三个因子缺一不可：
/// - 显示长边：屏幕逻辑像素下的封面边长；
/// - dpr：逻辑 px → 物理 px；
/// - zoom：**DisplayFrame 的 FittedBox 放大倍数**（DisplaySettings.currentZoom）。
///   全局缩放把逻辑视口缩小后整体放大绘制，一个逻辑 dp 实际占 dpr×zoom 个
///   物理像素；漏乘 zoom 会让解码图比实际显示像素小 zoom 倍而被放大发糊
///   （v1.4.74 真车 1920×1080 实锤：圆形封面需 653px、只解码 408px）。
int coverDecodeWidth({
  required double dispW,
  required double dispH,
  required double dpr,
  required double zoom,
}) {
  final long = math.max(dispW, dispH);
  final raw = (long * dpr * zoom).round();
  return raw.clamp(64, 1024);
}

/// 圆角封面图（带占位/失败态）
///
/// [fit] 默认 [BoxFit.fill]：自适应拉伸填满，不裁剪、无底色填充；
/// 封面区域尺寸随系统缩放与封面缩放设置联动，图像随之缩放。
/// 播放页显式传 [BoxFit.cover]（唯一裁剪例外）；contain 分支保留
/// 模糊底填充逻辑备用。
/// 已记过指标的封面 URL（避免同一本书在书架/播放页重复记）
final Set<String> _coverMetricLogged = {};

/// 记一条封面解码指标（[Cover] I 级，进关键 buffer 白名单之外的普通 buffer
/// 即可——一次会话通常只有几本书）。
///
/// 判定表（下次真车若仍报模糊，按这张表直接定位）：
/// - `解码宽 ≥ 显示物理像素` 且未触顶 → 解码充足，若仍糊则是**原图本身
///   分辨率不足**（B 站返回的 pic 就是小图）或显示端缩放/滤镜问题；
/// - `解码宽 < 显示物理像素` → 解码不足（应已被 v1.4.75 修掉）；
/// - `封顶1024` 标记 → 受上限约束，需要提高上限或换更高清图源。
void _logCoverMetricsOnce(
  String url, {
  required int decodeW,
  required double dispW,
  required double dispH,
  required double dpr,
  required double zoom,
}) {
  if (!_coverMetricLogged.add(url)) return;
  // 与 coverDecodeWidth 同口径取整（round）：ceil 会让 206.5px 的
  // 解码被误判为「不足 1px」（真机实测出现过「需 207px，实际 206px（不足！）」
  // 的误报）——解码宽度本身就是 round 出来的，判定必须同口径。
  final phys = (dispW > dispH ? dispW : dispH) * dpr * zoom;
  final capped = decodeW >= 1024;
  final enough = decodeW >= phys.round();
  LogCollector.instance.i(
    'Cover',
    '封面解码：显示 ${dispW.toStringAsFixed(0)}×${dispH.toStringAsFixed(0)}dp'
        ' ×dpr ${dpr.toStringAsFixed(2)} ×zoom ${zoom.toStringAsFixed(2)}'
        ' → 需 ${phys.ceil()}px，实际解码 ${decodeW}px'
        '${enough ? "（充足）" : "（不足！）"}${capped ? "（已触 1024 封顶）" : ""}',
  );
}

class BookCover extends StatelessWidget {
  final String url;
  final double? width;
  final double? height;
  final BorderRadius borderRadius;
  final BoxFit fit;
  /// 解码宽度上限（物理像素）。null = 不限制。
  ///
  /// 车机（MT8666 / 8 核 / 内存有限）上，B 站封面原图常有 1000px+ 宽，
  /// 按原尺寸解码会占用大量内存（ARGB8888 下 1000x1400 ≈ 5.4MB/张），
  /// 浏览书架时容易触发 GC 抖动甚至被系统杀进程。按显示尺寸限制解码
  /// 宽度，视觉无损（都是缩放显示），内存可降一个数量级。
  final int? memCacheWidth;

  const BookCover({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.fit = BoxFit.fill,
    this.memCacheWidth,
  });

  /// 归一化封面地址：强制 https（http 图源会被 Android 拦截，造成封面空白）
  static String normalize(String input) => Book.normalizePic(input);

  /// 防盗链请求头（B 站图片必须带，否则 403）。播放页背景复用。
  static const httpHeaders = {
   'User-Agent': BiliEndpoints.userAgent,
   'Referer': BiliEndpoints.home,
 };

  static const _httpHeaders = httpHeaders;

  @override
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final radius = borderRadius;
      final src = normalize(url);
      // 解码宽度推导（v1.4.71 修回退，v1.4.75 补上全局缩放因子）：
      // 1) 显式 memCacheWidth 优先（特殊场景强制）；
      // 2) 显示尺寸 = 显式 width/height > 布局约束（StackFit.expand/
      //    fill 等未传宽高的用法从这里拿真实显示尺寸）> 160 兜底；
      // 3) 解码宽度 = 显示长边 × dpr × 全局缩放系数，clamp [64, 1024]。
      //
      // **为什么必须乘全局缩放（v1.4.74 真车复现仍发糊的根因）**：
      // DisplayFrame 用「缩小逻辑视口 + FittedBox 等比放大绘制」实现全局
      // 缩放（lib/core/theme/display_frame.dart），所以一个逻辑 dp 在屏幕
      // 上实际占 dpr × zoom 个物理像素。DisplaySettings.effectiveZoomFor()
      // 在真车 1920×1080 + 分辨率智能适配开启时 = 1.6（车机钳制上限），
      // 2560×1440 更高。
      // 旧公式（v1.4.71：显示长边 × dpr）漏乘 zoom → 解码图比屏幕实际
      // 占用像素小 zoom 倍（真车播放页圆形封面：需 653px 物理像素、只解码
      // 408px），再被 FittedBox 放大 1.6 倍铺到屏幕上 → 肉眼可见发糊。
      // 这也是 v1.4.71 修完仍被真车反馈「封面还是模糊」的原因：
      // 修的是 160px 兜底，没修缩放换算。
      //
      // 封顶 1024 的取值依据：真车最大场景（2560×1440 + 封面缩放 150%）
      // 圆形封面需解码 ≈900px；B 站原图多 ≤1200px，1024 视觉无损。
      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
      final double dispW = width ??
          (constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : 160.0);
      final double dispH = height ??
          (constraints.maxHeight.isFinite && constraints.maxHeight > 0
              ? constraints.maxHeight
              : dispW);
      // 全局缩放系数：DisplayFrame 每帧回写 currentZoom；未挂载 DisplayFrame
      // 时回退为用户缩放滑杆（DisplaySettings.currentZoom 的既有语义）。
      final decodeW = memCacheWidth ??
          coverDecodeWidth(
            dispW: dispW,
            dispH: dispH,
            dpr: dpr,
            zoom: DisplaySettings.instance.currentZoom,
          );
      // 封面数字自证（v1.4.76）：下次若真车仍反馈「封面模糊」，这条日志能
      // 直接分辨原因——解码宽度是否够（decodeW ≥ 显示物理像素）、
      // 是否被 1024 封顶卡住、原图是否本身偏小。之前没有这层数据时
      // 只能靠猜（v1.4.71 修了 160px 兜底却漏乘 zoom，真车仍复现）。
      // 只在抓取开启时记，且按 URL 去重（同一本书多处出现只记一次）。
      if (LogCollector.instance.enabled) {
        final ds = DisplaySettings.instance;
        _logCoverMetricsOnce(
          src,
          decodeW: decodeW,
          dispW: dispW,
          dispH: dispH,
          dpr: dpr,
          zoom: ds.currentZoom,
        );
      }
      if (src.isEmpty) {
        return ClipRRect(borderRadius: radius, child: _fallback());
      }
      if (fit == BoxFit.contain) {
        return ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 底层：同封面做模糊放大背景，半透明填充 contain 的留白
              Positioned.fill(
                child: Opacity(
                  opacity: 0.4,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 15, sigmaY: 15),
                    child: CachedNetworkImage(
                      imageUrl: src,
                      fit: BoxFit.cover,
                      httpHeaders: _httpHeaders,
                      memCacheWidth: decodeW,
                      placeholder: (_, _) => _placeholderBase(),
                      errorWidget: (_, _, _) => _placeholderBase(),
                    ),
                  ),
                ),
              ),
              // 上层：完整显示原图
              Positioned.fill(
                child: CachedNetworkImage(
                  imageUrl: src,
                  fit: BoxFit.contain,
                  httpHeaders: _httpHeaders,
                  memCacheWidth: decodeW,
                  placeholder: (_, _) => _placeholderTop(),
                  errorWidget: (_, _, _) => _placeholderTop(),
                ),
              ),
            ],
          ),
        );
      }
      // cover / fill / 其他：直接按 fit 渲染（fill 拉伸填满，cover 裁剪填满）
      return ClipRRect(
        borderRadius: radius,
        child: CachedNetworkImage(
          imageUrl: src,
          width: width,
          height: height,
          fit: fit,
          httpHeaders: _httpHeaders,
          memCacheWidth: decodeW,
          placeholder: (_, _) => _placeholderTop(),
          errorWidget: (_, _, _) => _fallback(),
        ),
      );
    });
  }

  Widget _placeholderBase() => Container(color: AppTheme.surfaceHigh);

  Widget _placeholderTop() => Container(
    color: AppTheme.surfaceHigh,
    alignment: Alignment.center,
    child: Icon(Icons.menu_book_outlined, color: AppTheme.textHint),
  );

  Widget _fallback() => Container(
    width: width,
    height: height,
    color: AppTheme.surfaceHigh,
    alignment: Alignment.center,
    child: Icon(Icons.menu_book_outlined, color: AppTheme.textHint, size: 32),
  );
}
