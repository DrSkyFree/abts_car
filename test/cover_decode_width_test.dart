import 'package:flutter_test/flutter_test.dart';

import 'package:abts/widgets/book_cover.dart';

/// 封面解码宽度回归锁（v1.4.75 修复 v1.4.74 真车「封面仍模糊」）。
///
/// 真车 1920×1080（density 160 → dpr=1.0）+ 分辨率智能适配开启：
/// - DisplayFrame 用「缩小逻辑视口 + FittedBox 等比放大绘制」实现全局缩放，
///   effectiveZoomFor = 1.0 × adaptScaleFor(1920×1080) = 1.6（车机钳制上限）；
/// - 逻辑视口 = 1920/1.6 × 1080/1.6 = 1200×675；
/// - 播放页圆形封面逻辑边长 ≈408dp → 屏幕实际占用 408×1.6 = 653 物理像素；
/// - v1.4.71 的公式「显示长边 × dpr」= 408px → **缺口 1.6 倍**，
///   解码图被 FittedBox 放大 1.6 倍铺开 → 肉眼发糊。
///
/// 磁盘缓存存的是原图字节（cached_network_image → CacheManager.getFileStream），
/// 缩放发生在 ResizeImage（解码期），所以**不是旧缓存残留**，换版本即生效。
void main() {
  group('coverDecodeWidth：解码宽度必须覆盖实际显示物理像素', () {
    test('真车 1920×1080 圆形封面：408dp × dpr1.0 × zoom1.6 = 653px', () {
      expect(
        coverDecodeWidth(dispW: 408, dispH: 408, dpr: 1.0, zoom: 1.6),
        653,
      );
    });

    test('旧公式（漏乘 zoom）只给 408px——正是发糊缺口', () {
      final legacy = (408 * 1.0).round();
      expect(legacy, 408);
      final fixed = coverDecodeWidth(dispW: 408, dispH: 408, dpr: 1.0, zoom: 1.6);
      expect(fixed / legacy, closeTo(1.6, 0.01));
    });

    test('解码宽度 ≥ 显示长边 × dpr × zoom（不变量）', () {
      const cases = <List<double>>[
        [408, 408, 1.0, 1.6],
        [561, 561, 1.0, 1.6],
        [300, 420, 1.5, 1.6],
        [200, 200, 2.0, 1.0],
        [120, 160, 1.0, 2.0],
      ];
      for (final c in cases) {
        final need = (c[0] * c[2] * c[3]).round();
        final got = coverDecodeWidth(dispW: c[0], dispH: c[1], dpr: c[2], zoom: c[3]);
        expect(got, greaterThanOrEqualTo(need),
            reason: '显示 [object Object]×[object Object] dpr[object Object] zoom[object Object] 需 $need px，实得 $got');
      }
    });

    test('取显示长边（宽高不等时用较长边）', () {
      expect(
        coverDecodeWidth(dispW: 100, dispH: 250, dpr: 1.0, zoom: 1.0),
        250,
      );
      expect(
        coverDecodeWidth(dispW: 250, dispH: 100, dpr: 1.0, zoom: 1.0),
        250,
      );
    });

    test('dpr 与 zoom 同时生效（高密屏 + 全局放大）', () {
      expect(
        coverDecodeWidth(dispW: 200, dispH: 200, dpr: 2.0, zoom: 1.6),
        640,
      );
    });
  });

  group('coverDecodeWidth：边界与封顶', () {
    test('下限 64：小尺寸不小于 64px', () {
      expect(coverDecodeWidth(dispW: 10, dispH: 10, dpr: 1.0, zoom: 1.0), 64);
      expect(coverDecodeWidth(dispW: 1, dispH: 1, dpr: 1.0, zoom: 1.0), 64);
    });

    test('上限 1024：2560×1440 真车最大场景 ≈900px 在封顶内', () {
      // 2560×1440 + zoom1.6 → 逻辑视口 1600×900 → 圆形封面 ≈561dp
      // → 需解码 561×1.6 ≈ 898px
      final need = coverDecodeWidth(dispW: 561, dispH: 561, dpr: 1.0, zoom: 1.6);
      expect(need, 898);
      expect(need, lessThanOrEqualTo(1024));
    });

    test('超过封顶时收敛到 1024（B 站原图多 ≤1200px，1024 视觉无损）', () {
      expect(
        coverDecodeWidth(dispW: 2000, dispH: 2000, dpr: 2.0, zoom: 1.6),
        1024,
      );
    });

    test('零尺寸/零系数不崩溃', () {
      expect(coverDecodeWidth(dispW: 0, dispH: 0, dpr: 0, zoom: 0), 64);
      expect(coverDecodeWidth(dispW: 0, dispH: 0, dpr: 1, zoom: 1), 64);
    });
  });
}
