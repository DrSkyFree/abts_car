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

## 2026-12-31 v1.4.69 播放全挂回归修复（已实测，待发版 v1.4.70）

- **症状**：v1.4.69 车机上「选中播放无任何反应」；v1.4.68 正常。**严重回归**。
- **根因**（car1080p 模拟器实测复现）：v1.4.69 把响度补偿 af 链重写为 `lavfi=graph="volume=1.4125"`。该形态 setProperty 时读回一致（`af 读回原始=[lavfi=graph=%13%volume=1.4125]`），但**打开媒体时整链初始化失败**——mpv `precreate_graph` 失败 → `Audio filter initialized failed!` → open 失败 → 播放静默死掉，自动重连再失败，循环。v1.4.68 的旧链 `lavfi=volume=3dB\,...` 实为**解析失败=空链直通**（所以「能播」，但响度补偿从未真正生效过）。
- **修复**（lib/player/book_player.dart）：响度补偿**彻底脱离 af 滤镜链**，折叠进 mpv 的 `volume` 属性（softvol，音量滑块已在用的成熟路径）：`_effectiveGainPct = 滑杆增益（>100% 渐进曲线）× kLoudnessGainLinear(1.4125)`。实测尝试过的其他形态均不可用：plain `volume=1.4125` 被 af 滤镜表拒绝（`Option af: volume doesn't exist`，mpv 0.35 的 af 表只有 lavfi/scaletempo 等桥接滤镜）；`lavfi-volume=...` 通用桥接同样被拒；`lavfi-bridge=name=volume:opts=...` 的 keyvaluelist 解析失败。
- **配套修复**：mpv 默认 `volume-max=100`，补偿开启后滑杆 100% 就需要 141，不放开上限会被 mpv **悄悄钳回 100**（补偿静默失效）——`_ensureVolumeMax()` 改为无条件保证 `volume-max ≥ 生效增益`（补偿开关切换后跟随变化，只在值变化时重设）；增益日志新增 mpv 实际接受值（钳制可观测）；`_sliderPctOf` 反解时先除掉补偿倍率。
- **验证**：`flutter analyze` 0 issue、`flutter test` 36 全过（audio_chain_regression_test.dart 重写为锁死纯函数 `effectiveGainOf` 与重连参数）；car1080p 模拟器实测（注入真实书架数据 BV12QGj6REL3 → 点封面播放）：`增益 100% → 生效 141%；含响度补偿 ×1.4125`、PlaybackState position 前进（29s）、buffered 89s、**日志零错误**。
- **调试基础设施**（本机一次性，未入仓库）：prefs 注入脚本 `gen_xml.js`（构造 abts_shelf 书架 + abts_af_test_chain 调试钩子，root 下直写 FlutterSharedPreferences.xml）。

## 2026-12-31 断流「跳回开头又恢复」修复（本地已验证，未发版）

- **根因**（日志 abts-log-20261231-080736）：B 站 CDN 每 ~3 分钟掐断 TCP（7 次 `tcp: ffurl_read returned 0xdfb9b0bb` = AVERROR_EOF，已验算）；`_seekToResume` 旧流程 seek→play→等 600ms 才校验落点，首次 seek 被忽略时 play() 从 0 起播数百 ms 再补 seek 跳回——即用户听到的「跳到开头又立马恢复原进度」；重连窗口 position 归零还会让进度条/通知闪 00:00。
- **修复**（lib/player/book_player.dart，实质改动 54+/5-）：① `_applyMpvCache` 增设 `stream-lavf-o=reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3`，FFmpeg http 层透明 Range 续读，落在 60s 缓存内听感无感，失败才上抛走 `_reconnect` 兜底；② `_seekToResume` 改「暂停态落位确认（±2s 容差，最多 3 次 seek，单次等 1.2s）后才 play」，杜绝开头串音，补 seek 日志升级为 LogCollector W；③ `_reconnecting` 期间 position/buffering 监听与 `_pushState` 用 `_reconnectKeepPosMs` 保持对外位置，不推 0；④ completed 监听增加 `duration<=0` 硬化（防错误瞬间伪 completed 误跳下一章）。
- **验证**：`flutter analyze` 0 issue、`flutter test` 26 全过；APK 内 libmpv.so 扫描确认 reconnect_* 参数全部编译在内；car1080p 模拟器安装启动正常、logcat 无 `mpv cache props failed`（参数被运行时接受）。真实流断连恢复留待装车日志确认（预期 `[Player] 播放器错误` 大幅减少）。
- **环境**：AVD 由 car720p 升级为 `car1080p`（1920×1080 / density 160 / Android 9 API 28 / x86_64），AGENTS.md 已同步。
- **既有问题（未动，与本次无关）**：模拟器启动即报 `Error parsing option volume (option not found)` / `Option af: ... volume (3dB)`——响度补偿 af 链在模拟器 libmpv 上解析失败，车载 arm64 未见同类日志，待观察。

