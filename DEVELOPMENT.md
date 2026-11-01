# Time2（时间2）开发交接文档

> 本文档面向**接手继续开发的另一个 AI / 开发者**，自包含说明本插件的目标、功能边界、架构、
> 每个文件职责、偏好键与代码变量映射、字体与渲染机制、回缩状态机、构建打包流程、红线与已知限制。
> 读完本文档 + 工程源码即可在不依赖历史对话的情况下继续迭代。
>
> 适用基线：独立 `time2` 仓库，按**老版纯净 BigTime** 口径裁剪重构后的版本（GitHub `main`，CI 自动升号）。
> 目标设备：iOS 17.0，nathanlr / Serotonin 系 **rootless** 越狱，ElleKit / Substrate 注入。

---

## 0. 一句话定位

Time2 是一个只注入 **SpringBoard** 的锁屏 Tweak：隐藏系统原生大时钟，在原位置渲染一个
**仿 iOS26 原生锁屏时间**的大字时钟，笔画内部做磨砂玻璃效果；通知 / 播放器卡片上滑逼近时，
**只把数字沿字体高度轴纵向压扁**（回缩），离开后平滑回弹。系统原生日期 / 星期始终保留，本插件不渲染日期。

- 仓库：`https://github.com/sdfjkhwekfw/time2.git`（独立仓库，**不并入** LockTime，不另起新工程）。
- 偏好域 / Bundle：`com.xiaoyu.time2`；设置面板 bundle id：`com.xiaoyu.time2.preferences`。
- 本插件**不 hook 任何未经真机日志确认的 SpringBoard 私有控制器 / 视图类**；原生时间定位只靠
  视图树 sweep + 父链类名复合判定兜底，生命周期由系统公开通知 + 延时 sweep 驱动。

---

## 1. 功能范围与已剔除功能（口径裁决，勿反复确认）

### 1.1 本版保留的功能

| 分组 | 功能 | 对应偏好键 |
|---|---|---|
| 基本 | 总开关、启用自定义时钟、隐藏系统原生时间、时钟垂直偏移、帧率上限 | `Enable` `ClockEnabled` `HideStockTime` `ClockVerticalOffset` `FPS` |
| 玻璃 | 启用玻璃、边缘宽度、模糊强度、浅色染色、深色染色、深浅模式 | `GlassEnabled` `BezelWidth` `Blur` `LightTintAlpha` `DarkTintAlpha` `TintOverrideMode` |
| 可变字体 | 启用可变轴、粗细、大小倍率、宽度、高度、柔和 | `PresetFontEnabled` `FontWeight` `SizeScale` `FontWidth` `FontHeight` `FontSoftness` |
| 联动 | 通知 / 播放器卡片逼近 → 只下压 `HGHT` 高度轴回缩，离开回弹 | （无面板键，内部状态机） |

### 1.2 明确**已删除 / 不做**的功能（老版纯净口径，禁止私自加回）

| 剔除项 | 原因 / 口径 |
|---|---|
| 基础字号滑杆 `ClockSize`、全局 `gClockSize` 因子 | 字号只走 `SizeScale` 倍率；基准 pt 是代码内常量 `kBaseClockSize = 110.0`，不暴露面板 |
| 字体选择下拉 `FontName`、`gFontFileName`、`system-thin` 系统细体回退 | 字体**固定内置 `axs66.otf`**，不提供选择，不回退系统细体 |
| 用户字体目录 `/var/mobile/Time2/Fonts` 扫描与创建 | 固定内置，不再支持导入 / 追加字体 |
| 遗留字体四键 `LegacyFontStyle` / `LegacyFontWeight` / `SizeBoost` / `Embolden` | 不做；始终用内置 axs66 可变字体，不提供系统字体回退组 |
| 折射三滑杆 `GlassThickness` / `RefractiveIndex` / `RefractionScale` | 依赖独立 backboardd Metal 渲染进程，主进程不开放，不接入 |
| 镜面高光（陀螺仪双渐变） | 不做 |
| scrollView KVO 联动 overlay | 不做 |
| 关于我们外链（Sileo / Telegram / QQ）、面板重置按钮 | 不做 |
| 日期渲染、`DateVerticalOffset` | 本插件不渲染日期，原生日期保留系统原样 |
| 回缩时**缩字号**、**文字变淡**、**玻璃随收缩衰减**、**物理平移避让** | 见第 7 节：回缩只压高度轴，其余全部保持不变 |

### 1.3 参考资料的使用边界

- 实现口径**只以老版纯净 BigTime 提取包实证为准**；新版 5.2.0-81 资料仅用于区分"哪些是多余功能"，
  **不得**作为实现口径。
- backboardd 内嵌的完整 Metal shader 源码仅作取证存档，**不接入**本插件（折射整套维持不开放）。

---

## 2. 环境、路径与注入约定（rootless 红线）

### 2.1 运行环境事实

- 设备 iOS 17.0，nathanlr（基于 Serotonin，RootHide / Procursus bootstrap），**rootless** 布局。
- 注入框架：rootless 标准 ElleKit；`control` 依赖沿用兼容写法
  `mobilesubstrate (>= 0.9.5000) | ellekit (>= 0.1), preferenceloader`。
- 本机 Linux **不编译** arm64 / arm64e；源码推 GitHub `main`，由 macOS runner 出 rootless deb。

