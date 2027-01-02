# 阿B听书 Car · 日志模块深度审查与采集优化报告

- 日期：2027-01-02（基于 `f642fa7` v1.4.72+81；**已发布 v1.4.73+82**：提交 `f38df3c` + `b7f7e12`，CI run 53247667237 success，Release https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.73）
- 后续精修：附录 A（v1.4.73 实测导出复盘暴露的引擎日志冗余/漏记风险修复，**已发布 v1.4.74+83**：提交 `fc39cfd` + `3edec32`，CI run 53250538321 success，Release https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.74）
- 审查对象：`lib/services/log_collector.dart`、`lib/player/book_player.dart`、`lib/services/audio_focus.dart`、`lib/pages/about_page.dart`、`lib/main.dart`、`lib/player/bili_audio_handler.dart`、`lib/services/device_service.dart`、`android/.../NativeLog.kt` / `MainActivity.kt`、media_kit 1.2.6 源
- 依据：`DEV_HISTORY.md`（盘点至 v1.4.57，为用户原有未跟踪文件，本轮未改动）、`HANDOFF.md`、git 全量 132 条提交、模拟器实测导出日志

---

## 一、结论摘要

1. **日志骨架是有效的**：双缓冲（普通 3000 / 关键 800）+ 原生独立落盘 + 熄屏自动保存，成功支撑了门闩、焦点、断流、音量几轮攻坚。全库共 **92 处** LogCollector 调用点，覆盖 9 个来源。
2. **但它只擅长记录「App 自己的决策」，不擅长回答「修复到底有没有生效」**。审查发现 6 个取证盲区 + 1 个权限入口缺陷：mpv 引擎层不可见、无音频链路快照、缓冲水位恒 0s 假数据、导出头无环境、原生尾部被旧会话占满、重复日志无折叠；关于页开日志只查权限位、异常还返回 true，Download 实际写不进去也能「开启成功」。
3. **本轮已全部处置并实测**：新增 mpv warn/error 采集、起播音频链路快照、真实缓存余量、自证导出头、最近会话原生尾部、高频重复折叠、关键源扩展；并把「开启前校验 Download 写权限、无权限引导授权、授权后才能开启」做成服务层强制闸门 + 页面引导。`flutter analyze` 0 issue、`flutter test` 55 全过、debug APK 构建成功，car1080p 模拟器实测通过（含一次真实 CDN 断流被 `[Mpv]` 完整记录）。
4. **发布状态**：已按用户确认升版本 v1.4.73+82、push main、CI 成功并发布 Release（arm64-v8a 27,812,201 字节 + x86_64 29,678,692 字节双资产，magic 均为 `504b0304`）。**未验证项**：真车（长安 MT8666 / arm64 发行包）未装车实测。

---

## 二、全部历史版本优化历程回顾

> 时间线取自 git 提交主题与正文、`DEV_HISTORY.md`、`HANDOFF.md` 历史记录。本地 tag 只到 v1.4.63（之后由 CI 远端创建），v1.4.64~v1.4.72 以提交与 HANDOFF 为准。

### 2.1 阶段总览

| 阶段 | 版本与日期 | 主要优化 | 对日志采集的意义 |
|---|---|---|---|
| ① 车机化立项 | v1.4.0~v1.4.15（11-16~11-17） | 车机专用布局、显示系统/缩放、启动兜底、全屏 | 无日志需求；靠截图验证 |
| ② 合规与缓存 | v1.4.11~v1.4.14（11-17） | 清理缓存、检查更新、免责声明、7 天临时缓存 | 同上 |
| ③ 熄火播放治理（最长攻坚线） | v1.4.15~v1.4.35（11-18~11-28） | v1.4.21 熄火不自动播；v1.4.25 恢复沉浸式全屏；v1.4.27 断流重连绕过门闩修复 + 墙钟休眠判定；v1.4.30 mpv 动态缓存 30→60s；v1.4.34 门闩原生持久化写错文件；v1.4.35 熄火/上电根治 + 原生日志取证 + 全局抓取提示 | 「熄火后为什么自己响了」必须看到 App 被冻结/被广播唤醒后的原生轨迹 → 催生 NativeLog 与 Gate 埋点 |
| ④ 日志与诊断体系建立 | v1.4.33~v1.4.36（11-26~11-28） | v1.4.33 关于页「日志抓取」上线（AudioFocus/Player/Lifecycle 埋点，txt 导到 Download）；v1.4.34 熄火自动保存 + 双缓冲；v1.4.35 原生日志独立落盘 `abts-native-log.txt`；v1.4.36 容量提升（普通 2000/关键 500/原生 300，v1.4.56 再扩至 3000/800） | 本模块本身；后续所有音频攻坚的基础设施 |
| ⑤ 音频焦点与打断 | v1.4.26~v1.4.39（11-23~12-02），v1.4.56~57、v1.4.72 继续根治 | v1.4.26 减少偶发自动暂停；v1.4.29 焦点抖动修复 + 导航 ducking + 来电/助手暂停；v1.4.37 音乐/听书双模式设计；v1.4.39 听书助手唤醒立即暂停；v1.4.57 导航 usage 探测、两模式来电/助手、只信 idle；v1.4.72 挂死根治 | 全靠原生 Focus/MusicWatch 带 usage 快照 + Dart AudioFocus/Gate/Player 日志定位；日志成为核心证据 |
| ⑥ 视觉与交互迭代 | v1.4.40~v1.4.55（12-04~12-09），v1.4.56~62、v1.4.64~66、v1.4.71 | v1.4.40~45 封面流光动态取色；v1.4.46 语音唤醒轮询修复 + 封面取色随机；v1.4.47~48 分辨率智能适配 + 持续播放资源优化；v1.4.49~51 MiniPlayer/侧栏；v1.4.55 UI 拟物化；v1.4.56~57 缝带/弹层/目录字号；v1.4.59~66 立体封面阴影/自适应拉伸；v1.4.71 封面解码宽度修复 + 门闩刷盘去重 | 视觉观感不适合强行埋点（依赖真车截图），**但** v1.4.46 唤醒、v1.4.71 刷盘挤占日志是日志相关；v1.4.71 实证 100s 双写 160 条 persist 刷爆关键 buffer |
| ⑦ 构建/体积/音质工程 | v1.4.38~v1.4.52，v1.4.53~54，v1.4.68~71 | v1.4.52 停发 arm32/universal、混淆、R8；v1.4.53 响度补偿+限幅器（后证实构建无该滤镜）；v1.4.54 缓冲 60s 抗 CDN 波动；v1.4.68 断流重连无感化；v1.4.69 af 链失效根治（后证明 af 方案整体不可用）+ reconnect_at_eof + 音量日志单位统一 + MT8666 优化；v1.4.70 mpv volume 三次方反解真 +3dB；v1.4.71 封面；v1.4.72 焦点挂死 | 断流靠 logcat mpv 证据、音量靠读回 + logcat；这两项原有导出日志都**缺**底层证据 → 本轮直接补上 |