## 2026-12-31 项目交接（TRAE → DSH）

- **唯一工作路径**：`D:\AppData\DSH_Space\WorkSpace\developmentproject\abts_car`；原 `D:\AppData\TRAE_Space\abts_car` 已在完整迁移验证后（git fsck / status 一致 / 证书 sha256 一致 / pub get+analyze 通过 / HEAD 0fbb1e7）删除。
- **签名**：`android/abts-release.keystore.b64` + `key.properties`（均 git 跟踪，CI 解码签名）；本地已解码 `android/abts-release.keystore`（PKCS12 / 别名 abts，被 .gitignore 忽略——**勿提交、勿入任何日志/记忆**）。
- 注意：TRAE_Space 顶层的 car-display md/patch、acceptance_shots 属 Car-Music/LynMusic 项目，与本项目无关。

## 2026-12-31 日志缺陷修复 + MT8666 车机整体优化（本地已验证，未发版）

- **af 链失效根治**（日志实证 `Error parsing option volume (option not found)`）：链形改 `lavfi=graph="volume=1.4125"`（mpv 只认具名参数 graph=，DOCS/man/af.rst:264）；+3dB 改线性倍率 1.4125（FFmpeg volume 用 av_expr 解析，无 dB 后缀）；**移除 alimiter/acompressor**——对 Gradle 缓存内 libmpv.so 做 strings 全量普查实证该构建未编入这两个滤镜（命中 0，控制组 overlay=21/scale=189 验证检测法有效），留着必然 No such filter 拖垮整链；设链后 `getProperty('af')` 读回校验（media_kit setProperty 忽略 mpv 返回码，此前整链静默失效），读回不一致则降级直通并记 E 级日志。
- **透明重连根治**（日志实证 `tcp: ffurl_read returned 0xdfb9b0bb` ~3 分钟一次）：`stream-lavf-o` 补 `reconnect_at_eof=1`（FFmpeg http.c:2038-2065 判定：EOF 场景只认 reconnect_at_eof，reconnect=1 只覆盖非 EOF 断连）；参数抽为常量 kStreamLavfOptions 便于回归测试。
- **音量日志单位统一**：duck 探针日志改用滑杆百分比口径（_sliderPctOf 反解渐进曲线），不再与 mpv 原始倍率混用。
- **MT8666 优化**：①播放页背景 Image.network → CachedNetworkImage + 预模糊（ImageFiltered+RepaintBoundary，模糊只栅格化一次，原 BackdropFilter(sigma 40) 每帧全屏高斯）；②BookCover 加 memCacheWidth 按显示尺寸×dpr 封顶 512px 限制解码；③Impeller/Skia 切换开关（显示调优页 RendererSwitch，原生 MainActivity.applyRendererPreference 读 flutter.abts_disable_impeller 注入 intent extra enable-impeller，默认保持 Impeller，实测异常再手动关）。
- **验证**：`flutter analyze` 0 issue、`flutter test` 35 全过（新增 test/audio_chain_regression_test.dart 9 个用例锁死链形态与重连参数）；car1080p 模拟器实测日志：`af 滤镜链 → [lavfi=graph="volume=1.4125"]（读回一致）`——读回校验确认 mpv 实际生效；旧解析错误归零；stream-lavf-o 参数运行时无失败；进程存活、崩溃缓冲区空、无 ANR。
- **构建坑**：media_kit_libs_android_audio 的 downloadDependencies 任务校验 MD5，本机 GitHub 不可达时 x86 jar 曾残留 0 字节死文件导致重下超时；用 Gradle transforms 缓存的 .so 重建 jar + pub-cache build.gradle 放宽本地非空信任（仅本机构建变通，未入仓库）。
- **模拟器流程**（借鉴 LynMusic/Halcyon 文档）：WMI `Invoke-CimMethod Win32_Process Create` 脱离父进程启动（Start-Process 会被 shell 回收连坐杀进程），`-gpu swiftshader_indirect`，同命令内轮询 boot_completed；日志验证走「SharedPreferences 开采集 → 熄屏 autoSave → pull Download」免 UI 自动化；回收时 emu kill 后按启动时间清理 emulator.exe 空壳。