### 2.2 路径约定（代码内不要手写 rootful 绝对安装路径）

| 内容 | 设备实际路径 | 代码 / 工程位置 |
|---|---|---|
| Tweak dylib + Filter plist | `/var/jb/Library/MobileSubstrate/DynamicLibraries/` | `Time2.plist`（Filter） |
| PreferenceLoader bundle | `/var/jb/Library/PreferenceBundles/` | `Time2Prefs/` |
| 内置字体（随包） | `/var/jb/Library/Time2/Fonts/axs66.otf` | `layout/Library/Time2/Fonts/axs66.otf` |
| 偏好 plist（运行时读写） | `/var/mobile/Library/Preferences/com.xiaoyu.time2.plist` | 标准 NSUserDefaults 路径，rootless 不变 |
| 插件日志 | `/var/mobile/Time2.log` | `kTime2LogPath` |

- 代码内拼系统路径用 `<rootless.h>` 的 `ROOT_PATH_NS(...)` 宏；`ROOT_PATH_NS` 是运行时调用，
  **不能**用于 `const` 编译期初始化（内置字体子目录常量先存相对路径，注册时再取前缀）。
- 偏好读取：直接 `NSDictionary dictionaryWithContentsOfFile:` 读盘 plist，**不依赖**跨进程
  `NSUserDefaults` 内存同步（SpringBoard 与设置进程隔离）。

### 2.3 注入进程

`Time2.plist` 的 `Filter.Bundles` 只保留 `com.apple.springboard`。不要注入不需要的进程，避免崩溃面扩大。

---

## 3. 工程目录与逐文件职责

```
time2/
├── Makefile                                  # 主 tweak 构建：TWEAK_NAME、FILES 通配、ARC、FRAMEWORKS、LIBRARIES、SUBPROJECTS
├── Time2_Build.mk                            # DEBUG/FINALPACKAGE/ARCHS/SDK 目标；rootless 与 rootful 分支
├── build.sh                                  # 打包入口：参数 scheme（默认 rootless），循环 make clean + make package
├── control                                   # deb 元信息：Package/Name/Version/Architecture/Description/Depends
├── Time2.plist                               # Filter：只注入 com.apple.springboard
├── README.md                                 # 快速上手（功能清单、字体链、不包含项、工程信息）
├── DEVELOPMENT.md                            # 本文档（交接开发说明）
├── .gitignore
├── Hooks/
│   └── Time2.xm                              # 主 tweak 源码（全部运行时逻辑，见第 4 节结构）
├── Sources/
│   ├── clockformat.h                         # 时钟格式化接口（纯 C 声明，extern "C"）
│   └── clockformat.m                         # 24h "HH:mm" 实现，不带秒；本版不渲染日期
├── Time2Prefs/                               # PreferenceLoader 设置 bundle 子工程
│   ├── Makefile                              # BUNDLE_NAME、FILES、INSTALL_PATH、PRIVATE_FRAMEWORKS=Preferences
│   ├── Time2PrefsRootListController.h        # PSListController 子类声明
│   ├── Time2PrefsRootListController.m        # 懒加载 specifiers；读/写偏好 plist；写盘后发 Darwin 通知
│   └── Resources/
│       ├── Info.plist                        # bundle Executable/Identifier/Name/NSPrincipalClass
│       └── Time2Root.plist                   # 面板全部 specifier（分组/开关/滑杆/下拉），defaults=com.xiaoyu.time2
├── layout/
│   ├── Library/PreferenceLoader/Preferences/
│   │   └── Time2Prefs.plist                  # 设置入口注册（entry.bundle/cell/detail/isController/label）
│   └── Library/Time2/Fonts/axs66.otf         # 随包内置可变字体（469668 字节，勿替换 / 勿改 fvar）
└── .github/workflows/build.yml              # GitHub Actions：macos-15 + Xcode 16.4，出 rootless deb + Release
```

### 3.1 各构建文件要点

- **`Makefile`**：`TWEAK_NAME = Time2`；`Time2_FILES = $(wildcard Hooks/*.xm Sources/*.m)`；
  `Time2_CFLAGS = -fobjc-arc -I./Headers -I./Sources`；
  `Time2_FRAMEWORKS = UIKit Foundation CoreFoundation CoreGraphics CoreText QuartzCore`；
  `Time2_LIBRARIES = substrate`；`SUBPROJECTS += Time2Prefs`。
- **`Time2_Build.mk`**：`DEBUG=0`、`FINALPACKAGE=1`、`ARCHS = arm64 arm64e`；
  rootless/roothide 走 `TARGET = iphone:clang:16.5:15.0`，rootful 走 `14.0`。
- **`build.sh`**：无参 = `rootless`；`all` = rootful rootless roothide；每个 scheme 先 `make clean`
  再 `make package`，`THEOS_PACKAGE_SCHEME` 透传。CI 固定 `sh build.sh rootless`。
- **`control`**：`Version: 1.0.0-1` 是**占位**，CI 按 `github.run_number` 自动升号，**不要手改**。
- **`Time2Prefs/Makefile`**：`BUNDLE_NAME = Time2Prefs`；`INSTALL_PATH = /Library/PreferenceBundles`；
  `PRIVATE_FRAMEWORKS = Preferences`；`bundle.mk` 收尾。

---