### 2.2 关键版本逐条（带提交证据）

| 版本 | 提交 | 内容 | 取证方式（当时） |
|---|---|---|---|
| v1.4.21/25/27/30/34/35 | 2efd5f2/6598bbb/e3388d5/c848d0b/9f3388e/dfe93b4 | 门闩反复：熄火自动播→原生 marker 写错文件→根治；断流重连不得绕过门闩；原生日志取证 | NativeLog（ScreenEvent/BOOT/MEDIA_PAUSE）、Gate 日志、`abts_play_gate` marker |
| v1.4.26~v1.4.30 | ef5ba8b/14e488c/7dd9377 | 自动暂停/焦点抖动/导航 duck/来电助手 | 原生 Focus/MusicWatch |
| v1.4.33~v1.4.36 | d5a2054/67b23b5/9079da7 | 日志抓取上线、熄火自动保存+双缓冲、原生落盘、扩容 | — |
| v1.4.46 | 09fb2b8 | isMusicActive 每秒轮询（连续 2 次确认、3s 复查）+ usage 探测取证 | 原生 MusicWatch musicActive/musicInactive |
| v1.4.53 | 63f542d | 响度补偿默认开 + alimiter/压缩器 | 读回 mpv volume + logcat（后证实滤镜不在构建内） |
| v1.4.54 | bb834e0 | 初始缓冲 30s→60s、demuxer-max-bytes 64→128MB、underrun 2→4MB、稳定 60s 降回 1MB | 缓冲日志（旧实现水位恒 0s，误导） |
| v1.4.56 | 669ea49/2b8d61d | 助手暂停修复、崩溃诊断与音频日志补足 | Crash E 级、AudioFocus 15 事件、MusicWatch 探测 |
| v1.4.57 | 4dd76a3 | 导航播报压低（两模式）、助手/来电恢复只信 idle、封面设置迁移一次性标记 | usage 快照 + navigationActive/Idle/assistantIdle |
| v1.4.68 | 0fbb1e7 | 断流重连无感化：透明续读 + 先落位再起播 | **外部证据**：adb logcat `tcp: ffurl_read returned 0xdfb9b0bb`（AVERROR_EOF）——LogCollector 导出不含 |
| v1.4.69 | df083e4/1a81d2a/c580f05 | af 链失效根治（随后证实 lavfi 打开媒体即失败）、补 `reconnect_at_eof=1`、音量日志统一滑杆口径、MT8666 优化（背景预模糊/封面解码限制/Impeller 开关） | logcat + 读回 af/volume |
| v1.4.70 | f3f464f | mpv volume 三次方反解，响度补偿真正 +3dB；`_sliderPctOf` 反解滑杆百分比 | 真车日志滑杆→线性→mpv volume（实际读回）+ 模拟器 position 前进 |
| v1.4.71 | 0f8cb4d | 封面解码宽度按真实约束推导（发糊回归修复）；**顺带修门闩刷盘**：markUserActive 状态去重（真车 100s 双写 160 条 persist 刷爆关键 buffer、磨损存储） | 真车截图 + 日志统计（160/160 persist） |
| v1.4.72 | f642fa7 | 听书模式打断挂死根治：`_clearInterruptionSuspension`、togglePlay 逃生门、熄屏/来电清理、看守卫严格 | 模拟器复现 + Gate 拒绝日志 + assistantIdle 到达却无恢复（**靠日志缺失反推**） |