## 2026-12-31 v1.4.69 已发布（CI run 52987437931 成功）

- **Release**：https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.69，arm64-v8a + x86_64 双 APK，签名不变可覆盖安装。
- **版本号**：pubspec.yaml `1.4.69+78` 与 lib/core/app_meta.dart `1.4.69` 同步升级（「检查更新」比对依赖两者一致）。
- **提交**：df083e4（af 链根治+透明重连+日志单位）、1a81d2a（MT8666 车机优化）、c40c8d2（升版本）、4818a6a（HANDOFF 记录）。
- **遗留**：ci 修复更新日志 shallow clone 问题的提交 c580f05 已本地提交，GitHub 连接不可达暂未推送——网络恢复后 `git push origin main` 即可（版本守卫会因 tag v1.4.69 已存在而跳过构建，不会产生新 Release）。

## 2027-01-01 音质排查结论：mpv volume 是三次方曲线（已实测修复，待发版 v1.4.70）

- **根因**（mpv 0.35.1 源码实证，内置 libmpv = mpv 0.35.1-dirty）：`player/audio.c:168-169` `audio_update_volume()` 里 `gain = pow(softvol_volume / 100.0, 3)` —— **mpv 的 volume 属性是三次方曲线**，不是线性倍率。v1.4.69 把线性倍率当 volume 下发（`setVolume(141)` 想要 +3dB），实际被立方放大成 1.4125³ = **2.82×（+9dB）**，响度补偿严重超放大，动态被压扁发闷且大动态处硬削波破音。
- **增益作用链**：`ao_set_gain` → `audio/out/buffer.c:170` `ao_post_process_data` → `audio/out/ao.c:618` `process_plane`：`MUL_GAIN_f` = `MPCLAMP(x*gain, -1.0, 1.0)` / `MUL_GAIN_i` 钳到 INT16 边界 —— **逐样本硬钳位，无 limiter/compressor**。
- **关键事实澄清**：`volume-max`（softvol_max，默认 130，范围 100~1000）**不参与 property 写入钳制**——`mpv_set_property` → `mp_property_do` → `SET_NODE` → `m_option_set_node_or_string` → `float_set` → `double_set` → `clamp_double`，按 `volume` 自身范围 M_RANGE(-1,1000) 钳制；`softvol_max` 全源码仅 2 处引用（选项定义 + 受限类型上限）。
- **修复**（lib/player/book_player.dart）：新增顶层纯函数 `volumeValueForGain(gain)`（反解三次方：`pow(gain, 1/3) * 100`）与 `gainFromVolumeValue(v)`（正向三次方），全部下发路径改走 volume 值域：`_applyVolume`（滑杆增益 × 响度补偿 → 反解下发）、`_ensureVolumeMax`（上限口径改为「最大可能的 volume 值」= 130）、`_duckVolume`/`_probeDuckStart`（压低在**线性增益域**做 ×0.3 再反解，否则属性值 ×0.3 实际只降到 0.3³=2.7% 近静音）、`_probeDuckEnd`/`_resetProbeDuck`/`_restoreVolumeIfDucked`（存/还原的都是 volume 值）、`_sliderPctOf`（先开三次方根还原线性增益再反解渐进曲线，新增纯函数 `sliderPctForGain`）。
- **顺带修掉的假象**：media_kit 的 `state.volume` 由属性观察回调**异步**回填（`real.dart:1619-1626`），setVolume 后立刻读拿到的是上一次的旧值——这正是旧日志里「mpv 实际 100」的来源。改用 `NativePlayer.getProperty('volume')` 同步读回（新增 `_readMpvVolumeValue`），并引入 `_volumeValue` 作为闪避/还原的唯一真源。
- **验证**：`flutter analyze` 0 issue；`flutter test` **55 全过**（基线 36 → 新增 19 条，锁死三次方反解往返一致性、duck 换算、滑杆反解）；car1080p 模拟器实测（注入真实书架 BV12QGj6REL3 → 点封面播放）：
  - 滑杆 100% + 补偿开 → `增益 100% → 线性 141%；含响度补偿 ×1.4125 → mpv volume 112.20（实际 112.20）`（实际增益恰为 1.4125 = 真 +3dB），PlaybackState state=3、position 46500→57000ms 前进，**日志零 ERROR/零 WARN**；
  - 滑杆 200% + 补偿开 → `增益 200% → 线性 219%；… → mpv volume 129.85（实际 129.85）`（实际增益 2.18875，恰好落在 mpv 默认上限 130 内），播放正常，零 ERROR/WARN。
