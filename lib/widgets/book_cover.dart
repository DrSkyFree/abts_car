import 'dart:ui';

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/network/api_config.dart';
import '../core/theme/app_theme.dart';
import '../models/book.dart';

/// 圆角封面图（带占位/失败态）
///
/// [fit] 默认 [BoxFit.fill]：自适应拉伸填满，不裁剪、无底色填充；
/// 封面区域尺寸随系统缩放与封面缩放设置联动，图像随之缩放。
/// 播放页显式传 [BoxFit.cover]（唯一裁剪例外）；contain 分支保留
/// 模糊底填充逻辑备用。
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
      // 解码宽度推导（v1.4.71 修正发糊回归）：
      // 1) 显式 memCacheWidth 优先（特殊场景强制）；
      // 2) 显示尺寸 = 显式 width/height > 布局约束（StackFit.expand/
      //    fill 等未传宽高的用法从这里拿真实显示尺寸）> 160 兜底；
      // 3) 解码宽度 = 显示长边 × dpr，clamp [64, 1024]。
      //    封顶从 512 提到 1024：车机横屏播放页圆形封面/书架大卡片
      //    显示边长可达 600px+，旧逻辑回退 160px 解码再放大 4 倍发糊
      //    （v1.4.45 无解码上限，v1.4.70 真车回归）；1024 与 B 站原图
      //    （多 ≤1200px）视觉无损。小图仍按显示尺寸解码，内存优化保留。
      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
      final double dispW = width ??
          (constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : 160.0);
      final double dispH = height ??
          (constraints.maxHeight.isFinite && constraints.maxHeight > 0
              ? constraints.maxHeight
              : dispW);
      final decodeW = memCacheWidth ??
          (math.max(dispW, dispH) * dpr).round().clamp(64, 1024);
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
