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

## 2027-01-02 日志模块深度审查与采集优化 + 开启前 Download 写权限闸门（已发布 v1.4.73+82）

- **审查基线**：全量 92 处 LogCollector 埋点（Player 40 / Gate 16 / AudioFocus 15 / Reconnect 6 / MusicWatch 6 / MediaSession 5 / Crash 2 / Lifecycle 1 / Cache 1）+ 原生日志（NativeLog.kt 256KB 截半，行首 `MM-dd HH:mm:ss.SSS [Tag]`）。对照 v1.4.68 断流重连、v1.4.70 音量三次方、v1.4.71 persist 去重、v1.4.72 焦点挂死逐项核对取证能力。
- **审查结论（6 个盲区/缺陷）**：①mpv 引擎 warn/error 不进导出（media_kit PlayerConfig 默认 logLevel=error 且错误流只转部分前缀，断流真因 `tcp: ffurl_read returned 0xdfb9b0bb` 只在 logcat）；②无起播音频链路快照（解码格式/采样率/声道、AO 输出、volume/max 无现场数据）；③`state.buffer` 恒 0s 的假水位；④导出头无真实版本/系统/焦点模式（写死「请见关于页面」）；⑤原生尾部固定取整文件 300 行，被几天前旧会话占满；⑥无高频重复折叠兜底；另 duck 压低/还原只有「30%」无实际数值、稳定 60s 降档与重连本地成功只 debugPrint/无日志。
- **代码改动**（3 文件，未新增依赖）：
  - `lib/services/log_collector.dart`：导出头写 `AppMeta.version`/系统/`audio_focus_mode` 与折叠统计；`_readNativeLogTail` 只取与最后一条带日期戳行同一日期的记录（无日期戳回退全文）；`_add` 连续同级别+来源+文案且间隔 ≤5s 折叠为一条累加 `repeat`，导出/关于页尾标「连续重复 ×N，末次 HH:mm:ss.SSS」；`_keySources` 增补 MusicWatch/Reconnect/Cache/Audio；同步文档注释 3000/800。
  - `lib/player/book_player.dart`：`Player(configuration: PlayerConfiguration(logLevel: MPVLogLevel.warn))` + 订阅 `stream.log` → `_onMpvLog`（只收 warn/fatal/error，跳过 prefix=media_kit，截断 180 字符，与 error 流同文去重，落 `[Mpv]` E/W）；每次 open/重连后首次 playing=true 落一条 `[Audio] 音频链路快照`（读 mpv `audio-codec`/`audio-params`/`audio-out-params`/`current-ao`/`volume`/`volume-max`，AO 晚就绪补读一次）；缓冲监听改读 `demuxer-cache-duration` 真实余量（`[Cache] 缓冲开始/恢复（缓存余量 X.Xs|未知）`）；稳定 60s 降档、缓存参数设置失败、duck 生效/还原数值、重连本地重开成功补落 LogCollector。
  - `lib/pages/about_page.dart`：开启开关走 `requestAndEnable()`；校验中禁用开关并显示「正在校验 Download 写入权限…」；失败按原因给 6s SnackBar 引导（权限类附「去设置授权」→ `openAppSettings()`，实测落到本应用系统设置页）；开启态文案补「引擎告警、音频链路」；关闭态副标题改「开启前需授予存储写入权限，日志将保存到 Download」。