## 4. 主源码 `Hooks/Time2.xm` 内部结构（按出现顺序）

文件约 1037 行，全部逻辑集中在这一个 `.xm`（Theos Logos + Objective-C + ARC）。建议按下面分区阅读。

### 4.1 常量与工具（文件顶部）

- `kTime2PrefsPath`：偏好 plist 绝对路径。
- `kTime2LogPath`：日志路径。
- `kTime2BuiltinFontSubdir`：内置字体相对子目录 `/Library/Time2/Fonts`（运行时 `ROOT_PATH_NS` 加前缀）。
- `kTime2PrefsChangedNotification`：Darwin 通知名 `com.xiaoyu.time2.prefschanged`。
- `kTime2BuiltinFontFile`：`axs66.otf`。
- `writeLog(...)`：追加写日志，全程判空容错。
- `loadPrefs / readBool / readInt / readFloat / readString / clampFloat`：偏好读取与区间钳制工具。

### 4.2 字体缓存表与加载

- `gFontDataMap`（文件名 → NSData，持有字节保活 provider）、`gCGFontMap`（文件名 → CGFontRef，
  NSValue 包指针，CF 长期缓存）、`gFontPSMap`（PostScript 名，诊断用）、`gFontURLMap`（路径记录）。
- `cachedCGFont(key)`：从 `gCGFontMap` 取缓存指针。
- `registerCustomFonts()`：**只加载内置 `axs66.otf`**，幂等；读 NSData → DataProvider → CGFont →
  缓存并记录 PS 名。不再扫描用户字体目录。

### 4.3 全局视图状态

- 视图层级对象：`gContainer`（全屏容器，挂锚点，`clipsToBounds=NO`）→ `gGlassHost`（字形磨砂宿主，
  frame = 字形包围盒）→ `gBlurBackdrop`（笔画内模糊层 `UIVisualEffectView`）+ `gTintView`（笔画内染色层）
  → `gClockLabel`（最上层清晰时钟文字）。
- 两个独立 mask layer：`gBlurMaskLayer`、`gTintMaskLayer`（**两个 layer 不能共享同一个 mask**）。
- 生命周期：`gLockVisible`、`gLastMinute`、`gDiagRound`（诊断日志轮次，前 10 轮打详细诊断）、
  `gFrameCount`（DisplayLink 帧计数）。

### 4.4 当前生效样式全局变量（高频回调只读，不重读盘）

| 变量 | 类型 / 默认 | 含义 | 偏好键 |
|---|---|---|---|
| `gPrefsEnabled` | BOOL / YES | 总开关 | `Enable` |
| `gClockEnabled` | BOOL / YES | 自定义时钟开关 | `ClockEnabled` |
| `gHideStockTime` | BOOL / YES | 是否隐藏原生时间 | `HideStockTime` |
| `kBaseClockSize` | const CGFloat / 110.0 | 固定基准字号 pt（无面板键） | — |
| `gClockOffsetY` | CGFloat / 0 | 垂直偏移 pt | `ClockVerticalOffset` |
| `gFPS` | NSInteger / 60 | DisplayLink 帧率上限 1–120 | `FPS` |
| `gGlassEnabled` | BOOL / YES | 玻璃开关 | `GlassEnabled` |
| `gBezelWidth` | CGFloat / 0.5 | 边缘描边宽度 0–10 | `BezelWidth` |
| `gBlurRadius` | CGFloat / 5.0 | 模糊强度 0–20 | `Blur` |
| `gLightTint` | CGFloat / 0.10 | 浅色染色 alpha 0–1 | `LightTintAlpha` |
| `gDarkTint` | CGFloat / 0.10 | 深色染色 alpha 0–1 | `DarkTintAlpha` |
| `gTintMode` | NSString / `system` | `system`/`light`/`dark` | `TintOverrideMode` |
| `gPresetFontEnabled` | BOOL / YES | 是否应用可变轴（关闭=字体默认实例） | `PresetFontEnabled` |
| `gFontWeight` | CGFloat / 400 | `wght` 1–1000 | `FontWeight` |
| `gSizeScale` | CGFloat / 1.0 | 大小倍率 0.5–3.0 | `SizeScale` |
| `gFontWidth` | CGFloat / 100 | `wdth` 60–100 | `FontWidth` |
| `gFontHeight` | CGFloat / 100 | `HGHT` 100–500 | `FontHeight` |
| `gFontSoftness` | CGFloat / 70 | `SOFT` 0–100 | `FontSoftness` |

### 4.5 回缩状态变量（见第 7 节）

`gNativeTimeLabel`（缓存的原生大时钟标签引用，系统重建视图后由 sweep 刷新）、`gDisplayLink`、
`gSourceFrame`（原生大时钟在容器坐标系基准 frame）、`gNearestCardTopY`（最近卡片顶部 y，
`INFINITY` = 无遮挡）、`gTargetShrink`（目标收缩量 0..1）、`gShrink`（当前平滑收缩量）、
`gLastCardScan`（卡片测量节流时间戳）。

### 4.6 识别 / 挂载 / 渲染 / 生命周期函数分组

- **文本特征识别**：`matchesTimeText`（正则 `^\d{1,2}:\d{2}$`）、`anchorClockClassNames`
  （锁屏大时钟父链锚点类名集合）、`excludedSubtreeClassNames`（通知 / 播放器 / 相机 / 密码 / 快照
  排除子树集合）、`viewChainContainsNames`、`isNativeClockLabel`（复合判定，见第 6 节）。