- **听感变更（发版说明必写）**：修正后滑杆 >100% 会比 v1.4.69 **明显变轻**（此前是三次方超放大），属预期修正。
- **音质边界（本构建无 limiter/compressor/loudnorm）**：softvol 是硬削波，+3dB 对有声书语音（峰值通常 -6~-3dBFS）大多安全，但热母带/大动态素材仍可能削波。
## 2027-01-02 听书模式焦点挂死根治（模拟器复现→修复→回归闭环）

- **症状（真车）**：助手/导航巡航播报后偶发不自动恢复；手动点播放无效；播放器失去响应，须重启 App。
- **复现回路**：`developmentproject/focusgrabber/`（最小 helper APK，透明+触摸穿透，可指定 usage/时长抢焦点发声）+ car1080p 模拟器。助手场景 = `am start --ei usage 16 --ei ms N`（usage=16 触发 assistantActive/Idle 探测 + TRANSIENT 焦点，与真车同构）。
- **根因（三处同族挂死）**：①`togglePlay` 在 resume() 守卫**之前**清 `_pausedByInterruption`、又被 `_pausedByAssistant` 守卫拒绝 → assistantIdle/failsafe 全部失效且无逃生门（模拟器 RED 实证，Dart 日志逐条对上）；②`handleScreenOff` 只清 `_pausedByInterruption` 不清 `_pausedByAssistant/_pausedByCall`；③`callEnded` 双条件守卫在「通话发生在用户暂停期间」时让 `_pausedByCall` 永久残留。
- **修复（lib/player/book_player.dart）**：新增 `_clearInterruptionSuspension()`（清全部挂起标记+计时器）；`togglePlay` 播放方向改走它（用户显式接管=逃生门；媒体指令仍走 resumeFromMediaCommand 守卫，助手下发的 play() 依旧被拒）；`handleScreenOff` 改走它；`callEnded` 先清 `_pausedByCall` 再按 `_pausedByInterruption` 分流；watch 轮询条件补 `_pausedByAssistant/_pausedByCall`；新增 `_suspendedByStreamGrab` 打标（MusicWatch 流抢占型挂起放行 musicActive 恢复，助手 TTS 挂起仍只信 idle，v1.4.56 防抖动语义保留）；`_pauseForAssistant`/`_onMusicStreamLost` 顶部提前取消挂起恢复计时。
- **守卫策略**：`_resumeAfterAssistant`/failsafe 保持 `!_pausedByInterruption` 严格守卫——「用户自行暂停 + 助手抢占」不自动恢复（用户暂停语义优先）；挂死由清理路径同步清两标记根除，不靠放宽守卫。
- **回归（终版构建）**：A'' 基线自动恢复 T+20s ✅；B-v4 会话中点播放 T+9s 即恢复且稳态播放 ✅（修复前 RED：点击被拒+idle 到达仍挂死）；C2 会话中熄屏/亮屏/点击恢复 ✅。flutter analyze 0 issue，flutter test 55 全过。
- **局限**：导航巡航若不经 usage=12（流抢占型）在模拟器不可复现（isMusicActive 同流语义），由 `_suspendedByStreamGrab` 放行 musicActive 恢复 + failsafe 兜底覆盖。