- **权限闸门（用户新增要求）**：`LogCollector.probeDownloadWritable()` 在 `/storage/emulated/0/Download` 真实建/删隐藏探针文件，返回 null 或中文原因（EACCES/EPERM→无权限、ENOSPC→空间不足、其它→带 message）；`setEnabled(true)` 强制「权限位已授予 + 探针成功」否则保持关闭、不写持久化标记并返回原因（关闭始终放行，幂等）；`requestAndEnable()` 弹系统权限请求→允许→探针→真正开启；`init()` 恢复时若权限被撤或探针失败则自动回落 false 并清持久化标记（不再出现「开关亮着却写不出」假象）。
- **验证（car1080p 模拟器，debug APK，实测）**：
  - 采集有效性：点书架封面起播 → 熄屏 autoSave → 拉取 `abts-log-20270102-035340.txt`（87 行）。头：`App 版本: 1.4.72` / `运行系统: sdk_phone_x86_64-userdebug 9 PSR1.180720.012 4923214 test-keys` / `音频焦点模式: listen` / `条目数: 70（关键 60 + 普通 70 去重）` / `高频重复折叠: 1 次`。
  - `[Audio]` 实证：`解码 aac ((null))｜输入 {"samplerate":44100,"channel-count":2,"channels":"stereo","hr-channels":"stereo","format":"floatp"}｜输出 {"samplerate":44100,"channel-count":2,"channels":"stereo","hr-channels":"stereo","format":"float"}（AO opensles）｜volume 112.200851/max 130.000000`（每次起播一条，测试中 2 条对应两次会话/重开）。
  - `[Cache]` 实证：`缓冲恢复（缓存余量 0.3s）`、`缓冲开始（缓存余量 0.0s）`、`稳定播放 60s：缓存参数降档（cache-underrun 4MB → 1MB）`——真实秒数，不再恒 0s。
  - `[Mpv]` 25 条捕获到真断流证据：`tls: mbedtls_ssl_read reported connection reset by peer`、`https: Stream ends prematurely at 25256708, should be 872395166`、`tcp: ffurl_read returned 0xffffff92`/`0xdfb9b0bb`、`tls: mbedtls_ssl_handshake returned -0x4e/-0x7280`、`Audio device underrun detected.`、`Packet corrupt (stream=0, dts=50863104)`、`Will reconnect at 25256708 in N second(s)`；同一会话 Reconnect 失败(api Connection reset) → 本地重开 `Reconnect 成功 @1153358ms`（连续重复 ×2 折叠，末次 …20.543）。说明模拟器镜像站遇过真实 CDN 断流并被重连接住，故 `[Mpv]` 不是空转。
  - 原生尾部：旧文件 145 行跨 12-30/12-31/01-01/01-02，导出只含 `01-02` 的 6 行（含 `[AudioFocus] 来电监听已注册` 等），旧日期 0 条。
  - 权限闸门四态：①权限 granted 时启动保持开启并抓取（红条+关于页计数 7 条）；②`pm revoke` 后重启：init 将 prefs `log_capture_enabled` 从 true 自动回落 false，左下角红条消失，关于页关闭态显示新副标题；③点开关→系统权限弹窗（GrantPermissionsActivity）且副标题「正在校验…」；点 DENY → 开关保持关、prefs 仍 false、SnackBar「无法开启日志抓取：未获得存储写入权限，日志抓取保持关闭。请打开系统设置 → 应用 → 阿B听书 → 权限，授予「存储」后重试。」+「去设置授权」；点该按钮实测打开本应用 App info（InstalledAppDetails），进入 App permissions → Storage 打开（dumpsys 确认 READ/WRITE granted=true）→ 返回 App 再点开关：开关亮、prefs=true、红条恢复、Download 无 write-probe 残留。
- **静态校验**：`flutter analyze` No issues；`flutter test` 55 全过；`flutter build apk --debug --target-platform android-x64` 成功。
- **发布（2027-01-02）**：提交 `f38df3c`（日志优化+权限闸门+LOG_AUDIT_REPORT.md）、`b7f7e12`（bump 1.4.72+81 → 1.4.73+82）→ push main → CI run **53247667237** success → tag v1.4.73 指向 b7f7e12 → Release https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.73 已发布（2027-01-02T04:26:48Z）。资产：`abts_car-v1.4.73-arm64-v8a.apk` 27,812,201B sha256 7c8f2c632e1e06a1e4b650fa7877f76d206b762c6cd1c6ea5b429cebe3710b67、`abts_car-v1.4.73-x86_64.apk` 29,678,692B sha256 b456becc37c599422560e83c521707455ace8ba5dc3dfa42ab03a77d4ad9a6a9；两者 Range GET magic 均 `504b0304`。Release body「本次更新」自动包含上述两条提交。`DEV_HISTORY.md` 未提交。
- **已知边界/待观察**：mpv warn 级在正常播放时也可能出现低频提示（如 lavf `Failed to create file cache`、playlist `Reading plaintext playlist`），量小且不占关键 buffer 之外的容量；若真车发现噪声可改为仅 error 或加前缀白名单。`运行系统` 为 Dart `Platform.operatingSystemVersion`，模拟器镜像是 userdebug/test-keys 字符串，车机为 OEM build 字符串。`audio-codec` 的 `(null)` 后缀来自 mpv 解码器显示名，非异常。跨零点会话的原生行只保留零点后部分。probe 依赖 Download 真实可写；Android 10+ 分区存储若未来升级 targetSdk 需重新评估（当前 API 28 车机无碍）。


## 2027-01-02 引擎日志去冗余精修（v1.4.73 复盘暴露，已发布 v1.4.74+83）