- **视图辅助**：`labelText`、`viewPath`、`isStatusBarOrSwitcher`、`fullscreenAncestor`、
  `visibleAnchor`、`superviewChain`、`commonAncestorOfChains`、`collectWindows`、`bestDisplayWindow`。
- **挂载锚点**：`findNativeAnchor`（DFS sweep 找原生时间标签 → 共同祖先 → 全屏可见锚点）。
- **视图构建**：`thinBlurStyleForDark`、`ensureContainer`、`relinkIfNeeded`。
- **字形遮罩**：`glyphMaskImage`（同文字同字体离屏渲染白字透明底，作为 alpha mask）。
- **文本刷新**：`clockText`（调 `t2ClockString()`）、`refreshTexts`。
- **原生隐藏 / 恢复**：`dumpAndHideNative`、`restoreNative`。
- **回缩联动**：`cardContainerClassNames`、`isCardContainer`、`refreshSourceFrame`、
  `measureNearestCardTop`、`currentHeightAxis`、`currentClockFont`、`updateTargetShrink`、
  `syncClockPosition`、`applyDynamicState`。
- **完整重排**：`relayoutViews`。
- **样式应用**：`applyStyles`（唯一从磁盘读盘的主入口之一，必须主线程）。
- **DisplayLink**：`Time2DisplayLinkBridge`（block 桥接）、`startDisplayLinkIfNeeded`、`stopDisplayLink`。
- **生命周期**：`lockScreenDidAppear`、`lockScreenDidDisappear`、`prefsChanged`、`%ctor`。

---

## 5. 字体机制（axs66 可变字体，不做进程注册）

### 5.1 为什么不注册进程字体表

老版 BigTime 实证导入序列为 `CGDataProviderCreateWithCFData` / `CGFontCreateWithDataProvider` /
`CTFontCreateWithGraphicsFont` / `CTFontDescriptorCreateWithAttributes` / `CTFontCreateWithFontDescriptor`，
**不调用** `CTFontManagerRegisterFontsForURL`、**不使用** `kCTFontURLAttribute`。本插件沿用这条路线：
不做进程字体表注册，规避 `code=305` 注册失败，也避免 descriptor 匹配失败时静默回退系统 Helvetica。
**不要**回退到老版的进程注册方式。

### 5.2 构造链路

1. `registerCustomFonts`：内置 `axs66.otf` → `NSData` → `CGDataProviderCreateWithCFData` →
   `CGFontCreateWithDataProvider` → 缓存 `CGFontRef`。
2. `buildCustomCTFont(key, size, height)`：`CTFontCreateWithGraphicsFont(cg, size, NULL, NULL)` 得 base；
   若 `gPresetFontEnabled`，把 `kCTFontVariationAttribute = variationAxes(height)` 写入属性字典；
   `CTFontDescriptorCreateWithAttributes` → `CTFontCreateWithFontDescriptor`。
3. `uifontFromCTFont`：descriptor 直接携带 `kCTFontAttributeName`（CTFontRef），UIKit 采用该字形。
4. `clockFontWithHeight(height)`：`size = kBaseClockSize * gSizeScale`（**不另乘收缩系数**）；
   先构造内置字体，失败再用内置无轴变体兜底；极端失败才用系统 Light 防崩溃（这只是崩溃兜底，
   正常路径不会走到）。

### 5.3 axs66.otf fvar 实测轴区间（fontTools 实测，勿改）

| 轴 tag | 别名 | 区间 | 默认 | 面板键 | 备注 |
|---|---|---|---|---|---|
| `wght` | weight | 1–1000 | 400 | `FontWeight` | 粗细 |
| `wdth` | width | 60–100 | 100 | `FontWidth` | **只能收窄，不能拉宽** |
| `HGHT` | height | 100–500 | 100 | `FontHeight` | 高度；回缩下压此轴 |
| `SOFT` | softness | 0–100 | 70 | `FontSoftness` | 柔和 |

> **关键**：axs66 自身 fvar tag 是**大写** `HGHT` / `SOFT`；老版 dylib 内置 VF 用小写 `hght`/`soft`，
> 那是老版字体的 tag，**不可照搬**到本插件。`variationAxes` 内每个值都经 `clampFloat` 复核区间。

### 5.4 字号公式

```
最终字号 pt = kBaseClockSize(110.0) × gSizeScale(0.5–3.0)
```

- 没有独立"基础字号"面板项；想整体放大 / 缩小只调 `SizeScale`。
- 回缩时**不改变** `size`，只改变传入 `height`（HGHT 轴值）。

---

## 6. 原生时钟隐藏的复合判定规则

`isNativeClockLabel(UIView *v)` 必须**同时**满足才认定为系统锁屏大时钟：

1. `v` 是 `UILabel`；
2. 父链**不**命中 `excludedSubtreeClassNames`（通知短/长看视图、`PLPlatterView`、`VibrancyEffectView`、
   相机取景族、密码背景、快照副本等）；
3. 父链**命中** `anchorClockClassNames`（`_UIAnimatingLabel`、`CSProminentTimeView`、
   `SBUILegibilityLabel`、`SBFLockScreenDateView`、`CSProminentDisplayView`）；
