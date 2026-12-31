import 'package:abts/player/book_player.dart';
import 'package:flutter_test/flutter_test.dart';

/// 播放器回归测试：锁死两个曾经真实发生过的线上缺陷。
///
/// ① af 链形态错误（2026-12-31 日志实证）
///    日志原文：`Error parsing option volume (option not found)` /
///    `Option af: Error while parsing lavfi parameter volume (3dB)`。
///    根因：mpv 的 lavfi 只认具名参数 graph=（DOCS/man/af.rst:264），
///    位置参数 lavfi=volume=... 被当成 lavfi 的子选项 → 整条 af 链静默
///    失效（af 是整体替换语义），响度补偿实际从未生效。
///    另：FFmpeg volume 滤镜用 av_expr 解析，不支持 dB 后缀，必须给线性倍率。
///
/// ② 透明重连未生效（同批日志）
///    `tcp: ffurl_read returned 0xdfb9b0bb` 反复出现（~3 分钟一次）。
///    根因：FFmpeg http.c:2038-2065 中 EOF 场景只认 reconnect_at_eof=1，
///    reconnect=1 覆盖不到（那是给「非 EOF 断连」用的）。
void main() {
  group('af 滤镜链形态', () {
    test('响度补偿开启：必须是 lavfi=graph= 具名参数形式', () {
      final chain = buildAfChain(loudnessComp: true);
      expect(chain, startsWith('lavfi=graph='),
          reason: 'mpv 的 lavfi 只认 graph=，位置参数会让整条链失效');
      expect(chain, contains('volume='), reason: '链里必须有 volume 滤镜');
    });

    test('不使用 dB 后缀：+3dB 必须写成线性倍率', () {
      final chain = buildAfChain(loudnessComp: true);
      expect(chain, isNot(contains('dB')),
          reason: 'FFmpeg volume 滤镜用 av_expr 解析，不支持 dB 后缀');
      expect(chain, contains('1.4125'),
          reason: '+3dB 的线性倍率 = 10^(3/20) ≈ 1.4125');
    });

    test('响度补偿关闭：增益为 1.0（直通）', () {
      final chain = buildAfChain(loudnessComp: false);
      expect(chain, startsWith('lavfi=graph='));
      expect(chain, contains('volume=1.0'));
    });

    test('不含本机 libmpv 没有的压缩器/限幅器滤镜', () {
      // 该 libmpv.so 未编入 alimiter / acompressor（strings 普查命中数为 0），
      // 留着必然 No such filter 并拖垮整条链。
      for (final comp in [true, false]) {
        final chain = buildAfChain(loudnessComp: comp);
        expect(chain, isNot(contains('alimiter')));
        expect(chain, isNot(contains('acompressor')));
      }
    });
  });

  group('af 链读回校验', () {
    test('空读回视为未生效', () {
      expect(afChainMatches('', loudnessComp: true), isFalse);
      expect(afChainMatches('   ', loudnessComp: true), isFalse);
    });

    test('缺 volume 滤镜视为未生效', () {
      expect(afChainMatches('lavfi=graph="volume=1.4125"', loudnessComp: true),
          isTrue);
      expect(afChainMatches('lavfi=graph="equalizer=f=1000"', loudnessComp: true),
          isFalse);
    });

    test('响度补偿开启时必须读到增益值', () {
      expect(
        afChainMatches('lavfi=graph="volume=1.4125"', loudnessComp: true),
        isTrue,
      );
      expect(
        afChainMatches('lavfi=graph="volume=1.0"', loudnessComp: true),
        isFalse,
      );
    });
  });

  group('stream-lavf-o 重连参数', () {
    test('必须含 reconnect_at_eof（EOF 场景唯一触发条件）', () {
      expect(kStreamLavfOptions, contains('reconnect_at_eof=1'));
    });

    test('保留原有重连与退避上限参数', () {
      expect(kStreamLavfOptions, contains('reconnect=1'));
      expect(kStreamLavfOptions, contains('reconnect_streamed=1'));
      expect(kStreamLavfOptions, contains('reconnect_on_network_error=1'));
      expect(kStreamLavfOptions, contains('reconnect_delay_max=3'));
    });
  });
}
