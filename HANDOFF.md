# HANDOFF — 阿B听书 Car（2026-12-11）

## 已发布：v1.4.57（本地待发，pubspec/app_meta 已升 1.4.57+66）
1. **导航播报压低（两模式）**：日志实锤长安导航以 MAY_DUCK 抢焦点、被 duck 方零通知、播报结束才补发 GAIN——焦点事件全程失明。新增 usage=USAGE_ASSISTANCE_NAVIGATION_GUIDANCE(12) 探测（usage 快照 playback=u12 与播报时段吻合），navigationActive 立即压低音量 30%、navigationIdle 静默 3s 还原；与助手压低共用 _probeDuckCount 计数语义（[_probeDuckStart/_probeDuckEnd]），暂停时 _resetProbeDuck。
2. **听书模式助手恢复只信 idle 探测**：GAIN 是焦点归还误报（0.2~0.9s 即到，助手还在说话）、musicActive 随系统流抖动——两者在 _pausedByAssistant 期间一律忽略；恢复仅由 assistantIdle/micIdle 触发（2s 缓冲），90s 兜底计时器防探测失效卡死。
3. **音乐模式结构性修复**：①setFocusMode('music') 曾关闭整个 MusicWatch 轮询（助手/导航/mic 探测全盲）→ 改为由播放状态统一驱动（两模式都开）；②registerPhoneListener 曾只听书注册、callStarted/Ended 只听书处理 → 两模式来电立即暂停、挂断恢复，gained 通话检查两模式通用（通话中绝不恢复）。
4. **封面尺寸记忆丢失修复**：display_settings.dart 旧语义迁移无一次性标记，每次启动重复 ÷0.85（120%→141% 固定值）；加 _kCoverMigrated='display_cover_migrated_v2' 只执行一次。其余设置项（缩放/字号/边距/全屏/智能适配）核查无同类问题；+/− 按钮本就 5% 步进。
5. **目录弹层文字（v 定稿）**：序号 14/w600、标题 15/w500、时长 12.5/w500 次级色。
6. **长按弹层 v7**：72×116（≈1:1.6 黄金比例）、间距 4dp；右侧越界自动翻封面左侧。
7. **侧栏缝带 v7**：两道竖线移除（日/夜一致），只留 8dp 左深右浅渐变带（日 #C9D6EC→#EDF2FC / 夜 #01102E→#2E4C8F），总宽 11→8dp。
8. **日志增强**：assistant/nav 探测事件原生日志附 usage 快照（u1=媒体/u12=导航/u16=助手）；压低/还原日志带具体音量百分比；打断恢复 resume() 显式落日志。

## 已发布版本状态
- Latest = v1.4.56（2026-12-10）。本地待发 = v1.4.57+66。

## 待办
- 上车实测 v1.4.57：①导航播报压低（两模式）②助手对话结束才恢复播放 ③音乐模式来电暂停/挂断恢复 ④封面尺寸重启记忆 ⑤目录字号/弹层/缝带观感。

## 流程备忘
- analyze/test 全绿后推；**不要手动建 tag**——版本守卫会短路，tag 由 CI softprops 构建成功后自动创建；API PATCH 推送（脚本模板 Temp/push_v1457.ps1）。