### 2.3 历史缺陷 → 当时取证依赖 → 本次审查暴露的缺口

| 历史缺陷 | 当时有效证据 | 原日志体系是否直接可得 | 本轮处置 |
|---|---|---|---|
| 熄火后自动播放 | 原生 ScreenEvent/MEDIA_PAUSE/Gate 锁门闩 | 可得，但导出原生尾部混入几天前旧会话，当次会话仅零星几条 | 原生尾部只取最近日期会话（实测 145 行→6 行全是当日） |
| 断流 3 分钟一次、跳回开头 | adb logcat 的 mpv tls/tcp/EOF 与重连细节 | **不可得**（默认 logLevel=error，导出无 mpv 日志，须连 adb） | `MPVLogLevel.warn` + `stream.log` → `[Mpv]`，实测捕获真实断流 |
| 音量/响度是否真生效 | 读回 mpv volume + 源码推算三次方 | 部分可得；无解码/输出链路、无 duck 实际数值 | `[Audio]` 起播快照 + duck 生效/还原数值日志 |
| 缓冲/卡顿归因 | Cache 缓冲翻转日志 | **假数据**：水位恒 0s | 改读 `demuxer-cache-duration` 真实余量 + 60s 降档落日志 |
| 焦点挂死/恢复 | 原生 MusicWatch usage 快照 + Dart AudioFocus/Gate | 大体可得；MusicWatch/Reconnect/Cache I 级未入关键 buffer | 白名单增补 MusicWatch/Reconnect/Cache/Audio |
| persist 刷屏 | 日志条数统计 | 诱发原因：模块自身无折叠兜底 | `_add` 5s 同文折叠 ×N + 导出折叠统计 |
| 真车日志归因版本/模式 | 文件名时间 + 内容猜 | 导出头写死「请见关于页面」 | 写真实版本/系统/焦点模式 |
| 封面/UI 观感 | 真车截图 | 不适合文本日志 | 不硬埋点（正确取舍） |
| 权限/落盘 | 关于页只查权限位，catch 返回 true | 「Runtime 权限授予但 Download 实际不可写」可假开启 | 探针实测写入 + 强制闸门 + 引导授权 |

---

## 三、审查：日志体系基线

### 3.1 采集链路

```
Dart  LogCollector.i/w/e(source,msg)
        ├─ _entries  普通缓冲 3000 条 FIFO（全部级别）
        ├─ _keyEntries 关键缓冲 800 条（W/E 级 或 source∈_keySources）
        ├─ 导出 = 二者按 seq 去重排序 + 原生尾部（≤300 行）
        └─ 触发：关于页「停止并保存」手动 export()；熄屏/退出 autoSave()（best-effort，成功清空）
Kotlin NativeLog.append(tag,msg) → filesDir/abts-native-log.txt（MM-dd HH:mm:ss.SSS [Tag] msg）
        └─ 音频焦点四分支 + usageSnapshot、MusicWatch、Gate 锁门闩、ScreenEventReceiver、媒体按键、来电监听
```

### 3.2 埋点画像（改造前 92 处）

| source | 处数 | 级别 | 作用 | 改造后关键缓冲 |
|---|---|---|---|---|
| Player | 40 | I 26 / W 12 / E 2 | 播放状态翻转、增益/duck/探测、断流错误、恢复尝试 | 仅 W/E 自动进 |
| Gate | 16 | I 10 / W 6 | 门闩持久化/冷启动锁、媒体指令放行与拒绝 | 白名单 |
| AudioFocus | 15 | I 15 | 焦点四分支 + 来电 + usage 探测（music/mic/assistant/navigation） | 白名单 |
| Reconnect | 6 | I 2 / W 3 / E 1 | 重连放弃/成功/失败/落位偏差 | 新增白名单 |
| MusicWatch | 6 | I 5 / W 1 | 原生音乐流中断复查/忽略判定 | 新增白名单 |
| MediaSession | 5 | I 5 | 系统媒体会话回调 | 白名单 |
| Crash | 2 | E 2 | Flutter 全局异常、Dart 未捕获异常 | W/E 自动进 |
| Lifecycle | 1 | I 1 | App 生命周期变化 | 白名单 |
| Cache | 1 | I 1 | 缓冲开始/恢复 | 新增白名单 |

---

## 四、审查发现与处置

