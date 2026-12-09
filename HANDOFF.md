# HANDOFF — 阿B听书 Car（2026-12-09）

## 本地已改、未推送（约 8 个文件，发版时升 1.4.55+64）
1. **音质修正**：`lib/player/book_player.dart` — 高段增益渐进曲线（>100% 按 55% 斜率，120%→111%）；轻压缩器动态进出 af 链（仅 >100% 区段，`acompressor(2:1)→alimiter 兜底`），消除 120%+ 发闷。
2. **MiniPlayer 遮罩修复**：`lib/pages/home_shell.dart` — Column 占位改 Stack 悬浮，胶囊下方空白槽消失。
3. **语音监听暂停（听书模式）**：`MainActivity.kt` 1s 轮询加麦克风占用探测（activeRecordingConfigurations，开麦即报 micActive，闭麦 8s 防抖报 micIdle）；`audio_focus.dart` + `book_player.dart` 接线（micActive→暂停，micIdle→2s 后续播，与 musicActive 5s 续播共用计时器）。日志实锤助手监听阶段音乐流不中断，isMusicActive 失明。
4. **MiniPlayer 箭头**：`mini_player.dart` — 可视 34/点击区 48，点击改跳 BookDetailPage 章节目录（胶囊本体仍进播放页）。
5. **侧栏弧形接缝（v4 确认稿）**：新 `lib/widgets/sidebar_seam.dart` — 贴边弧腰缝 26dp 渐变折面+1.6dp 高光，无外扩投影；`home_shell.dart` 移除 VerticalDivider+8px 渐变。按钮拟物化已放弃，保持原样。
6. **磨砂弹层**：新 `lib/widgets/frosted_sheet.dart`（BackdropFilter 16px+玻璃面板+自绘把手）；`cache_sheet.dart` 与 `cache_page.dart` 两处 showModalBottomSheet 接入（transparent bg, elevation 0）。
7. **封面默认放大+间距自适应**：`display_settings.dart` — 封面改「设备基准×滑杆」语义：车机基准 `carCoverBase=1.53`（旧默认 0.85×180%）、滑杆 50%~150% 相对基准缩放（默认 100%），`coverScale`=有效系数、`coverScaleSlider`=滑杆系数（设置页用）；旧存储值车机端 ÷0.85 迁移保留调整比例、手机端不变；`book_cards.dart` 新增 `coverGapFactor()`（0.7~1.6 随有效 coverScale），网格轴/主间距（12f/16f 或 14f）与卡片内文字间距（8~12/4~6）自适应；书架/收藏/发现三处网格接入；测试更新（预设 1.53/6 列，滑杆 130%→有效 1.99→5 列）。

## 已发布版本状态
- Latest = v1.4.54（缓冲增强：初始 60s/128MB、underrun 4MB），CI 成功。
- v1.4.53 音频响度方案用户已确认「没问题」，唯 120%+ 发闷→见本地改动 1。

## 待办
- 上车实测：①语音唤醒暂停（听书模式开麦检测）②120% 增益音质 ③侧栏弧缝/磨砂弹层观感 → 用户下命令后升 v1.4.55+64 推送（API 脚本流程，推送前 Grep 冲突标记）。
- 推送时记得版本三件套：pubspec、app_meta、Release 说明。

## 流程备忘
- analyze/test 本地全绿后才推；CI concurrency 会取消旧 run；版本守卫对非发版提交短路。
