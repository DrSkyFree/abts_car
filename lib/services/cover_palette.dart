import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

import '../core/network/api_config.dart';
import '../widgets/book_cover.dart';

/// 封面取色服务：按 URL 异步提取主色/邻近辅色，供播放页流光光环、
/// 亚克力弥散层动态配色。与 BookCover 共用同一图源与防盗链头，
/// 命中 CachedNetworkImage 磁盘缓存时不重复下载。
class CoverPalette {
  CoverPalette._();

  static final Map<String, List<Color>> _cache = {};
  static final Map<String, Future<List<Color>>> _inflight = {};

  /// 取色失败/无封面时的兜底配色（应用主题绿系）
  static const List<Color> fallback = [
    Color(0xFF16A34A),
    Color(0xFF2DD4BF),
    Color(0xFF065F46),
  ];

  /// 返回 [主色, 辅色, 第三色]；顺序对应流光层 [光环, 光晕, 弥散]
  static Future<List<Color>> of(String url) {
    final key = BookCover.normalize(url);
    if (key.isEmpty) return Future.value(fallback);
    final hit = _cache[key];
    if (hit != null) return Future.value(hit);
    final pending = _inflight[key];
    if (pending != null) return pending;
    final task = _extract(key)
        .then((c) {
          _cache[key] = c;
          return c;
        })
        .catchError((Object _) => fallback);
    _inflight[key] = task;
    return task.whenComplete(() => _inflight.remove(key));
  }

  static Future<List<Color>> _extract(String url) async {
    final palette = await PaletteGenerator.fromImageProvider(
      CachedNetworkImageProvider(
        url,
        headers: const {
          'User-Agent': BiliEndpoints.userAgent,
          'Referer': BiliEndpoints.home,
        },
      ),
      size: const Size(64, 64),
    );
    final main =
        palette.vibrantColor?.color ?? palette.dominantColor?.color;
    if (main == null) return fallback;
    final alt = palette.lightVibrantColor?.color ??
        palette.lightMutedColor?.color ??
        main;
    final third = palette.mutedColor?.color ??
        palette.darkVibrantColor?.color ??
        main;
    return [main, alt, third];
  }

  /// 取色对比度校正：封面取到接近页面背景色的颜色（日间白底上的
  /// 白/浅色、夜间深底上的深色）时，流光会隐身。
  /// 锁定色相只调明度/饱和度——日间把过浅的颜色压入中深明度区间，
  /// 夜间把过深的颜色提入中亮区间；饱和度低于阈值的灰白系仅调明度，
  /// 不强行染色。对比度达标的颜色原样保留。
  static List<Color> adjustFor(List<Color> colors, {required bool night}) {
    return colors.map((c) {
      final hsl = HSLColor.fromColor(c);
      var l = hsl.lightness;
      var s = hsl.saturation;
      if (s < 0.1) {
        // 灰白系：不染色，仅调明度保证可见
        l = night ? (l < 0.55 ? 0.62 : l) : (l > 0.6 ? 0.45 : l);
      } else {
        l = night ? (l < 0.55 ? 0.58 : l) : (l > 0.58 ? 0.50 : l);
        s = s.clamp(0.30, 1.0);
      }
      return hsl.withLightness(l).withSaturation(s).toColor();
    }).toList();
  }
}