| 编号 | 问题 | 严重度 | 证据/后果 | 处置 |
|---|---|---|---|---|
| D1 | mpv 引擎日志不进导出 | 高 | media_kit `PlatformPlayer.logLevel` 默认 `MPVLogLevel.error`，native 仅对少量 `stream.error` 前缀上报；v1.4.68 断流根因仅存在于 logcat | `PlayerConfiguration(logLevel: MPVLogLevel.warn)` + 订阅 `stream.log`，新增 `[Mpv]` |
| D2 | 无起播音频链路快照 | 高 | 不知道实际解码采样率/位深/声道、AO 输出、volume-max；音质只能看源码猜 | 每次新开媒体/重连后首次起播读 mpv `audio-codec` / `audio-params` / `audio-out-params` / `current-ao` / `volume` / `volume-max`，落 `[Audio]` |
| D3 | 缓冲水位恒 0s | 高（误导） | `_player.state.buffer` 未回填；真车日志出现「回填 0s」 | 改读 `demuxer-cache-duration`；未知时记「未知」不编造 |
| D4 | 导出头无环境 | 中高 | 写死 `App 版本: 请见关于页面`，真车日志无法自证版本/模式 | 写 `AppMeta.version`、`Platform.operatingSystemVersion`、`audio_focus_mode`、折叠统计 |
| D5 | 原生尾部被旧会话占满 | 中 | 整文件尾部 300 行；本次实测旧文件 145 行跨 4 个日期，当次仅 1 行 | 只取与最后一条带日期戳行同一日期的记录；异常格式回退全文 |
| D6 | 无高频重复折叠 | 中 | v1.4.71 真车 160 条 persist 把关键 buffer 挤空；源头已修但模块无兜底 | 连续同级别+来源+文案且间隔≤5s 合并累加 `repeat`，尾标「连续重复 ×N，末次时间」；导出头给折叠总次数 |
| D7 | 若干修复点取证不完整 | 中低 | duck 压低/还原只有「30%」；稳定 60s 降档、缓存参数失败、重连本地重开只 debugPrint 或缺失 | 补数值日志与 Cache/Reconnect 落点 |
| D8 | I 级诊断事件不在关键 buffer | 中 | MusicWatch/Reconnect 成功/Cache 翻转/音频快照可能被普通日志淘汰 | `_keySources` 增补 MusicWatch、Reconnect、Cache、Audio |
| D9（用户新增要求） | 开启日志未验证 Download 实际可写 | 高 | 关于页只查 `Permission.storage`，异常 catch 返回 true；权限位≠真实可写；服务层无闸门 | `probeDownloadWritable()` 真实写探针；`setEnabled(true)` 强制校验；`requestAndEnable()`；`init()` 回落；关于页引导 |

---

## 五、改动明细（4 文件，未新增依赖）

### 5.1 `lib/services/log_collector.dart`
- 导出头：版本/系统/焦点模式/折叠统计；原生段标题改「最近会话 N 行」。
- `_readNativeLogTail`：以最后带日期戳行的日期为准筛选当日原生行。
- `_add`：5s 连续同文折叠（共享对象引用，关键/普通双侧生效，不占额外容量）；`_render` 供导出与关于页复用。
- 文档/注释同步 3000/800 与折叠/自证机制。
- 权限与闸门（详见第六节）。

### 5.2 `lib/player/book_player.dart`
- 播放器构造启用 warn 级引擎日志；`setup()` 订阅 `stream.log` → `_onMpvLog`。过滤规则已抽为纯函数 `mpvLogLineForCollector`（v1.4.74 精修，见附录 A）：
  - 只收 `warn/fatal/error`；info/debug/trace 丢弃；
  - 已由 media_kit 转发到 `stream.error` 的 mpv error（`level=='error'` 且 prefix∈{file,vd,ad,cplayer,stream}，或 prefix=='ffmpeg' 且文本以 `tcp:` 开头）→ 引擎侧不重复记，由 `[Player] 播放器错误` 负责；
  - `prefix=='media_kit'` 的 API 错误只进 stream.log、不进 stream.error → 保留为 `引擎错误（media_kit）: …`；
  - 三条实测无害固定提示（`Reading plaintext playlist.` / `No cache data directory supplied.` / `Failed to create file cache.`）精确过滤；
  - 空白归一、空文本丢弃、超 180 字符截断加省略号；
  - warn→`[Mpv] W`，error/fatal→`[Mpv] E`（E/W 自动进关键 buffer）。
- 新增 `_mpvProp`、`_logAudioSnapshot`：起播触发（每媒体一次，暂停恢复不重复；AO 晚就绪补读一次）；入口 `Audio` I 级但白名单进关键 buffer。
- `_logBufferingEvent`：缓冲开始/恢复记真实缓存余量；关闭抓取时不读属性。
- `_startCacheRamp` 稳定 60s 降档落 `[Cache] I`；`_applyMpvCache` 失败落 `[Cache] W`。
- `_duckVolume` 成功落「焦点 duck 生效：滑杆音量 x% → y%」；`_restoreVolumeIfDucked` 还原后落「焦点 duck 还原：滑杆音量 → x%」。
- `_reconnect` 本地缓存重开成功补 `[Reconnect] 成功（本地缓存重开）@ms`；四处新开媒体（本地/在线/重试/重连候选）重置快照标记。

### 5.3 `lib/pages/about_page.dart`
- 开启走 `requestAndEnable()`；`_checkingPermission` 期间开关禁用 + 副标题「正在校验 Download 写入权限…」，防连续点击叠加弹窗。
- 失败给 6s SnackBar：权限类文案含「系统设置 → 应用 → 阿B听书 → 权限，授予存储后重试」+「去设置授权」按钮（`openAppSettings()`）；非权限类（空间不足/只读等）给具体原因。
- 副标题/说明文案更新为含引擎告警、音频链路、开启前需存储权限。

### 5.4 `HANDOFF.md`
- 追加本轮完整记录（审查、代码、权限闸门、实测、边界）。

