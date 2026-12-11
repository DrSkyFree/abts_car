import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/network/api_config.dart';
import '../core/theme/app_theme.dart';
import '../models/book.dart';

/// 圆角封面图（带占位/失败态）
///
/// [fit] 默认 [BoxFit.contain]：完整显示封面，四周留白由同一张封面做
/// 「模糊放大的半透明背景」填充，避免空洞感。其他 fit（如 cover）走
/// 原逻辑直接裁剪填满。
class BookCover extends StatelessWidget {
  final String url;
  final double? width;
  final double? height;
  final BorderRadius borderRadius;
  final BoxFit fit;

  const BookCover({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.fit = BoxFit.contain,
  });

  /// 归一化封面地址：强制 https（http 图源会被 Android 拦截，造成封面空白）
  static String normalize(String input) => Book.normalizePic(input);

  static const _httpHeaders = {
    'User-Agent': BiliEndpoints.userAgent,
    'Referer': BiliEndpoints.home,
  };

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius;
    final src = normalize(url);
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
                placeholder: (_, _) => _placeholderTop(),
                errorWidget: (_, _, _) => _placeholderTop(),
              ),
            ),
          ],
        ),
      );
    }
    // cover / fill / 其他：直接裁剪填满
    return ClipRRect(
      borderRadius: radius,
      child: CachedNetworkImage(
        imageUrl: src,
        width: width,
        height: height,
        fit: fit,
        httpHeaders: _httpHeaders,
        placeholder: (_, _) => _placeholderTop(),
        errorWidget: (_, _, _) => _fallback(),
      ),
    );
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
