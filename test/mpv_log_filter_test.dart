import 'package:flutter_test/flutter_test.dart';

import 'package:abts/player/book_player.dart';

/// 引擎日志过滤回归锁（v1.4.73 实测导出暴露的两处冗余 + 一处漏记风险）。
///
/// 实测导出 abts-log-20270102-035340.txt 的 25 条 [Mpv] 中：
/// - 3 个 tcp: 错误同时以 [Mpv] 与 [Player] 播放器错误 各记一遍（旧同文
///   去重依赖「先到的 stream.error 原文」，但 media_kit 先 logController.add
///   再 errorController.add，[Mpv] 必然先到达，去重从未生效）；
/// - 7 条是每次开流必吐的无害固定提示（lavf ×4、playlist ×3），却以
///   ERROR/WARN 级别占关键 buffer 并制造「引擎错误」假警报。
/// 另核实 media_kit 的 _logError 只写 logController、不写 errorController，
/// 旧实现对 prefix=='media_kit' 一律跳过 → API 级错误会被静默漏掉。
void main() {
  group('级别白名单：只收 warn/fatal/error', () {
    test('warn → W，保留 prefix 与原文', () {
      final r = mpvLogLineForCollector(
        prefix: 'ffmpeg',
        level: 'warn',
        text: 'https: Will reconnect at 25256708 in 0 second(s), error=I/O error.',
      );
      expect(r?.level, 'W');
      expect(
        r?.msg,
        '引擎告警（ffmpeg）: https: Will reconnect at 25256708 in 0 second(s), error=I/O error.',
      );
    });

    test('error → E', () {
      final r = mpvLogLineForCollector(
        prefix: 'ffmpeg',
        level: 'error',
        text: 'tls: mbedtls_ssl_handshake returned -0x4e',
      );
      expect(r?.level, 'E');
      expect(r?.msg, '引擎错误（ffmpeg）: tls: mbedtls_ssl_handshake returned -0x4e');
    });

    test('fatal → E（不当作普通 warn）', () {
      final r = mpvLogLineForCollector(
        prefix: 'cplayer',
        level: 'fatal',
        text: 'Fatal error while decoding.',
      );
      expect(r?.level, 'E');
      expect(r?.msg, '引擎错误（cplayer）: Fatal error while decoding.');
    });

    test('info / debug / trace / v 一律丢弃（不占 buffer）', () {
      for (final lv in ['info', 'debug', 'trace', 'v', 'none', '']) {
        expect(
          mpvLogLineForCollector(prefix: 'cplayer', level: lv, text: 'some message'),
          isNull,
          reason: 'level=$lv 不应记录',
        );
      }
    });
  });

  group('转发去重：已由 stream.error → [Player] 记录的 mpv error 不再进 [Mpv]', () {
    test('ffmpeg tcp: 各类错误交给 Player', () {
      const samples = [
        'tcp: ffurl_read returned 0xdfb9b0bb',
        'tcp: ffurl_read returned 0xffffff92',
        'tcp: Connection to tcp://upos-sz-mirrorcoso1.bilivideo.com:443 failed: Connection timed out',
      ];
      for (final s in samples) {
        expect(
          mpvLogLineForCollector(prefix: 'ffmpeg', level: 'error', text: s),
          isNull,
          reason: s,
        );
      }
    });

    test('media_kit real.dart 列出的其余转发 prefix：file/vd/ad/cplayer/stream 的 error', () {
      for (final p in ['file', 'vd', 'ad', 'cplayer', 'stream']) {
        expect(
          mpvLogLineForCollector(prefix: p, level: 'error', text: 'anything'),
          isNull,
          reason: 'prefix=$p 的 error 会进 stream.error',
        );
      }
    });

    test('ffmpeg 非 tcp 的 error 不转发 → 必须由 [Mpv] 记录', () {
      const samples = [
        'tls: mbedtls_ssl_read reported connection reset by peer',
        'tls: mbedtls_ssl_handshake returned -0x7280',
        'tls: TLS handshake was aborted by peer.',
        'https: Stream ends prematurely at 25256708, should be 872395166',
      ];
      for (final s in samples) {
        final r = mpvLogLineForCollector(prefix: 'ffmpeg', level: 'error', text: s);
        expect(r?.level, 'E', reason: s);
        expect(r?.msg, '引擎错误（ffmpeg）: $s');
      }
    });

    test('只有 error 级会被转发：同 prefix 的 warn/fatal 仍保留', () {
      expect(
        mpvLogLineForCollector(prefix: 'stream', level: 'warn', text: 'stream warning')?.level,
        'W',
      );
      final f = mpvLogLineForCollector(prefix: 'cplayer', level: 'fatal', text: 'fatal boom');
      expect(f?.level, 'E');
    });

    test('warn 级 tcp 文本不套用 error 转发规则', () {
      final r = mpvLogLineForCollector(
        prefix: 'ffmpeg',
        level: 'warn',
        text: 'tcp: something recoverable',
      );
      expect(r?.level, 'W');
    });
  });

  group('media_kit API 错误不可丢（只进 stream.log，不进 stream.error）', () {
    test('prefix media_kit 的 error 保留为 E', () {
      final r = mpvLogLineForCollector(
        prefix: 'media_kit',
        level: 'error',
        text: 'error: Error parsing option foo (option not found)',
      );
      expect(r?.level, 'E');
      expect(
        r?.msg,
        '引擎错误（media_kit）: error: Error parsing option foo (option not found)',
      );
    });

    test('前后空白/换行的 API 错误同样保留并归一', () {
      final r = mpvLogLineForCollector(
        prefix: 'media_kit',
        level: 'error',
        text: '  error: Failed to open\n  some detail ',
      );
      expect(r?.msg, '引擎错误（media_kit）: error: Failed to open some detail');
    });
  });

  group('无害固定提示过滤（car1080p 实测原文）', () {
    const benign = [
      ('playlist', 'warn', 'Reading plaintext playlist.'),
      ('lavf', 'error', 'No cache data directory supplied.'),
      ('lavf', 'error', 'Failed to create file cache.'),
    ];
    for (final (p, lv, tx) in benign) {
      test('$p/$lv "$tx" → 丢弃', () {
        expect(mpvLogLineForCollector(prefix: p, level: lv, text: tx), isNull);
      });
    }

    test('仅精确匹配：夹带额外上下文 / 其它 lavf 错误不受影响', () {
      expect(
        mpvLogLineForCollector(
          prefix: 'lavf',
          level: 'error',
          text: 'Failed to create file cache. Extra detail',
        )?.level,
        'E',
      );
      expect(
        mpvLogLineForCollector(
          prefix: 'lavf',
          level: 'error',
          text: 'Something really failed.',
        )?.level,
        'E',
      );
      expect(
        mpvLogLineForCollector(
          prefix: 'playlist',
          level: 'warn',
          text: 'Reading plaintext playlist failed: permission denied',
        )?.level,
        'W',
      );
    });
  });

  group('清洗与截断', () {
    test('空串 / 纯空白丢弃', () {
      expect(mpvLogLineForCollector(prefix: 'ffmpeg', level: 'warn', text: ''), isNull);
      expect(mpvLogLineForCollector(prefix: 'ffmpeg', level: 'warn', text: '  \n\t  '), isNull);
    });

    test('换行/制表/多空格归一为单空格并去首尾空白', () {
      final r = mpvLogLineForCollector(
        prefix: 'ffmpeg',
        level: 'warn',
        text: '  https: Will reconnect\n\tat  25256708 in 0 second(s).\t ',
      );
      expect(r?.msg, '引擎告警（ffmpeg）: https: Will reconnect at 25256708 in 0 second(s).');
    });

    test('空 prefix 显示为 mpv', () {
      final r = mpvLogLineForCollector(prefix: '', level: 'warn', text: 'some warning');
      expect(r?.msg, '引擎告警（mpv）: some warning');
    });

    test('恰好 180 字符不截断', () {
      final body = 'a' * 180;
      final r = mpvLogLineForCollector(prefix: 'ffmpeg', level: 'warn', text: body);
      expect(r?.msg, '引擎告警（ffmpeg）: $body');
      expect(r!.msg.contains('…'), isFalse);
    });

    test('181 字符截为前 180 + 省略号', () {
      final body = 'b' * 181;
      final r = mpvLogLineForCollector(prefix: 'ffmpeg', level: 'warn', text: body);
      expect(r?.msg, '引擎告警（ffmpeg）: ${'b' * 180}…');
    });

    test('超长真实错误被截断且不崩溃', () {
      final body = '错误详情 ' * 80;
      final r = mpvLogLineForCollector(prefix: 'ffmpeg', level: 'error', text: body);
      expect(r?.level, 'E');
      expect(r!.msg.endsWith('…'), isTrue);
      expect(r.msg, '引擎错误（ffmpeg）: ${body.substring(0, 180)}…');
    });
  });
}