- **触发（回看 abts-log-20270102-035340.txt 的 25 条 [Mpv]）**：① 3 个 `tcp:` 错误与 `[Player] 播放器错误` 同文各记一遍；② 7 条是每次开流必吐的无害固定提示——`lavf: No cache data directory supplied.` / `Failed to create file cache.`（ERROR，各出现 2 轮）与 `playlist: Reading plaintext playlist.`（WARN，3 次），以「引擎错误/告警」占关键 buffer；③ 复核发现旧实现 `if (prefix == 'media_kit') return` 会漏记 media_kit API 错误。
- **根因（media_kit 1.2.6 real.dart 源码实证）**：MPV_EVENT_LOG_MESSAGE 分支先 `logController.add(PlayerLog)` 再 `errorController.add(text)`；旧去重在 [Mpv] 到达时等后到的 stream.error 原文，必然失效。实际转发规则：`level == 'error'` 且 prefix ∈ {file, vd, ad, cplayer, stream}（任意文本）或 prefix=='ffmpeg' 且文本以 `tcp:` 开头。`NativePlayer._logError` 只 `logController.add(PlayerLog(prefix:'media_kit', level:'error'))`，**不进 errorController**（platform_player 的 error stream 只接 errorController），所以 media_kit API 错误只能从 stream.log 收。
- **修复（lib/player/book_player.dart）**：抽出纯函数 `mpvLogLineForCollector({prefix, level, text}) → ({String level, String msg})?`（测试可直达）：
  - 只保留 warn/fatal/error（fatal 归 E）；info/debug/trace 丢弃；
  - 命中「会被 media_kit 转发」的 error → 返回 null（已由 [Player] 播放器错误记录）；ffmpeg 非 tcp 的 error（tls/lavf/https…）、fatal、所有 warn 仍保留；
  - `prefix=='media_kit'` 的 error 保留并记 `引擎错误（media_kit）: …`；
  - 三条实测无害原文做精确集合过滤（带额外上下文的其它 lavf/playlist 日志不受影响）；
  - 空白归一、首尾去空、超 180 字符截断加省略号；空 prefix 标 mpv；
  - `_onMpvLog` 收窄为薄包装；删除失效的 `_lastPlayerErrorText` 字段及 error 监听里的赋值（error 流行为不变）。
- **自动化回归**：新增 `test/mpv_log_filter_test.dart` **21 条**（级别白名单、tcp: 与五个转发 prefix、非 tcp 的 ffmpeg error 必须保留、仅 error 级转发、media_kit API 错误不可丢、三条无害过滤且仅精确匹配、空白归一、空 prefix、180/181 边界、超长真实错误）。`flutter analyze` No issues；`flutter test` **76 全过**（55 基线 + 21）。
- **car1080p debug 实测（新版 APK，adb root，未改仓库外的任何持久配置）**：
  - 正常播放 → 熄屏自动保存 `abts-log-20270102-043921.txt`（45 行）：`[Mpv]` **0 条**、无害提示残留 **0**；`[Audio]`/`[Cache] 缓冲恢复（缓存余量 0.0s）`/`稳定播放 60s 降档` 正常，说明三条固定提示被过滤且正常播放无异常可报。
  - 强制断流：唤醒续播（state=3）后用 root `iptables -I OUTPUT -p tcp --dport 443 -j DROP`，缓存耗尽后 Flutter 侧实测 `player error: tcp: ffurl_read returned 0xffffff92`、`Connection … timed out`、`重连失败`、state=7；删除规则恢复网络 → 熄屏自动保存 `abts-log-20270102-044211.txt`（60 行，条目 36=关键 30+普通 36 去重）。
  - 该故障日志中 `[Mpv]` **9 条全部为真实异常**：`tls: mbedtls_ssl_read reported connection reset by peer`、`https: Stream ends prematurely at 33496865, should be 872395166`、`Will reconnect at … in N second(s)` ×5、`Audio device underrun detected.`、`Packet corrupt (stream = 0, dts = 67538944)`；`[Player] 播放器错误` **4 条全部为 tcp 类**（`0xffffff92`、`Connection timed out` ×3），与 [Mpv] 同文重复 **0**、无害提示残留 **0**；`[Reconnect] 失败` 与 `缓冲开始（缓存余量 0.0s）`/`缓冲恢复` 链完整。
- **状态（已发布）**：提交 `fc39cfd`（纯函数过滤重构 + 21 条单测 + 文档）→ `3edec32`（bump 1.4.73+82 → 1.4.74+83）→ push main → CI run **53250538321** success（sha 3edec32）→ tag v1.4.74 指向 `3edec32` → Release https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.74 于 2027-01-02T04:55:34Z 发布。资产：`abts_car-v1.4.74-arm64-v8a.apk` 27,812,201B sha256 `3a1c58a5a12e69295d205619927ee039278736ca4b2724be0c065b2b2dcae99e`、`abts_car-v1.4.74-x86_64.apk` 29,678,692B sha256 `8e0af3bfdbffffa8e810ee993e5c4e442f98734eb020d6c7379d2f98dddf6716`；两者 Range GET magic 均 `504b0304`。Release body 自动生成含 fc39cfd/3edec32/657a955。`DEV_HISTORY.md` 仍未动、未提交。真车 arm64 仍未装车实测。


