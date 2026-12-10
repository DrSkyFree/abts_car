# HANDOFF — 阿B听书 Car（2026-12-10）

## 本地已改、本次随 v1.4.56 推送
1. **听书模式助手唤醒暂停（根因修复）**：`MainActivity.kt` 新增助手 TTS 播放流检测（usage=USAGE_ASSISTANT，activePlaybackConfigurations，开即报/静默 10 次防抖报 idle）+ 焦点四分支全量落日志 + usageSnapshot + 录音会话计数；`audio_focus.dart` 新增 onAssistantActive/Idle 事件；`book_player.dart` mic 降为辅助信号，_pauseForAssistant/_resumeAfterAssistant 共用入口。实证：mic 恒 busy（常驻唤醒服务）+ 监听阶段不切流 → TTS 播放流是唯一可靠信号。
2. **日志补足（崩溃 + 音频诊断）**：`main.dart` 全局捕获 FlutterError.onError / PlatformDispatcher.onError → Crash E 级（stack 截 12 行，不拦截）；`book_player.dart` player.stream.error 落 E 级 + 重连尝试/失败日志；播放状态流转/缓冲水位/停滞 ≥5s/增益档位/af 链日志已在前批。LogCollector 3000/800 条。
3. **侧栏双线缝带（v6 定稿）**：`sidebar_seam.dart` 重写——两道 1.5dp 竖线（上下内缩 14dp、圆角端部）夹 8dp 左深右浅渐变带，日 #C9D6EC→#EDF2FC / 夜 #01102E→#2E4C8F，总宽 11dp；`home_shell.dart` SizedBox 26→11。
4. **书架长按弹层（v5 定稿）**：`book_cards.dart` BookGridItem 加 onLongPressMenu（封面 GlobalKey 取 Rect）+ coverKey；`shelf_common.dart` 新 showShelfBookActions（Overlay 72×96 封面右侧 8dp、surface 卡面、裸图标+11px 标签、中缝 1px 细线、点空白关闭、右侧放不下翻左侧）+ _BookActionCard/_BookAction；图标日 accent / 夜 #C4879F（暮色玫降饱和）。书籍详情→BookDetailPage(bvid)、移出→confirmRemoveFromShelf。
5. **v1.4.55 已发布内容**（音质/MiniPlayer/磨砂弹层/封面缩放等 8 项）随上一版上车。

## 已发布版本状态
- Latest = v1.4.55，CI 成功（arm64+x86_64 双包）。
- 本地待发 = v1.4.56+65（pubspec/app_meta 已升）。

## 待办
- v1.4.56 推送后上车实测：①助手唤醒暂停 ②新日志回传诊断（焦点 GAIN 无 ducked 之谜）③侧栏缝带/长按弹层观感。
- 0.5-1s 卡顿与 duck→gained 音量抖动同源，待新日志实证。

## 流程备忘
- analyze/test 本地全绿后才推；CI concurrency 会取消旧 run；版本守卫对非发版提交短路；API PATCH 推送（脚本模板 Temp/push_v1455.ps1）。