4. 文本匹配 `^\d{1,2}:\d{2}$`；
5. 转换到 window 坐标后 `origin.y >= 50`（排除状态栏）。

由此保证：播放器进度条、计时器、通知里的 `0:41` / `1:01` 一律不隐藏、不缓存、不污染引用。

- `dumpAndHideNative`：sweep 全窗口，命中即 `lab.hidden = YES`，并缓存唯一原生标签到 `gNativeTimeLabel`；
  本轮没找到时保留上一轮有效引用（系统重建视图间隙不清空）。
- `restoreNative`：总开关关闭时把命中标签 `hidden = NO`，并释放 `gNativeTimeLabel` 引用。
- 红线：**不 hook** `setFrame:` / `setCenter:`；不沿父链回溯隐藏大容器（避免祖父 hidden 连带子树不可见）。

---

## 7. 回缩状态机（仿 iOS26 原生，只压高度轴）

### 7.1 行为定义（真机视频 + 老版 ivar 实证）

- 卡片在下半部、不压时钟：数字竖长。
- 卡片上滑逼近：数字**只被纵向压扁**——顶部锚点基本不动，底部随卡片上收；**宽度不变、字号骨架不变、
  水平位置不动、不整体上移避让、透明度不变**。
- 卡片压得越高压得越扁；下移离开后高度轴**平滑回弹**，中间位置连续跟随，非两档跳变。
- 老版 `LGClockGlassView` ivar 只有 `cachedDynamicHeightAxis` / `animatedDynamicHeightAxis` /
  `targetDynamicHeightAxis` 三轴 + `cachedNearestNotificationTop` + 两个节流时间戳；**没有**独立收缩字号
  字段、收缩 alpha 字段、transform 字段；主循环反汇编无 `setAlpha:` / `setTransform:` / 额外缩字号选择子。

### 7.2 本插件状态机流程（每帧 DisplayLink 驱动）

1. **低频测量** `measureNearestCardTop`（约每 0.15s 一次，避免每帧全树遍历）：DFS 全窗口，
   跳过 `isHidden` 或 `alpha <= 0.3` 的容器；`isCardContainer` 命中
   （`NCNotificationShortLookView` / `NCNotificationLongLookView` / `PLPlatterView` /
   `MRUNowPlaying*` 前缀）且高度 > 40，取容器坐标系里最小的 `origin.y` 写入 `gNearestCardTopY`；
   无候选为 `INFINITY`。
2. **算目标收缩** `updateTargetShrink`：以 `gClockLabel` 中心 + 半高得 `clockBottom`；
   卡片顶部进入时钟下沿上方 `kAvoidRange = 220.0pt` 触发带；`gap = clockBottom - gNearestCardTopY`，
   `gap > 0` 时 `gTargetShrink = clamp(gap / kAvoidRange, 0, 1)`；否则目标 0。
3. **每帧插值** `applyDynamicState`：`gShrink += (gTargetShrink - gShrink) * 0.12`；
   差小于 0.005 直接吸附到目标；先 `syncClockPosition()`（位置固定，不随卡片平移）。
4. **跨阈值重建**：`|gShrink - lastRebuildShrink| > 0.03` 才 `relayoutViews()` 重建字体与遮罩；
   阈值内只保持位置同步，避免每帧重绘。
5. **高度轴** `currentHeightAxis() = gFontHeight + (100 - gFontHeight) * gShrink`，
   传入 `currentClockFont()` → `clockFontWithHeight(height)`；字号仍为 `kBaseClockSize × gSizeScale`。

### 7.3 明确不做的衰减（曾在旧版存在，已删除，勿加回）

- ~~`currentScaleFactor = 1 - 0.28×gShrink` 缩字号~~：字号倍率恒 1.0（仅用户 `SizeScale` 生效）。
- ~~`currentClockAlpha = 1 - 0.35×gShrink` 文字变淡~~：`gClockLabel.alpha` 恒 `1.0`。
- ~~玻璃 `shrinkDim = 1 - 0.20×gShrink` 衰减~~：模糊 / 染色 alpha 只按用户设定原值设置，不随收缩衰减。
- ~~时钟物理平移避让~~：`syncClockPosition` 始终对齐基准 frame 中心 + 固定偏移，不追卡片。

### 7.4 待真机微调的常数（机器码未对齐老版精确值）

- `kAvoidRange = 220.0`：触发间距带（pt）。
- 插值系数 `0.12`、吸附阈值 `0.005`、重建阈值 `0.03`、卡片测量节流 `0.15s`、卡片高度阈值 `40pt`、
  透明跳过阈值 `alpha <= 0.3`。
- 压扁下限：`HGHT` 轴最小值 `100`（由 `variationAxes` clamp 复核）。
- 这些是现有真机保守初值；真机测试后按观感回填，改动只涉及上述常量，不要改状态机结构。

---

## 8. 渲染层级与字形磨砂

自下而上：

1. `gContainer`：全屏，`userInteractionEnabled = NO`，`clipsToBounds = NO`，挂到 `findNativeAnchor`
   返回的可见全屏祖先（找不到回退 `bestDisplayWindow`）。
2. `gGlassHost`：磨砂宿主，frame = 字形包围盒，不裁剪。
3. `gBlurBackdrop`：`UIVisualEffectView`，`UIBlurEffectStyleSystemUltraThinMaterialDark/Light`；
   `layer.mask = gBlurMaskLayer`。
