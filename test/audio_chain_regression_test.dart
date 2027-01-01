import 'package:flutter_test/flutter_test.dart';

import 'package:abts/player/book_player.dart';

/// 响度补偿回归锁（v1.4.70 修复）。
///
/// v1.4.69 回归根因（模拟器实测实证）：响度补偿走 af 滤镜链
/// `lavfi=graph="volume=1.4125"`——setProperty 时读回一致，但**打开媒体时**
/// 整链初始化失败（`Audio filter initialized failed!`）→ mpv open 失败 →
/// 播放静默死掉（「选中播放无任何反应」）。plain `volume=...` 又被 af
/// 滤镜表拒绝（`Option af: volume doesn't exist`）。
///
/// 修复：响度补偿折叠进 mpv 的 volume 属性（softvol，App 音量滑块
/// 已在用的成熟路径），不再设 af 链。
///
/// v1.4.70 修正（音质排查结论）：mpv 的 volume 属性是**三次方曲线**
///（mpv 0.35.1 `player/audio.c:168-169`：`gain = pow(softvol_volume/100, 3)`），
/// 此前把线性倍率当 volume 下发，实际增益被立方放大——写 141 得到
/// 1.4125³ = 2.82×（+9dB），而不是设计的 +3dB。现统一用
/// volumeValueForGain() 反解下发。
void main() {
  group('kLoudnessGainLinear', () {
    test('+3dB = 10^(3/20) ≈ 1.4125 线性倍率', () {
      expect(kLoudnessGainLinear, closeTo(1.4125, 1e-4));
    });

    test('禁止 dB 后缀思路：FFmpeg volume 用 av_expr，无 dB 支持', () {
      // 倍率常量本身不含 dB 字符串；链形态已废弃，这里锁常量语义
      expect(kLoudnessGainLinear.toString(), isNot(contains('dB')));
    });
  });

  group('effectiveGainOf', () {
    test('滑杆 100% + 响度补偿开 = ×1.4125', () {
      expect(BookPlayer.effectiveGainOf(1.0, true), closeTo(1.4125, 1e-9));
    });

    test('滑杆 100% + 响度补偿关 = 直通 1.0', () {
      expect(BookPlayer.effectiveGainOf(1.0, false), 1.0);
    });

    test('滑杆 150% 渐进曲线 = 1.275', () {
      expect(BookPlayer.effectiveGainOf(1.5, false), closeTo(1.275, 1e-9));
    });

    test('滑杆 150% + 响度补偿 = 1.275 × 1.4125', () {
      expect(BookPlayer.effectiveGainOf(1.5, true),
          closeTo(1.275 * 1.4125, 1e-9));
    });

    test('滑杆 200% 渐进曲线 = 1.55', () {
      expect(BookPlayer.effectiveGainOf(2.0, false), closeTo(1.55, 1e-9));
    });

    test('滑杆 50% 线性区 = 0.5', () {
      expect(BookPlayer.effectiveGainOf(0.5, false), 0.5);
      expect(BookPlayer.effectiveGainOf(0.5, true), closeTo(0.5 * 1.4125, 1e-9));
    });
  });

  group('volumeValueForGain（反解 mpv 三次方曲线）', () {
    test('增益 1.0 → volume 100（直通）', () {
      expect(volumeValueForGain(1.0), closeTo(100.0, 1e-9));
    });

    test('增益 1.4125（+3dB）→ volume ≈ 112.20', () {
      expect(volumeValueForGain(1.4125), closeTo(112.2008, 1e-3));
    });

    test('增益 0.3 → volume ≈ 66.94', () {
      expect(volumeValueForGain(0.3), closeTo(66.9433, 1e-3));
    });

    test('增益 2.0 → volume ≈ 125.99', () {
      expect(volumeValueForGain(2.0), closeTo(125.9921, 1e-3));
    });

    test('增益 ≤ 0 → 0（静音）', () {
      expect(volumeValueForGain(0), 0);
      expect(volumeValueForGain(-1), 0);
    });

    test('滑杆满格 200% + 响度补偿 → volume ≈ 129.85（≤ mpv 默认上限 130）', () {
      final gain = BookPlayer.effectiveGainOf(2.0, true);
      expect(gain, closeTo(1.55 * 1.4125, 1e-9));
      expect(volumeValueForGain(gain), closeTo(129.8494, 1e-3));
    });
  });

  group('gainFromVolumeValue（正向三次方）', () {
    test('volume 100 → 增益 1.0', () {
      expect(gainFromVolumeValue(100), closeTo(1.0, 1e-9));
    });

    test('volume 141 → 增益 2.803（= 1.41³，三次方放大实证）', () {
      // 旧实现把线性倍率 1.4125 当 volume 下发 → mpv 实际按 1.41³ 放大
      // 成 2.803×（+8.96dB），而不是设计的 +3dB。
      expect(gainFromVolumeValue(141), closeTo(1.41 * 1.41 * 1.41, 1e-6));
    });

    test('反解往返一致：gain → volume → gain', () {
      for (final g in [0.1, 0.3, 0.5, 1.0, 1.4125, 1.55, 2.18875]) {
        expect(gainFromVolumeValue(volumeValueForGain(g)), closeTo(g, 1e-9));
      }
    });

    test('反解往返一致：volume → gain → volume', () {
      for (final v in [10.0, 66.9433, 100.0, 112.2008, 129.8494]) {
        expect(volumeValueForGain(gainFromVolumeValue(v)), closeTo(v, 1e-9));
      }
    });

    test('volume ≤ 0 → 增益 0', () {
      expect(gainFromVolumeValue(0), 0);
      expect(gainFromVolumeValue(-5), 0);
    });
  });

  group('duck 压低换算（线性增益域）', () {
    test('压低系数 0.3', () {
      expect(kDuckGainFactor, 0.3);
    });

    test('满增益压低：1.4125×0.3 → volume ≈ 75.11', () {
      expect(volumeValueForGain(1.4125 * 0.3), closeTo(75.1109, 1e-3));
    });

    test('压低后实际增益 = 压低前 × 0.3（不是 × 0.3³）', () {
      final before = 1.4125;
      final ducked = volumeValueForGain(before * kDuckGainFactor);
      expect(gainFromVolumeValue(ducked), closeTo(before * 0.3, 1e-9));
    });
  });

  group('sliderPctForGain（mpv volume → 滑杆百分比）', () {
    test('增益 1.0 + 补偿关 → 滑杆 100%', () {
      expect(BookPlayer.sliderPctForGain(1.0, false), closeTo(100.0, 1e-9));
    });

    test('增益 1.4125 + 补偿开 → 滑杆 100%（补偿已反解掉）', () {
      expect(BookPlayer.sliderPctForGain(1.4125, true), closeTo(100.0, 1e-9));
    });

    test('增益 1.275 + 补偿开 → 滑杆 150%', () {
      expect(BookPlayer.sliderPctForGain(1.275 * 1.4125, true),
          closeTo(150.0, 1e-9));
    });

    test('增益 1.55 + 补偿关 → 滑杆 200%', () {
      expect(BookPlayer.sliderPctForGain(1.55, false), closeTo(200.0, 1e-9));
    });

    test('增益 0.5 + 补偿关 → 滑杆 50%', () {
      expect(BookPlayer.sliderPctForGain(0.5, false), closeTo(50.0, 1e-9));
    });
  });

  group('kStreamLavfOptions', () {
    test('含 reconnect_at_eof=1（CDN 掐流走 EOF）', () {
      expect(kStreamLavfOptions, contains('reconnect_at_eof=1'));
    });

    test('含 reconnect=1 与退避上限', () {
      expect(kStreamLavfOptions, contains('reconnect=1'));
      expect(kStreamLavfOptions, contains('reconnect_delay_max=3'));
    });
  });
}