---

## 六、新增要求落实：Download 写权限闸门

### 6.1 设计
```
用户点「开启日志抓取」
   └─ about_page._onToggle(true)
        └─ LogCollector.requestAndEnable()
             ├─ Permission.storage.request()      ← 无权限：系统弹窗询问；拒绝/异常 → 返回原因，保持关闭
             ├─ 已允许 → setEnabled(true)
             │     ├─ _hasStoragePermission() 必须 true
             │     ├─ probeDownloadWritable()：/storage/emulated/0/Download/.abts-log-write-probe-<ms> 写入+校验存在+立即删除
             │     ├─ 返回 null → 置 enabled、清空旧 buffer、写 log_capture_enabled=true、通知全局
             │     └─ 返回原因 → 不置位、不写持久化标记
             └─ 失败：SnackBar 引导（权限类给「去设置授权」直达本应用系统设置页）
App 启动 LogCollector.init()
   └─ 若持久化标记为 true：权限位被撤 或 探针失败 → 自动回落 false 并清除持久化标记
```
- 判据是「真的写成功」：目录不存在/只读/分区存储/空间不足都会在探针阶段暴露，不会出现开关亮着却写不出。
- 关闭不需要权限、幂等；探针文件隐藏名且即建即删，实测残留计数 0。

### 6.2 实测四态（car1080p 模拟器，debug APK）
| 场景 | 操作 | 观察结果 |
|---|---|---|
| 已授权启动 | 预置 WRITE/READ granted=true、prefs=true → 启动 | 左下角红条「日志抓取功能开启中…」，关于页开关开、显示已记录 7 条 |
| 权限被撤销后重启 | `pm revoke` 两权限 → 强停 → 启动 | init 自动把 prefs `log_capture_enabled` 从 true 改 false；红条消失；关于页关闭并显示新副标题 |
| 拒绝授权 | 点开关 → 系统弹窗（GrantPermissionsActivity）→ DENY | 弹窗期间副标题「正在校验 Download 写入权限…」开关禁用；拒绝后仍关、prefs=false、权限 granted=false；SnackBar「无法开启日志抓取：未获得存储写入权限，日志抓取保持关闭。请打开系统设置 → 应用 → 阿B听书 → 权限，授予「存储」后重试。」+「去设置授权」 |
| 授权后重试 | 点「去设置授权」→ 实测落到本应用 App info → Permissions → Storage 打开（dumpsys 确认 READ/WRITE granted=true）→ 返回 App 重点开关 | 开关亮起、prefs=true、红条恢复、关于页「已记录 0 条」开始计数、Download 无 write-probe 残留 |

---

## 七、采集优化实测证据（debug x86_64 APK，car1080p）

- 构建：`flutter build apk --debug --target-platform android-x64` 成功；`flutter analyze` No issues；`flutter test` 55 全过。
- 流程：装包 → root 注入/改写 prefs（`play_allowed=true`、`log_capture_enabled=true`、`audio_focus_mode=listen`）→ 点书架《黑粉穿越斗罗》起播 → 熄屏触发 autoSave → 从 Download 拉取 `abts-log-20270102-035340.txt`（87 行）。
- 导出头实测：
  ```
  === 阿B听书 日志导出 ===
  App 版本: 1.4.72
  运行系统: sdk_phone_x86_64-userdebug 9 PSR1.180720.012 4923214 test-keys
  音频焦点模式: listen
  导出时间: 01-02 03:53:40.032
  条目数: 70（关键 60 + 普通 70 去重）；高频重复折叠: 1 次（同一行末尾标「连续重复 ×N」）
  ```
- `[Audio]` 快照（起播后由 playing=true 首次触发）：
  ```
  音频链路快照：解码 aac ((null))｜输入 {"samplerate":44100,"channel-count":2,"channels":"stereo","hr-channels":"stereo","format":"floatp"}｜输出 {"samplerate":44100,"channel-count":2,"channels":"stereo","hr-channels":"stereo","format":"float"}（AO opensles）｜volume 112.200851/max 130.000000
  ```
  印证 v1.4.70：滑杆 100% × 响度补偿 1.4125 → 三次方反解 112.20，读回 112.200851，且 volume-max=130 足够。
- `[Cache]`：`缓冲恢复（缓存余量 0.3s）`、`缓冲开始（缓存余量 0.0s）`、`稳定播放 60s：缓存参数降档（cache-underrun 4MB → 1MB）`——水位为真实秒数。
- `[Mpv]` 25 条，实测抓到一次完整断流链：
  `tls: mbedtls_ssl_read reported connection reset by peer` → `https: Stream ends prematurely at 25256708, should be 872395166` → `tcp: ffurl_read returned 0xffffff92` → `tcp: ffurl_read returned 0xdfb9b0bb`（AVERROR_EOF）→ `Audio device underrun detected.` → `Packet corrupt (stream = 0, dts = 50863104)`；同会话 `Reconnect 失败(API connection reset)` 后 `成功 @1153358ms（连续重复 ×2，末次 …20.543）`。说明 `[Mpv]` 链路在真实流环境下工作，不是空转。
