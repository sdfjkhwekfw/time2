# 时间2（Time2）

仿 iOS26 原生锁屏时间的独立 Theos rootless 插件，按**老版纯净 BigTime** 口径裁剪：只做字形磨砂玻璃 + 内置可变字体 + 卡片逼近高度轴回缩，不并入其它主插件。

> 面向后续开发者 / 其它 AI 的完整工程说明、文件清单、偏好键映射、字体轴表、回缩状态机、构建流程与红线，见 [`DEVELOPMENT.md`](DEVELOPMENT.md)。本文件只做快速上手。

## 本版功能

- 隐藏系统原生锁屏时间；**系统原生日期 / 星期保留原样**，本插件不渲染日期。
- 24 小时制大字时钟 `HH:mm`（不带秒）。
- **字形磨砂**：模糊与染色只被字形遮罩限定在时钟笔画内部，笔画外透明，不出现背景矩形框。
- **固定内置可变字体** `axs66.otf`（SF Adaptive Soft Numeric）：粗细 `wght`、宽度 `wdth`、高度 `HGHT`、柔和 `SOFT` 四个字体轴可调；字号 = 固定基准 pt × 大小倍率，**无独立基础字号滑杆，不提供字体选择，不回退系统细体**。
- 玻璃组：边缘宽度、模糊强度、浅色染色、深色染色、深浅模式（跟随系统 / 浅色 / 深色）。
- **仿 iOS26 原生回缩**：CADisplayLink 每帧测量最近通知 / 播放器卡片顶部；卡片逼近时**只下压 HGHT 高度轴**把数字纵向压扁；字号倍率、宽度、透明度、位置全部保持不变，玻璃不衰减；卡片离开后高度轴平滑回弹；时钟基准位置固定，不物理平移。
- 设置面板 Darwin 通知实时生效；关闭总开关恢复系统原生时间。

## 字体加载链（不做进程注册，规避 code=305）

读文件成 `NSData` → `CGDataProviderCreateWithCFData` → `CGFontCreateWithDataProvider` →
`CTFontCreateWithGraphicsFont` → descriptor 携带 `kCTFontVariationAttribute` 设四轴 →
`CTFontCreateWithFontDescriptor`。全程不调用 `CTFontManagerRegisterFontsForURL`，不使用
`kCTFontURLAttribute`，规避进程字体表 code=305 注册失败与 descriptor 匹配失败时静默回退系统字。

## 明确不包含（按老版纯净口径裁剪）

- 基础字号滑杆、字体下拉选择、系统细体回退、用户字体目录导入。
- 遗留字体四键（LegacyFontStyle / Weight / SizeBoost / Embolden）。
- 折射三滑杆（玻璃厚度 / 折射系数 / 折射强度）：依赖 backboardd 独立 Metal 渲染进程，本版不接入。
- 镜面高光（陀螺仪双渐变）、scrollView KVO 联动、关于我们外链、面板重置、日期偏移。

## 工程信息

| 项 | 值 |
|---|---|
| Package / 偏好域 | `com.xiaoyu.time2` |
| 面板 bundle id | `com.xiaoyu.time2.preferences` |
| 日志 | `/var/mobile/Time2.log` |
| 偏好 plist | `/var/mobile/Library/Preferences/com.xiaoyu.time2.plist` |
| 内置字体目录 | `/var/jb/Library/Time2/Fonts`（随包内置 `axs66.otf`） |
| 偏好变更通知 | `com.xiaoyu.time2.prefschanged` |
| 注入进程 | `com.apple.springboard` |

## 构建

本机 Linux 不编译 arm64e；推送到 GitHub `main` 后由 Actions（macos-15 + Xcode 16.4）执行
`sh build.sh rootless` 产出 rootless deb。本地仅维护源码。详细流程见 `DEVELOPMENT.md`。
