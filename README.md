# 时间2（Time2）

复刻 BigTime 5.2.0 锁屏超大细体时钟玻璃质感的独立 Theos rootless 插件。
模块化设计，后续可整体平移并入 LockTime 主插件。

## 本版功能

- 隐藏系统原生锁屏时间；系统原生日期 / 星期保留原样显示；
- 24 小时制大字时钟 `HH:mm`（冒号两个小圆点、不带秒）；
- 预设字体：随包内置 `axs66.otf`，面板可切换「内置 axs66 / 系统细体」；
- 时钟字号、垂直偏移、帧率上限可调；
- 基础玻璃近似：背景模糊 + 顶部高光渐变 + 整体染色（三项强度可调）；
- 设置面板实时生效（Darwin 通知），关闭总开关恢复系统原生时间。

## 暂不包含（后续版本）

渐变填充、文字描边、可变字体五轴、颜色选择器、农历 / 日期自定义、OTF/TTF 手动导入下拉、
通知上推高度联动、陀螺仪镜面姿态、backboardd Metal 折射 / 色散 / 菲涅尔反光。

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
├── Hooks/Time2.xm              # 主 hook：挂载、隐藏、定时器、生命周期、样式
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
并入主插件时替换该段常量，并把 `gClockLabel / gGlassBlur / gTintOverlay / gHighlightLayer`
等视图状态与 `applyStyles` 的样式段接入主插件现有容器即可。

## 实现说明（诊断安全版）

- 本版不 hook 任何未经真机日志确认的 SpringBoard 私有控制器 / 视图类；原生时间隐藏只走
  视图树 sweep 文本特征兜底，生命周期由系统公开通知 + 启动延时 sweep 驱动。
- 玻璃层级自下而上：模糊底板 `gGlassBlur`（`UIVisualEffectView`，thin material）→
  染色层 `gTintOverlay` → 顶部高光 `gHighlightLayer`（`CAGradientLayer`）→ 时钟文字
  `gClockLabel`；参考开源 Liquid Glass 回退实现 Theseus `VisualEffectFallbackView` 的分层方式，
  所有子层挂在自定义容器下，不向 `UIVisualEffectView` 内部塞子视图。
- 真机日志路径 `/var/mobile/Time2.log`：先回收锚点 / 标签诊断日志，确认真实类名与层级后，
  再按 BigTime 反编译规格补回精确 hook。