- 原生尾部：旧文件 145 行（12-30:3 / 12-31:65 / 01-01:76 / 01-02:1），导出只含 01-02 的 6 行（含 `[AudioFocus] 来电监听已注册`），旧日期 0 条。
- 权限闸门四态见第六节。

---

## 八、如何用这份日志判定「修复/新增功能是否有效」

| 关注点 | 在导出日志里搜 | 有效表现 | 异常信号 |
|---|---|---|---|
| 起播/音质链路 | `[Audio] 音频链路快照` | 解码器、输入/输出采样率、声道、format、AO、volume/max 均有实物值；输出与预期一致（如 44.1k stereo float→opensles；若重采样到 48k 也可从输出看出） | 大量「未知」、输出 rate/channels 与输入不符、volume 读回小于应发值（被钳）、max 不足 |
| 响度补偿/增益 | `增益 … → 线性 … → mpv volume …（实际 …）` | 下发值与实际读回一致；含响度补偿 ×1.4125 生效（v1.4.70：100%→112.20） | 实际明显偏小/仍为 100 附近（被钳） |
| 导航/系统提示压低 | `[AudioFocus] navigationActive/ducked`、`焦点 duck 生效：滑杆音量 x% → y%`、`探测压低：滑杆音量 …` | 事件后立刻压到约 30%；结束后有对应「焦点 duck 还原：滑杆音量 → x%」或「探测还原」 | 只有压低没有还原、压后仍 100% |
| 断流与自有重连 | `[Mpv] 引擎告警（ffmpeg）`、`[Player] 播放器错误`、`[Cache] 缓冲开始/恢复`、`[Reconnect]` | 先有 tls/tcp 细节，再有 error/重连；结果是 `[Reconnect] 成功 @…ms` 或 `成功（本地缓存重开）`，且缓冲余量回升 | 有错误无成功、`自动重连失败，停止恢复`、恢复位置偏差重试日志、反复 `缓冲开始` |
| 缓冲调优 | `[Cache]` | 起播 `缓冲恢复（缓存余量 x.x s）`、`稳定播放 60s：缓存参数降档` 出现一次 | 余量长期 0.x s 抖动、频繁 underrun / 降档未出现 |
| 助手/来电/焦点挂起恢复 | `[AudioFocus] assistantActive/Idle/callStarted/Ended`、`播放状态 → 暂停（助手挂起／来电挂起／打断挂起）`、`[Gate] UI resume() 被拒` | 挂起原因标注正确，idle/GAIN 后出现 `→ 播放（常规）`；用户点播放后恢复而非一直被拒 | 事件到达后长期无恢复、Gate 拒绝刷屏、状态仍停暂停 |
| 熄火门闩 | `[Gate]` + 原生 `[ScreenEvent] BOOT_COMPLETED/SCREEN_OFF` `锁门闩` | 原生段只有当次会话；熄屏后锁、用户操作后 `persist playAllowed=true` 各一次 | 无用户操作却 `放行`、persist 刷屏（折叠 ×N 出现且与触摸次数不符） |
| 日志自身健康 | 头部「高频重复折叠: N 次」、行尾「连续重复 ×N」 | 偶发少量重复折叠；关键 buffer 中保留各阶段事件 | 单行 ×N 极大（说明源头在刷屏，需修源头而非只靠折叠） |

---

## 九、遗留边界与后续优化建议

1. **真车验证优先**：本机只能验证 debug x86_64 / Android 9 模拟器；arm64 发行包与长安车机尚未实测。建议装车跑一轮完整「起播—导航播报—助手—来电—断流—熄屏—解锁」并导出日志，按第八节对照。
2. **`[Mpv]` 噪声预算**：实测正常起播即出现 `lavf: No cache data directory supplied.` / `Failed to create file cache.`（E 级）与 `playlist: Reading plaintext playlist.`（W 级）。它们不影响播放但会在关键 buffer 占位；若真车日志噪声比例高，可把 lavf 这两条降为不记或白名单化，或整体改回仅 error。本次保留是因为能证明缓存/引擎真实状态，且量级很低。
3. **Android 10+ 分区存储**：当前目标车机/模拟器 Android 9（API 28），Download 直写与探针成立。若未来支持 Android 10+ 车机，WRITE_EXTERNAL_STORAGE 不再允许直接写公共 Download，探针会正确拒绝开启但用户无法通过授权解决，届时需改走 MediaStore 或应用专属外部目录；这属于兼容性演进，不在本轮改动范围。
4. **跨零点会话**：原生尾部只取最后日期，跨零点仍在运行的会话会丢失零点前原生行（Dart 日志不受影响）。后续可在 NativeLog 追加启动/会话标记以精确分段。
5. **守卫静默路径**：v1.4.72 根因已修，但 `_resumeAfterAssistant` 等守卫若未来再拒收，目前仍不会专门记一行；可考虑仅在 failsafe 到期且标记不一致时落一条 W 作为自证（低频）。本轮未加避免噪声。
6. **自动化测试**：现有 55 条测试全部通过，但未新增针对 LogCollector 折叠/探针/头部格式的单测（其依赖 SharedPreferences、path_provider 与设备路径，需可测试性重构）。本轮以模拟器实测佐证，建议后续抽纯函数补测。
7. **流程（已完成）**：提交 `f38df3c`（日志优化 + 权限闸门 + 报告）、`b7f7e12`（bump 1.4.72+81 → 1.4.73+82），作者 `DrSkyFree <93423275+DrSkyFree@users.noreply.github.com>`；push main 后 CI run 53247667237 success，tag v1.4.73 指向 `b7f7e12`，Release 已发布且 body 自动含本次两条提交。`DEV_HISTORY.md` 为用户原有未跟踪文件，未改动、未提交。

