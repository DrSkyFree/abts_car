import 'package:abts/core/theme/display_frame.dart';
import 'package:abts/core/theme/display_settings.dart';
import 'package:abts/widgets/book_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 车机适配的自动化验收：不接车机，直接校验 1920x720 中控屏上
/// 「状态栏避让 / 字号 / 封面 / 即时生效」四项的实际计算结果。
void main() {
  final ds = DisplaySettings.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ds.setDevice(DeviceProfile.phone);
    await ds.resetToPreset();
    // DisplayFrame 未跑的用例不该继承上一用例回写的生效缩放
    ds.clearEffectiveZoom();
  });

  group('车机预设', () {
    test('切换车机后套用预设：字号 1.3、封面有效系数 1.53、顶边距 7%', () async {
      await ds.setDevice(DeviceProfile.car);
      expect(ds.isCar, isTrue);
      expect(ds.scale, 1.0);
      expect(ds.textScale, 1.3);
      // 有效系数 = 车机基准 1.53 × 滑杆默认 100%
      expect(ds.coverScale, 1.53);
      expect(ds.coverScaleSlider, 1.0);
      expect(ds.marginTop, 7);
      expect(ds.marginBottom, 0);
      expect(ds.marginLeft, 0);
      expect(ds.marginRight, 0);
    });

    test('1920x720 上顶边距换算为 50.4 逻辑像素', () async {
      await ds.setDevice(DeviceProfile.car);
      final insets = ds.insetsFor(const Size(1920, 720));
      expect(insets.top, closeTo(50.4, 0.001));
      expect(insets.horizontal, 0);
    });

    test('全屏模式：边距不生效，关闭后恢复', () async {
      await ds.setDevice(DeviceProfile.car);
      expect(ds.insetsFor(const Size(1920, 720)).top, closeTo(50.4, 0.001));
      await ds.setFullscreen(true);
      expect(ds.fullscreen, isTrue);
      expect(ds.insetsFor(const Size(1920, 720)), EdgeInsets.zero);
      await ds.setFullscreen(false);
      expect(ds.insetsFor(const Size(1920, 720)).top, closeTo(50.4, 0.001));
    });

    test('预设会持久化到 SharedPreferences', () async {
      await ds.setDevice(DeviceProfile.car);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getString('display_device'), 'car');
      expect(sp.getDouble('display_text_scale'), 1.3);
      expect(sp.getDouble('display_margin_top'), 7);
    });

    test('切回手机清空所有调整', () async {
      await ds.setDevice(DeviceProfile.car);
      await ds.setDevice(DeviceProfile.phone);
      expect(ds.isCar, isFalse);
      expect(ds.textScale, 1.0);
      expect(ds.coverScale, 1.0);
      expect(ds.insetsFor(const Size(1920, 720)), EdgeInsets.zero);
    });
  });

  group('取值范围', () {
    test('各项调节都被限制在允许区间内', () async {
      await ds.setScale(9);
      await ds.setTextScale(9);
      await ds.setCoverScale(0.1);
      await ds.setMarginTop(-5);
      expect(ds.scale, DisplaySettings.maxScale);
      expect(ds.textScale, DisplaySettings.maxTextScale);
      expect(ds.coverScale, DisplaySettings.minCoverScale);
      expect(ds.marginTop, 0);
    });

    test('每次调节都会通知监听者（即时生效的基础）', () async {
      var notified = 0;
      void listener() => notified++;
      ds.addListener(listener);
      await ds.setTextScale(1.5);
      await ds.setMarginTop(9);
      ds.removeListener(listener);
      expect(notified, 2);
    });
  });

  group('1920x720 车机屏渲染', () {
    Future<MediaQueryData> pumpCarScreen(WidgetTester tester) async {
      // 车机中控典型分辨率；dpr=1 时逻辑尺寸与物理一致，便于断言
      tester.view.physicalSize = const Size(1920, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await ds.setDevice(DeviceProfile.car);

      late MediaQueryData captured;
      await tester.pumpWidget(
        AnimatedBuilder(
          animation: ds,
          builder: (_, _) => MaterialApp(
            // 与 main.dart 一致：整棵树套在 DisplayFrame 里
            builder: (context, child) => DisplayFrame(child: child!),
            home: Builder(
              builder: (context) {
                captured = MediaQuery.of(context);
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        ),
      );
      return captured;
    }

    MediaQueryData current(WidgetTester tester) =>
        MediaQuery.of(tester.element(find.byType(Scaffold)));

    testWidgets('状态栏避让：内容视口顶部让出 7%，高度变为 669.6', (tester) async {
      final mq = await pumpCarScreen(tester);
      expect(mq.size.width, 1920);
      expect(mq.size.height, closeTo(669.6, 0.01));

      // 绘制区整体下移 50.4，避开中控状态栏
      final rect = tester.getRect(find.byType(FittedBox).first);
      expect(rect.top, closeTo(50.4, 0.01));
      expect(rect.height, closeTo(669.6, 0.01));
    });

    testWidgets('字号：文字缩放系数为 1.3，且使用方向键导航', (tester) async {
      final mq = await pumpCarScreen(tester);
      expect(mq.textScaler.scale(16), closeTo(20.8, 0.001));
      expect(mq.navigationMode, NavigationMode.directional);
    });

    testWidgets('即时生效：改动字号与边距后无需重启立即重建', (tester) async {
      await pumpCarScreen(tester);

      await ds.setTextScale(1.6);
      await ds.setMarginTop(12);
      await tester.pump();

      final mq = current(tester);
      expect(mq.textScaler.scale(16), closeTo(25.6, 0.001));
      expect(mq.size.height, closeTo(720 * 0.88, 0.01));
    });

    testWidgets('整体缩放 1.2：逻辑视口缩小到 1600x558，再等比放大绘制', (tester) async {
      await pumpCarScreen(tester);
      await ds.setScale(1.2);
      await tester.pump();

      final mq = current(tester);
      expect(mq.size.width, closeTo(1600, 0.01));
      expect(mq.size.height, closeTo(669.6 / 1.2, 0.01));
    });
  });

  group('封面列数', () {
    Future<int> colsAt(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      late int cols;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              cols = bookGridColumns(context);
              return const SizedBox();
            },
          ),
        ),
      );
      return cols;
    }

    testWidgets('1920 宽：手机预设 9 列，车机预设因封面 1.5 变为 6 列', (tester) async {
      await ds.setDevice(DeviceProfile.phone);
      expect(await colsAt(tester, const Size(1920, 720)), 9);
      await ds.setDevice(DeviceProfile.car);
      expect(await colsAt(tester, const Size(1920, 720)), 6);
    });

    testWidgets('封面滑杆相对基准缩放：预设 6 列，滑杆 130%（有效 1.99）后 5 列', (tester) async {
      await ds.setDevice(DeviceProfile.car);
      expect(await colsAt(tester, const Size(1920, 720)), 6);
      await ds.setCoverScale(1.3);
      expect(await colsAt(tester, const Size(1920, 720)), 5);
    });

    // 高度兜底：屏幕更矮时靠增加列数把行高压回来，保证一屏仍能看到第二行
    testWidgets('同一宽度下屏幕更矮时列数不减', (tester) async {
      await ds.setDevice(DeviceProfile.phone);
      final tall = await colsAt(tester, const Size(1600, 900));
      final short = await colsAt(tester, const Size(1600, 600));
      expect(short, greaterThanOrEqualTo(tall));
    });

    testWidgets('手机竖屏 390 宽保持 3 列', (tester) async {
      await ds.setDevice(DeviceProfile.phone);
      expect(await colsAt(tester, const Size(390, 844)), 3);
    });
  });

  group('分辨率智能适配（对齐 core-density-adapter 模块）', () {
    test('DisplayProfile.detect：短边定档位、方向与超宽判定', () {
      final p1 = DisplayProfile.detect(1920, 720);
      expect(p1.tier, DisplayTier.tier720p);
      expect(p1.isPortrait, isFalse);
      expect(p1.isUltrawide, isTrue);
      expect(p1.label, contains('16:6'));

      final p2 = DisplayProfile.detect(1080, 1920);
      expect(p2.tier, DisplayTier.tier1080p);
      expect(p2.isPortrait, isTrue);
      expect(p2.isUltrawide, isFalse);

      expect(DisplayProfile.detect(3840, 2160).tier, DisplayTier.tier4k);
      expect(DisplayProfile.detect(2560, 1600).tier, DisplayTier.tier2_8k);
      expect(DisplayProfile.detect(2880, 1800).tier, DisplayTier.tier3k);
    });

    test('横屏 1080P 车机：1920x1080 上系数钳到车机上限 1.6', () async {
      SharedPreferences.setMockInitialValues({});
      await ds.setDevice(DeviceProfile.car);
      await ds.setAutoResolution(true);
      // dpr=1 时逻辑=物理，min(1920/960, 1080/540)=2.0 → 钳到 1.6
      expect(ds.adaptScaleFor(const Size(1920, 1080)), 1.6);
    });

    test('竖屏 1080P：1080x1920 按竖屏基准 540x960 推导', () async {
      SharedPreferences.setMockInitialValues({});
      await ds.setDevice(DeviceProfile.phone);
      await ds.setAutoResolution(true);
      // min(1080/540, 1920/960) = 2.0 → 手机钳制 1.48
      expect(ds.adaptScaleFor(const Size(1080, 1920)), 1.48);
    });

    test('720P 横屏 1280x720：min(1280/960, 720/540) = 1.33', () async {
      SharedPreferences.setMockInitialValues({});
      await ds.setDevice(DeviceProfile.phone);
      await ds.setAutoResolution(true);
      expect(
        ds.adaptScaleFor(const Size(1280, 720)),
        closeTo(1280 / 960, 0.001),
      );
    });

    test('档位感知上限：2.8K 级 1.6、3K 级 1.7', () {
      expect(DisplaySettings.tierScaleMax(DisplayTier.tier2_8k), 1.6);
      expect(DisplaySettings.tierScaleMax(DisplayTier.tier3k), 1.7);
      expect(
        DisplaySettings.tierScaleMax(DisplayTier.tier1080p),
        DisplaySettings.adaptMaxScale,
      );
    });

    test('关闭适配时恒为 1.0，开启后与缩放滑杆互补叠加', () async {
      SharedPreferences.setMockInitialValues({});
      await ds.setDevice(DeviceProfile.phone);
      await ds.setAutoResolution(false);
      expect(ds.adaptScaleFor(const Size(1920, 1080)), 1.0);
      expect(ds.effectiveZoomFor(const Size(1920, 1080)), 1.0);

      await ds.setAutoResolution(true);
      // 适配 1.48 × 滑杆 1.0，合成后钳制在 0.45~2.0
      expect(ds.effectiveZoomFor(const Size(1920, 1080)), 1.48);
      await ds.setScale(1.4);
      expect(ds.effectiveZoomFor(const Size(1920, 1080)), 2.0);
    });

    test('安全区先行扣除：顶边距 7% 车机屏先扣边距再算 scale', () async {
      SharedPreferences.setMockInitialValues({});
      await ds.setDevice(DeviceProfile.car);
      await ds.setAutoResolution(true);
      // 1920x720 扣顶边距 50.4 → 高 669.6
      // min(1920/960, 669.6/540)=1.24 → 车机钳制区间 0.6~1.6 内不截断
      expect(
        ds.adaptScaleFor(const Size(1920, 720)),
        closeTo(669.6 / 540, 0.001),
      );
    });

    testWidgets('profileSummaryFor：dpr 还原物理像素定档位，输出摘要', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await ds.setDevice(DeviceProfile.phone);
      await ds.setAutoResolution(true);
      // 逻辑 1280x720 × dpr 2 = 物理 2560x1440 → 1440P 横屏 16:9
      tester.view.physicalSize = const Size(2560, 1440);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      final summary = ds.profileSummaryFor(
        tester.view.physicalSize / tester.view.devicePixelRatio,
      );
      expect(summary, '1440P 横屏 16:9 · 1.33×');
    });
  });
}