4. `gTintView`：纯色染色层；`layer.mask = gTintMaskLayer`；颜色按深浅模式切换白 / 深灰，
   alpha = 浅色或深色染色值。
5. `gClockLabel`：最上层清晰文字，居中，`adjustsFontSizeToFitWidth = NO`。

`glyphMaskImage(text, font, &outSize)`：`sizeWithAttributes` 量尺寸，加 `pad = max(10, bezelWidth*2+8)`
留白，`UIGraphicsBeginImageContextWithOptions`（屏幕 scale）离屏渲染白字透明底，返回 `UIImage`；
两张 mask layer 各自使用同一遮罩图像（**layer 对象独立**）。模糊 / 染色因此只在笔画区域可见，
笔画外透明，不形成背景矩形框。

`relayoutViews` 顺序：显隐开关 → `refreshTexts` → `sizeToFit` → `syncClockPosition` →
按 `currentClockFont` 生成 mask → 设 `gGlassHost` / 模糊层 / 染色层 frame → 挂 mask →
设置文字 alpha=1.0、模糊 alpha（`blurRadius/10` 封顶 1）、染色 alpha 与底色。

---

## 9. 生命周期与偏好实时生效

- **可见性**：监听公开通知 `UIApplicationDidFinishLaunchingNotification` /
  `DidBecomeActiveNotification` / `WillEnterForegroundNotification` → `lockScreenDidAppear`；
  `WillResignActiveNotification` / `DidEnterBackgroundNotification` → `lockScreenDidDisappear`。
  `%ctor` 另在 `1.0 / 2.5 / 5.0 / 9.0s` 延时 `lockScreenDidAppear` 兜底，等 SpringBoard 视图树就绪。
- **DisplayLink**：仅在 `gLockVisible` 时启动；`preferredFramesPerSecond = gFPS`；加在
  `NSRunLoopCommonModes`。分钟切换才 `refreshTexts` / `dumpAndHideNative` / `refreshSourceFrame` /
  `relayoutViews`；其余帧走第 7 节回缩流程；约每 30 帧兜底 `dumpAndHideNative` 刷新失效引用。
  锁屏消失即 `stopDisplayLink` 并隐藏容器。
- **偏好变更**：面板 `setPreferenceValue:specifier:` 写盘后 `CFNotificationCenterPostNotification`
  发 Darwin 通知；SpringBoard 端 `prefsChanged` 主线程回调，重新 `registerCustomFonts` + `applyStyles`；
  总开关关闭则隐藏容器并 `restoreNative`。
- **读盘纪律**：高频布局 / DisplayLink 回调只读已缓存全局参数，**不重读磁盘 plist**；
  读盘只发生在 `applyStyles` 与 `prefsChanged` 入口。

---

## 10. 面板 `Time2Root.plist` 与控制器

### 10.1 specifier 结构

`defaults = com.xiaoyu.time2`；分组 `PSGroupCell`（label + footerText）、开关 `PSSwitchCell`、
滑杆 `PSSliderCell`（label/key/default/min/max/showValue）、下拉 `PSListItemsCell`（validTitles/
validValues 对应 `TintOverrideMode`）。当前共 **17 个带 `key` 的控件**，与第 4.4 节变量一一对应。

### 10.2 控制器 `Time2PrefsRootListController.m`

- `specifiers`：`loadSpecifiersFromPlistName:@"Time2Root" target:self` 懒加载。
- `readPreferenceValue:`：读 plist，缺失回退 specifier 的 `default`。
- `setPreferenceValue:specifier:`：合并写回 plist（原子写），发 Darwin 通知，`reloadSpecifiers`。
- 控制器不做动态下拉灌选项（动态 PSList 运行时灌项在 PreferenceLoader 上存在点不开的已知问题；
  需要选项就静态写死在 plist）。

### 10.3 面板键 → 代码变量 → 区间 / 默认完整映射表

| 面板分组 | 控件 | 偏好键 | 代码变量 | 类型 | min | max | 默认 |
|---|---|---|---|---|---|---|---|
| 基本 | 启用时间2 | `Enable` | `gPrefsEnabled` | 开关 | — | — | YES |
| 基本 | 启用自定义时钟 | `ClockEnabled` | `gClockEnabled` | 开关 | — | — | YES |
| 基本 | 隐藏系统原生时间 | `HideStockTime` | `gHideStockTime` | 开关 | — | — | YES |
| 基本 | 时钟垂直偏移 (pt) | `ClockVerticalOffset` | `gClockOffsetY` | 滑杆 | -200 | 200 | 0 |
| 基本 | 帧率上限 | `FPS` | `gFPS` | 滑杆 | 1 | 120 | 60 |
| 玻璃 | 启用玻璃时钟 | `GlassEnabled` | `gGlassEnabled` | 开关 | — | — | YES |
| 玻璃 | 边缘宽度 | `BezelWidth` | `gBezelWidth` | 滑杆 | 0 | 10 | 0.5 |
| 玻璃 | 模糊强度 | `Blur` | `gBlurRadius` | 滑杆 | 0 | 20 | 5.0 |
| 玻璃 | 浅色染色 | `LightTintAlpha` | `gLightTint` | 滑杆 | 0 | 1 | 0.10 |
| 玻璃 | 深色染色 | `DarkTintAlpha` | `gDarkTint` | 滑杆 | 0 | 1 | 0.10 |
| 玻璃 | 深浅模式 | `TintOverrideMode` | `gTintMode` | 下拉 system/light/dark | — | — | system |
| 字体 | 启用可变轴 | `PresetFontEnabled` | `gPresetFontEnabled` | 开关 | — | — | YES |
| 字体 | 字体粗细 | `FontWeight` | `gFontWeight` | 滑杆 | 1 | 1000 | 400 |
| 字体 | 字体大小 | `SizeScale` | `gSizeScale` | 滑杆 | 0.5 | 3.0 | 1.0 |
| 字体 | 字体宽度（收窄） | `FontWidth` | `gFontWidth` | 滑杆 | 60 | 100 | 100 |
| 字体 | 字体高度 | `FontHeight` | `gFontHeight` | 滑杆 | 100 | 500 | 100 |
| 字体 | 字体柔和 | `FontSoftness` | `gFontSoftness` | 滑杆 | 0 | 100 | 70 |