---

---

## 附录 A · v1.4.74 精修：引擎日志去冗余与 API 错误漏记修复

> v1.4.73 发布后复盘实测导出 `abts-log-20270102-035340.txt` 的 25 条 `[Mpv]` 发现两处冗余、一处漏记风险；本节记录根因、修正后的规则与运行时对照证据。本节取代第五节 5.2 中原先的「跳过 media_kit / 同文去重」表述。

### A.1 实测暴露的问题
| 现象 | 实测数量 | 后果 |
|---|---|---|
| `tcp:` 错误同时以 `[Mpv] 引擎错误（ffmpeg）` 与 `[Player] 播放器错误` 各记一遍 | 同一会话 3 组（`0xffffff92`、`Connection timed out` 等） | 同文双份占关键 buffer |
| `lavf: No cache data directory supplied.` / `Failed to create file cache.`（ERROR）与 `playlist: Reading plaintext playlist.`（WARN） | 25 条里 7 条（lavf ×4、playlist ×3，每轮开流必现） | 以「引擎错误/告警」制造假警报、占关键 buffer |
| 旧实现 `if (prefix == 'media_kit') return` 直接丢弃 | 未触发但代码路径确定 | media_kit API 调用失败只进 `stream.log`，会被静默漏记 |

### A.2 根因（media_kit 1.2.6 源码实证）
- `real.dart` MPV_EVENT_LOG_MESSAGE：先 `logController.add(PlayerLog)`，后按 level/prefix `errorController.add(text)`。旧代码在 `[Mpv]` 到达时检查「已记录的 stream.error 原文」，但 error 流事件必然后到 → **去重从未生效**。
- 真正被转发为 `Player.stream.error` 的仅：`level == 'error'` 且 prefix ∈ {`file`,`vd`,`ad`,`cplayer`,`stream`}（任意文本），或 `prefix == 'ffmpeg'` 且文本以 `tcp:` 开头。ffmpeg 的 `tls:`、`https:`、`lavf` 等 error 不转发 → 必须由 `[Mpv]` 保留。
- `NativePlayer._logError`（API 调用失败）只 `logController.add(PlayerLog(prefix:'media_kit', level:'error'))`，不写 `errorController`；`platform_player` 的 `stream.error` 只接 `errorController.stream` → media_kit API 错误只能从 `stream.log` 收，绝不能以 prefix 为由跳过。

### A.3 修正后的规则（纯函数 `mpvLogLineForCollector`）
1. 级别白名单：只保留 `warn / fatal / error`（`fatal` 与 `error` 记 E，`warn` 记 W）；`info/debug/trace` 等丢弃。
2. 转发去重：`level == 'error'` 且命中上述 prefix/文本规则 → 返回 null，由 `[Player] 播放器错误` 单点记录。
3. 保留不转发的 error/fatal：ffmpeg 的 `tls:`/`https:`/`lavf` error、任意 fatal、全部 warn（含 `cplayer: Audio device underrun detected.`、`https: Will reconnect …`、`ffmpeg/demuxer: Packet corrupt …`）。
4. `prefix == 'media_kit'` 的 error 保留为 `引擎错误（media_kit）: …`。
5. 三条无害固定提示按**完整归一原文精确匹配**丢弃；带额外上下文的其它 lavf/playlist 日志不误伤。
6. 归一空白、空文本丢弃、单条 >180 字符截断加省略号、空 prefix 显示为 `mpv`。
7. `_onMpvLog` 收窄为薄包装；失效的 `_lastPlayerErrorText` 字段与赋值删除；`stream.error` 行为不变。防刷屏仍有 LogCollector 重复折叠兜底。

