import 'package:flutter_test/flutter_test.dart';

import 'package:abts/services/log_collector.dart';

/// 原生日志重复折叠回归锁（v1.4.76）。
///
/// 真车实测（2027-01-02 21:41 导出 abts-log-20270102-214114.txt）：原生段
/// 30 行里 26 行是周期性 MediaButton 的 action=0/1 交替行，把当次运行真正
/// 有价值的原生事件（AudioFocus/MusicWatch/ScreenEvent/Gate 锁门闩）挤到
/// 末尾甚至挤出窗口。折叠后 30 行 → 3 行，关键事件全部保留。
void main() {
  group('原生日志同 tag 连续行折叠', () {
    test('真车样本：30 行 → 5 行，MediaButton 26 行折叠为 2 种内容', () {
      // 真实形态（真车日志实测）：26 行 MediaButton 连续（action 0/1 交替，
      // tag 相同）→ 1 行；AudioFocus 1 行；MusicWatch 连续 3 行 → 1 行
      final input = <String>[
        for (var i = 0; i < 26; i++)
          '01-02 00:37:5${i % 10}.364 [MediaButton] KeyEvent action=${i % 2} keycode=127',
        '01-02 21:38:57.918 [AudioFocus] 来电监听已注册，初始状态=0',
        '01-02 21:39:17.695 [MusicWatch] watch on, start=true mic=true assistant=false nav=false',
        '01-02 21:40:27.877 [MusicWatch] watch off',
        '01-02 21:40:27.967 [MusicWatch] watch on, start=true mic=true assistant=false nav=false',
      ];
      final folded = LogCollector.foldNativeRepeatsForTest(input);
      final lines = folded.split('\n');
      // MediaButton 26 行 → 2 种内容（action 0/1）→ 首行(带标注)+次行 = 2 行；
      // MusicWatch 3 行 → 2 种内容 → 首行(带标注)+watch off = 2 行；AudioFocus 1 行
      expect(lines.length, 5);
      expect(lines[0], contains('[MediaButton]'));
      expect(lines[0], contains('连续 26 行'));
      // 有价值的原生事件必须原样保留
      expect(folded, contains('[AudioFocus] 来电监听已注册'));
      // MusicWatch 按内容去重 → 「watch off」这一状态翻转保留
      expect(folded, contains('[MusicWatch] watch off'));
      expect(folded, contains('连续 3 行'));
    });

    test('连续 2 行不折叠（保持原样，避免丢细节）', () {
      final input = [
        '01-02 10:00:00.000 [ScreenEvent] 收到广播 A',
        '01-02 10:00:01.000 [ScreenEvent] 收到广播 B',
      ];
      final folded = LogCollector.foldNativeRepeatsForTest(input);
      expect(folded.split('\n').length, 2);
      expect(folded, contains('收到广播 A'));
      expect(folded, contains('收到广播 B'));
    });

    test('不同 tag 相邻不合并', () {
      final input = [
        '01-02 10:00:00.000 [MediaButton] a',
        '01-02 10:00:01.000 [AudioFocus] b',
        '01-02 10:00:02.000 [Gate] c',
      ];
      final folded = LogCollector.foldNativeRepeatsForTest(input);
      expect(folded.split('\n').length, 3);
      expect(folded, isNot(contains('已折叠')));
    });

    test('单行/空输入安全', () {
      expect(LogCollector.foldNativeRepeatsForTest([]), '');
      expect(
        LogCollector.foldNativeRepeatsForTest(['01-02 10:00:00.000 [Gate] x']),
        '01-02 10:00:00.000 [Gate] x',
      );
    });

    test('无标签行原样保留', () {
      const input = ['not a native line', 'also not'];
      final folded = LogCollector.foldNativeRepeatsForTest(input);
      expect(folded.split('\n').length, 2);
      expect(folded, contains('not a native line'));
    });

    test('内容相同的连续行折叠为一行（原文与时间不丢）', () {
      final input = [
        for (var i = 0; i < 5; i++)
          '01-02 00:37:5${i % 10}.364 [MediaButton] KeyEvent action=0 keycode=127',
      ];
      final folded = LogCollector.foldNativeRepeatsForTest(input);
      expect(folded, startsWith('01-02 00:37:50.364 [MediaButton] KeyEvent action=0 keycode=127'));
      expect(folded, contains('连续 5 行已折叠'));
    });

    test('内容互不相同的连续行不折叠（避免误伤正常事件）', () {
      final input = [
        for (var i = 0; i < 5; i++)
          '01-02 00:37:5${i % 10}.364 [MediaButton] KeyEvent action=$i keycode=127',
      ];
      final folded = LogCollector.foldNativeRepeatsForTest(input);
      expect(folded.split('\n').length, 5);
      expect(folded, isNot(contains('已折叠')));
    });
  });
}
