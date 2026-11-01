# 时间2（Time2）

复刻 BigTime 5.2.0 锁屏字形磨砂时钟的独立 Theos rootless 插件。
模块化设计，后续可整体平移并入 LockTime 主插件。

## 本版功能（v1.0.0-8）

- 隐藏系统原生锁屏时间；系统原生日期 / 星期保留原样显示；
- 24 小时制大字时钟 `HH:mm`（冒号两个小圆点、不带秒）；
- **字形磨砂**：模糊与染色只被字形遮罩限定在时钟笔画内部，笔画外透明，不出现背景矩形框；
- **可变字体**（内置 `axs66.otf` / SF Adaptive Soft Numeric）：粗细 wght、宽度 wdth、
  高度 HGHT、柔和 SOFT 四个字体轴可调；大小 = 基础字号 × 大小倍率；可切换系统细体；
  宽度轴在该字体上只能收窄（60–100），不能拉宽；
- 玻璃组：边缘宽度、模糊强度、浅色染色、深色染色、深浅模式（跟随系统 / 浅色 / 深色）；
- **BigTime 式避让收缩联动**：CADisplayLink 每帧测量最近通知 / 播放器卡片顶部；卡片逼近时时钟
  动态下压高度轴、缩小字号、降低透明度，卡片离开后平滑回弹；时钟基准位置固定，不物理平移去追
  被隐藏的原生标签；
- 设置面板实时生效（Darwin 通知），关闭总开关恢复系统原生时间。

## 字体加载链（对齐 BigTime 实证路线）

不调用 `CTFontManagerRegisterFontsForURL`、不使用 `kCTFontURLAttribute`：读文件成 `NSData` →
`CGDataProviderCreateWithCFData` → `CGFontCreateWithDataProvider` → `CTFontCreateWithGraphicsFont`
→ descriptor 携带 `kCTFontVariationAttribute` 设四轴 → `CTFontCreateWithFontDescriptor`。全程不依赖
进程字体表注册，规避 code=305 注册失败与 descriptor 匹配失败时静默回退系统 Helvetica。

## 暂不包含（后续版本）

渐变填充、颜色选择器、农历 / 日期自定义、OTF/TTF 手动导入下拉、陀螺仪镜面姿态；
玻璃厚度、折射系数、折射强度依赖 backboardd 独立 Metal 渲染进程，主进程暂不实现。

## 工程信息

| 项 | 值 |
|---|---|
| Package / 偏好域 | `com.xiaoyu.time2` |
| 面板 bundle id | `com.xiaoyu.time2.preferences` |
| 日志 | `/var/mobile/Time2.log` |
| 偏好 plist | `/var/mobile/Library/Preferences/com.xiaoyu.time2.plist` |
| 内置字体目录 | `/var/jb/Library/Time2/Fonts`（随包内置 `axs66.otf`） |
| 自定义字体目录 | `/var/mobile/Time2/Fonts`（运行时创建，可替换 / 追加） |
| 偏好变更通知 | `com.xiaoyu.time2.prefschanged` |
| 注入进程 | `com.apple.springboard` |

## 目录结构

```
time2/
├── Makefile / Time2_Build.mk / build.sh / control / Time2.plist
├── Hooks/Time2.xm              # 主 hook：挂载、隐藏、可变字体、字形磨砂层、DisplayLink 避让收缩
├── Sources/clockformat.{h,m}   # HH:mm 格式化
├── Time2Prefs/                 # PreferenceLoader 设置 bundle
├── layout/                     # 安装布局（面板入口 + 内置字体）
└── .github/workflows/build.yml # Mac runner 出 rootless deb
```

## 构建

本机 Linux 不编译 arm64e；推送到 GitHub `main` 后由 Actions（macos-15 + Xcode 16.4）执行
`sh build.sh rootless` 产出 rootless deb。本地仅维护源码。

## 并入 LockTime 的迁移点

`Hooks/Time2.xm` 顶部「常量」段集中了域、路径、日志、通知名与内置字体文件名；
并入主插件时替换该段常量，并把 `gContainer / gGlassHost / gBlurBackdrop / gTintView /
gClockLabel` 等视图状态与 `applyStyles` 的样式段接入主插件现有容器即可。

## 实现说明（诊断安全版）

- 本版不 hook 任何未经真机日志确认的 SpringBoard 私有控制器 / 视图类；原生时间隐藏只走
  视图树 sweep 文本特征兜底，生命周期由系统公开通知 + 启动延时 sweep 驱动。
- 渲染层级自下而上：全屏 `gContainer` → 字形磨砂宿主 `gGlassHost`（`gBlurBackdrop`
  模糊层 + `gTintView` 染色层，两层各自挂独立字形 mask layer，mask 为同文字同字体离屏
  渲染的白字透明底图像）→ 最上层清晰时钟 `gClockLabel`；模糊 / 染色只在笔画区域可见。
- 联动只读取原生大时钟标签基准 frame 与通知 / 播放器容器 frame，不 hook `setFrame:` / `setCenter:`，
  不修改系统视图位置；高频 DisplayLink 回调只读缓存参数，不重读磁盘 plist。
- 真机日志路径 `/var/mobile/Time2.log`：`[ANCHOR-*]` 锚点诊断、`[FONT]` 字体加载 / PS 名诊断、
  `[STYLE]` 生效参数与收缩量；回收后核对 `[FONT] 已加载 ... -> PS=SFAdaptive...` 是否命中内置字体。