### A.4 验证
- **自动化**：新增 `test/mpv_log_filter_test.dart` **21 条**全部通过；`flutter analyze` 0 issue；`flutter test` **76 全过**（55 基线 + 21 新）。
- **正常播放（car1080p debug，新版 APK）**：熄屏自动保存 `abts-log-20270102-043921.txt`（45 行，条目 24 = 关键 16 + 普通 24 去重）。`[Mpv]` **0 条**、无害提示残留 **0**；`[Audio]` 快照、`[Cache] 缓冲恢复（缓存余量 0.0s）`、`稳定播放 60s 降档` 正常。说明每次开流的 7 条固定提示被过滤，而正常播放没有需要报的引擎异常。
- **强制真实断流**（模拟器 root `iptables -I OUTPUT -p tcp --dport 443 -j DROP`，缓存耗尽后删除规则；仅测试期内核规则，不改仓库/车辆持久配置）：过程中 Flutter 侧观测到 `player error: tcp: ffurl_read returned 0xffffff92`、`Connection … timed out`、`重连失败`、state=7。恢复网络后熄屏自动保存 `abts-log-20270102-044211.txt`（60 行，条目 36 = 关键 30 + 普通 36 去重）：

  | 来源 | 条数 | 实际内容 |
  |---|---|---|
  | `[Mpv]` W/E | 9 | `tls: mbedtls_ssl_read reported connection reset by peer`、`https: Stream ends prematurely at 33496865, should be 872395166`、`https: Will reconnect at … in 0/1/3 second(s)` ×5、`cplayer: Audio device underrun detected.`、`ffmpeg/demuxer: Packet corrupt (stream = 0, dts = 67538944).` |
  | `[Player] 播放器错误` E | 4 | `tcp: ffurl_read returned 0xffffff92` ×1、`tcp: Connection to tcp://upos-sz-mirrorcos.bilivideo.com:443 failed: Connection timed out` ×3 |
  | `[Player]` W/E（非播放器错误原文） | 3 | `播放器错误 → 尝试自动重连` ×2、`自动重连失败，停止恢复` ×1；另有 `[Reconnect] 失败: …connectTimeout…` |
  | `[Cache]` | 3 | 故障后 `缓冲开始（缓存余量 0.0s）`、`缓冲恢复（缓存余量 未知）`、`缓冲开始（缓存余量 未知）` 继续记录（`[Audio]` 起播快照在正常播放的 043921 导出中出现；本轮为同媒体恢复，不重复快照） |

  **同文重复 [Mpv]↔[Player]：0 条；无害提示残留：0 条。** 即 `tcp:` 类只由 `[Player]` 记一次，TLS/HTTP 提前结束/重连/underrun/包损坏等仅引擎可见的异常完整保留在 `[Mpv]`。
- **状态（已发布）**：提交 `fc39cfd`（过滤重构 + 21 条单测 + 文档）、`3edec32`（bump 1.4.73+82 → 1.4.74+83）→ CI run **53250538321** success → tag v1.4.74 → Release https://github.com/DrSkyFree/abts_car/releases/tag/v1.4.74（2027-01-02T04:55:34Z）。资产：arm64-v8a 27,812,201 字节 sha256 `3a1c58a5a12e69295d205619927ee039278736ca4b2724be0c065b2b2dcae99e`、x86_64 29,678,692 字节 sha256 `8e0af3bfdbffffa8e810ee993e5c4e442f98734eb020d6c7379d2f98dddf6716`，两者 magic 均 `504b0304`。真车 arm64 仍未装车实测。

---

## 附录 B · v1.4.75 封面发糊根治（解码宽度漏乘全局缩放系数）

> 与日志采集无关，是本轮日志审查顺带暴露的 UI 缺陷：真车装上 v1.4.74 后用户反馈封面仍模糊。

### B.1 排除「旧缓存残留」
| 证据 | 结论 |
|---|---|
| 用户导出日志头 `App 版本: 1.4.74`、系统 `SWD.2503.2021B561P13` | 真车已是最新版，排除版本未升级 |
| cached_network_image 3.4.1：磁盘缓存走 `CacheManager.getFileStream` → 存**原图字节** | 磁盘缓存不含缩放图，升级不会残留旧小图 |
| octo_image 2.3.0：`memCacheWidth` → `ResizeImage.resizeIfNeeded(targetWidth)` | 缩放发生在**解码期**，换版本即生效 |

### B.2 真正的根因
`DisplayFrame` 用 `FittedBox` 实现全局缩放 → 逻辑 dp 实际占 `dpr × zoom` 物理像素；v1.4.71 的公式漏乘 `zoom`：

| 环节 | 真车 1920×1080（dpr=1.0，智能适配开） |
|---|---|
| `adaptScaleFor(1920×1080)` | `min(1920/960, 1080/540)=2.0` → 钳到车机上限 **1.6** |
| 逻辑视口 | 1920/1.6 × 1080/1.6 = **1200×675** |
| 播放页圆形封面逻辑边长 | ≈ **408 dp** |
| 屏幕实际占用 | 408 × 1.6 = **653 物理像素** |
| v1.4.71 解码宽度 | 408 × dpr = **408 px** ← **缺口 1.6 倍** |
| v1.4.75 解码宽度 | 408 × dpr × zoom = **653 px** ✅ |

### B.3 修复与实测对照
- 纯函数 `coverDecodeWidth({dispW, dispH, dpr, zoom})`；封顶 1024（真车最大需 ≈900px）。
- 模拟器同环境对照（注入 `display_auto_resolution=true` 复现 zoom=1.6，唯一变量=是否乘 zoom）：
  封面区域拉普拉斯方差 **717.61（修复） vs 323.13（漏乘）= 2.22 倍**；同图 UI 文字区两版完全一致（7926.73 vs 7926.73）→ 差异仅来自封面解码。
- 新增 9 条单测，锁定「解码宽度 ≥ 显示像素 × dpr × zoom」不变量；`flutter test` 85 全过。
- 已发布 v1.4.75+84（CI run 53317877116 success，Release 双资产 magic 均 504b0304）。

*报告完。实时进度与更细的实测记录见 HANDOFF.md 对应日期小节。*