> 新增面板项时必须三处同步：`Time2Root.plist` 加 specifier → `Time2.xm` 全局变量 +
> `applyStyles` 读取与 clamp → `[STYLE]` 日志串补字段；删除项时三处同步清理。

---

## 11. 构建、CI 打包与交付

### 11.1 本地

- 本机 Linux **不编译** arm64 / arm64e（新 ABI 只能 macOS + Xcode 工具链链接）。本地只维护源码、
  做静态自检（括号 / 引用一致性 / plist XML 合法性 / 键映射核对）。
- 改完先本地 `git diff` 自查，确认没有残留已删符号、没有未声明函数调用。

### 11.2 CI（`.github/workflows/build.yml`）

触发：push 到 `main` / `master`，或 workflow_dispatch。环境 `macos-15` + Xcode `16.4`。步骤：

1. `setup-xcode@v1` 指定 16.4；`checkout` 源码。
2. 设置 `THEOS=$GITHUB_WORKSPACE/theos-roothide`，写 `.theosrc` 忽略并行构建提示。
3. **版本号**：`VERSION="1.0.0-${github.run_number}"`，`sed` 改 `control` 的 `Version:`；
   本地 `control` 占位 `1.0.0-1` 不要手改，每次 run 自动升号。
4. `checkout roothide/theos`（submodules 递归），稀疏安装 `iPhoneOS16.5.sdk` 到 `$THEOS/sdks`。
5. `brew install ldid dpkg xz`。
6. `sh build.sh rootless` → `./packages/*.deb`。
7. `upload-artifact`（name `packages-rootless`）；`softprops/action-gh-release` 按
   `v1.0.0-<run_number>` 发 Release，挂 deb。

### 11.3 交付物

- rootless deb：`./packages-rootless/com.xiaoyu.time2_<version>_iphoneos-arm64.deb`。
- 源码 zip：打包工程（排除 `.git`、`packages`、构建产物），随 deb 一并交付。
- 交付前用 verifier 做格式与条目确定性校验（见第 13 节）。

### 11.4 设备安装与排错顺序

1. 确认 `/var/jb/Library/MobileSubstrate/DynamicLibraries/` 下 dylib 与同名 plist 都在。
2. `Time2.plist` Filter bundle 名 = `com.apple.springboard`。
3. 已 respring（不是普通锁屏）；越狱环境已激活。
4. 看 `/var/mobile/Time2.log` 是否有 `%ctor` 加载行；没有 = 根本没注入，查 Filter / 依赖 / 架构。
5. 有加载行但不生效 = 识别 / 挂载问题，先看 `[ANCHOR-*]` / `[FONT]` / `[STYLE]` / `[HIDE]` 日志。
6. SpringBoard 反复崩溃：临时把 Filter 缩小到 springboard，注释新 hook 逐段二分定位。

---

## 12. 编译红线（Theos 默认 `-Werror`，踩过的坑）

- 废弃声明、未用参数、前向类属性缺失、集合字面量漏 `@`、工厂函数漏 `()`、`CGRect` 误用 `.midX/.midY`
  成员，都会被 `-Werror` 拦成编译错误。`CGRect` 中心必须用 `CGRectGetMidX / CGRectGetMidY`。
- ARC：`Time2_CFLAGS = -fobjc-arc`；CF 对象（CGFontRef / CTFontRef / CFDataProviderRef）手动
  `CFRelease`，注意配对。
- `%hook` 方法内若需要，必须调 `%orig`（本插件未对私有类做 `%hook`，识别全部走 sweep）。
- 未在头文件声明的私有类，方法内把 `self` 传给强类型 C 函数前必须显式强转，避免 `.mm` 编译
  `no matching function`。
- `ROOT_PATH_NS` 只能运行时调用，不能用于 `const` 初始化。
- 不手写 rootful 绝对安装路径；随包资源走 `layout/`，Theos 自动加 `/var/jb` 前缀。

---

## 13. 交付前自检清单（每次出包前逐项过）

- [ ] 已删符号在 `.xm` / `.m` / `.plist` 中无残留（`gClockSize` `gFontFileName` `FontName`
      `system-thin` `currentScaleFactor` `currentClockAlpha` `shrinkDim` 等）。