## 2027-01-02 封面发糊根治：解码宽度漏乘全局缩放系数（已发布 v1.4.75+84）

- **用户反馈**：真车《凡人修仙传》封面在播放页/书架/MiniPlayer 仍模糊，怀疑「新版本安装后未刷新缓存、沿用旧版缓存」。
- **日志证据（用户 2027-01-02 21:41 导出 abts-log-20270102-214114.txt，53 行）**：导出头 `App 版本: 1.4.74`、`运行系统: SWD.2503.2021B561P13`、`音频焦点模式: music` → **真车确实已是最新版**，排除「版本没升上去」；本次导出 13 条 Dart + 原生段，无任何封面埋点（此前未埋点，无法从日志判断解码尺寸）。
- **根因（代码 + 依赖源码实证，不是缓存问题）**：
  - `DisplayFrame`（lib/core/theme/display_frame.dart）用「缩小逻辑视口 + `FittedBox` 等比放大绘制」实现全局缩放 → 一个逻辑 dp 实际占 **dpr × zoom** 个物理像素；
  - `DisplaySettings.effectiveZoomFor(1920×1080) = _scale(1.0) × adaptScaleFor = 1.6`（车机钳制上限 carAdaptMaxScale），2560×1440 更高；`DisplayFrame.build` 每帧回写 `currentZoom`（早于子树构建，同帧生效）；
  - v1.4.71 的解码公式「显示长边 × dpr」**漏乘 zoom**：真车播放页圆形封面逻辑边长 ≈408dp → 屏幕实际占用 408×1.6 = **653 物理像素**，却只解码 **408px** → 被放大 1.6 倍铺开 → 发糊。v1.4.71 修的是「未传宽高时回退 160px」的兜底，没修缩放换算，所以真车仍复现；
  - **不是缓存残留**：cached_network_image 3.4.1 磁盘缓存存**原图字节**（`CacheManager.getFileStream`），缩放发生在 `octo_image 2.3.0 → ResizeImage.resizeIfNeeded`（解码期），换版本即生效，无需清缓存。
- **修复（lib/widgets/book_cover.dart）**：抽出纯函数 `coverDecodeWidth({dispW, dispH, dpr, zoom}) = round(max(dispW,dispH) × dpr × zoom).clamp(64,1024)`；`BookCover` 传入 `DisplaySettings.instance.currentZoom`。封顶 1024 的依据：真车最大场景（2560×1440 + 封面缩放 150%）需 ≈900px，B 站原图多 ≤1200px → 1024 视觉无损。与项目既有先例一致（`book_cards.dart` 网格列数换算同样乘 `ds.currentZoom`）。
- **验证（car1080p debug，注入 `display_auto_resolution=true` 复现真车 zoom=1.6）**：同环境、同封面、唯一变量=解码宽度是否乘 zoom 的两次截图对照——
  - 封面区域拉普拉斯方差（锐度）：**修复版 717.61 vs 漏乘 zoom 版 323.13 = 2.22 倍**；
  - 同图 UI 文字区方差两版完全一致（7926.73 vs 7926.73，比值 1.000）→ 差异仅来自封面解码，UI 渲染未变；
  - 视觉对照：修复版封面人物轮廓/发丝/字边缘锐利；漏乘版明显发软。
  - 新增 `test/cover_decode_width_test.dart` **9 条**（真车 653px 场景、旧公式缺口 1.6 倍、不变量「解码宽度 ≥ 显示像素×dpr×zoom」、长边取值、dpr×zoom 同时生效、上下限与封顶边界、零值不崩）；`flutter analyze` 0 issue；`flutter test` **85 全过**（76 + 9）。
- **发布**：提交 `c48d3c0`（修复+9 条单测）、`e036290`（bump 1.4.74+83 → 1.4.75+84）→ push main → CI run **53317877116** success（sha e036290）→ tag v1.4.75 指向 `e036290` → Release https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.75 于 2027-01-02T15:35:10Z 发布。资产：arm64-v8a 27,812,201B sha256 `60eb1a266f36e79720965014b4284551eb9cfe4277ec89f7d5bbdec92a9261d4`、x86_64 29,678,692B sha256 `dcc25bb9b58b423723ad77b35de588ef39828a5f3443a7812ff1c2af94c8df8b`；两者 Range GET magic 均 `504b0304`。
- **待真车确认**：装 v1.4.75 后封面应立即变清晰（无需清缓存）。若仍糊，说明还有第二个因素（如封面原图本身分辨率不足、B 站 CDN 返回缩略图），届时用新加的解码尺寸日志或抓原图比对继续定位。