- [ ] `Time2Root.plist` 每个 `key` 都在 `applyStyles` 读取；`applyStyles` 读取的键都在 plist 存在。
- [ ] 四个 plist 通过 XML / plistlib 解析；大括号 / 圆括号配平（字符串与正则里的括号除外）。
- [ ] 字体构造只走内置 `axs66.otf`；`variationAxes` tag 为大写 `HGHT` / `SOFT`。
- [ ] 回缩路径只改 `HGHT`；文字 alpha 恒 1.0；玻璃 alpha 不随 `gShrink` 衰减；位置不平移。
- [ ] 高频回调不读盘；`applyStyles` 在主线程。
- [ ] `control` 版本号保持占位 `1.0.0-1`，未手改。
- [ ] CI 出包成功，artifact 与 Release deb 存在。
- [ ] verifier：`rubric check-file-format` 校验 deb / zip 扩展名；`archive zip-list` /
      `archive zip-check-entries --expected` 核对源码 zip 必含条目。
- [ ] 真机日志无未捕获异常、无重复崩溃堆栈。

### verifier 调用备忘

调用前 `export PYTHONPATH="$HOME/.verifier-pylibs"`；bin 路径
`/home/user/.doubao/agent_mode/workspace/.skills/verifier-hub/bin/verifier`；
`archive zip-check-entries` 用 `--expected`；`archive zip-list` 只支持 `.zip`；不支持 `--jq`。

---

## 14. 已知限制与后续可扩展点

### 14.1 已知限制

- 只做 24 小时制 `HH:mm`，不带秒；不做 12 小时制 / AM-PM（如需，改 `Sources/clockformat.m`）。
- 不渲染日期 / 星期；原生日期原样保留。
- 磨砂为主进程 `UIVisualEffectView` + 字形 mask 的近似效果；**没有** backboardd Metal 折射 / 色散 /
  镜面高光（老版这套在独立进程，vtable hook + pipeline + uniform / 纹理绑定胶水无法从 Mach-O 逐字还原，
  本版本地不接入）。
- 触发带 / 回弹阻尼常数未对齐老版机器码精确值，依赖真机观感回填（见 7.4）。
- 面板滑杆精确 min/max/default、下拉顺序、分组 footer 文案，未从老版面板 helper 机器码逐条 trace；
  当前以真机安全值 + axs66 fvar 实测区间为准。

### 14.2 如果后续要扩展（先确认用户口径，不要自动开工）

- 12 小时制 / 秒针：改 `clockformat.m` 与 `matchesTimeText` 正则。
- 颜色 / 渐变 / 日期渲染：属于已剔除口径，需用户重新裁决后再动；注意本插件当前不挂日期视图。
- 折射 / Metal 玻璃：需要另建 backboardd 注入目标 + Metal pipeline，工作量与风险都高，属于独立大版本。
- 并入主插件：`Hooks/Time2.xm` 顶部常量段集中了域 / 路径 / 通知名 / 内置字体文件名；迁移时替换该段
  常量，并把视图状态与 `applyStyles` 样式段接入主插件现有容器。

---

## 15. 开发过程溯源（本轮裁剪相对上一版改了什么）

> 供接手 AI 理解代码为何长这样；不是运行时需要的逻辑。

1. 早期由母框架 LunarCarrier-AXS 骨架生成独立 `time2` 工程，经历多轮真机迭代：字形 mask 磨砂重做、
   字体链从"进程注册"改为 DataProvider→CGFont→CTFont（规避 code=305）、原生标签复合判定、
   DisplayLink 跟随、卡片逼近联动等，基线为 v1.0.0-9。
2. 本轮按**老版纯净 BigTime** 提取包逆向口径重新裁剪：
   - 逆向老版 `BigTime.dylib` / `LiquidAssBackboardd.dylib` / 面板二进制，提取类、方法、ivar、
     选择子、cfstrings、轴 tag 与 API 序列；backboardd Metal shader 逐字抽出仅存档，不接入。
   - 用真机锁屏录屏逐帧核对回缩动作，确认只压高度轴；对照 ivar 与反汇编，删除旧版多出的
     缩字号 / 变淡 / 玻璃衰减 / 物理平移。
   - 删除 `ClockSize` 基础字号、`FontName` 字体下拉、系统细体回退、用户字体目录扫描；
     固定内置 axs66；字号公式改为 `固定基准 pt × SizeScale`。
3. 未改变：隐藏原生时钟的复合判定、双层字形 mask 磨砂、DisplayLink 帧率驱动、生命周期通知与
   延时 sweep、偏好 Darwin 实时刷新、rootless 构建与 CI 链路。

---

## 16. 关键文件快速跳转

| 想看什么 | 打开 |
|---|---|
| 全部运行时逻辑 | `Hooks/Time2.xm` |
| 时钟文本格式 | `Sources/clockformat.m` |
| 面板控件与默认值 | `Time2Prefs/Resources/Time2Root.plist` |
| 偏好读写与通知 | `Time2Prefs/Time2PrefsRootListController.m` |
| 注入进程 Filter | `Time2.plist` |
| 构建目标 / 架构 / SDK | `Time2_Build.mk`、`Makefile` |
| CI 流程与版本升号 | `.github/workflows/build.yml` |
| 打包入口 | `build.sh` |
| deb 元信息 | `control` |
