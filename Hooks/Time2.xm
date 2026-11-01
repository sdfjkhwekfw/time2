//
//  Time2.xm
//  时间2（Time2）— 复刻 BigTime 精简版（独立新插件，不依赖其它主插件）
//
//  v1.0.0-6 范围（用户拍板）：
//    - 隐藏系统原生时间；系统原生日期 / 星期保留系统原样，本插件不渲染日期
//    - 24h HH:mm 大字时钟；内置 axs66.otf（SF Adaptive Soft Numeric 可变字体）
//    - 字形磨砂：模糊 / 染色只被字形遮罩限定在笔画内部，笔画外透明，不形成背景矩形框
//    - 可变字体轴：粗细 wght / 宽度 wdth / 高度 HGHT / 柔和 SOFT；大小 = 基础字号 × 大小倍率
//    - BigTime 式联动：CADisplayLink 每帧读取被隐藏的原生时间标签实时 frame，时钟跟随对齐；
//      通知 / 播放器上推、回缩时系统移动原生标签，时钟同步跟随，不扫描卡片 frame 做独立避让
//    - 玻璃厚度 / 折射系数 / 折射强度依赖 backboardd Metal，本版本不开放
//
//  安全纪律（技能 ios-rootless-theos-tweak 红线）：
//    - 本版不 hook 任何未经真机日志确认的 SpringBoard 私有控制器 / 视图类；
//      原生时间隐藏只走 sweep 文本特征兜底；生命周期由系统公开通知 + 延时 sweep 驱动。
//    - 联动只读取原生时间标签 frame，不 hook setFrame:/setCenter:，不修改系统视图位置。
//    - 高频布局 / DisplayLink 回调只读已缓存的全局参数，不重读磁盘 plist。
//    - 不沿父链回溯隐藏大容器；不写 rootful 绝对路径，系统路径走 ROOT_PATH_NS。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <rootless.h>
#import <substrate.h>
#import "clockformat.h"

// ===================== 常量（并入主插件时仅需改本段域 / 路径 / 通知名） =====================
static NSString *const kTime2PrefsPath = @"/var/mobile/Library/Preferences/com.xiaoyu.time2.plist";
static NSString *const kTime2LogPath  = @"/var/mobile/Time2.log";
// 随包内置字体目录：rootless 前缀下（layout/Library/Time2/Fonts → /var/jb/Library/Time2/Fonts）
// ROOT_PATH_NS 为运行时调用，不能用于 const 编译期初始化，注册时再取路径
static NSString *const kTime2BuiltinFontSubdir = @"/Library/Time2/Fonts";
// 用户可替换 / 追加字体目录：运行时创建，不随包安装
static NSString *const kTime2UserFontsDir = @"/var/mobile/Time2/Fonts";
static NSString *const kTime2PrefsChangedNotification = @"com.xiaoyu.time2.prefschanged";
// 随包内置字体文件名（位于 kTime2BuiltinFontSubdir）
static NSString *const kTime2BuiltinFontFile = @"axs66.otf";

// ===================== 日志（追加写 /var/mobile/Time2.log，全程判空容错） =====================
static void writeLog(NSString *msg) {
    if (!msg.length) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:kTime2LogPath]) [fm createFileAtPath:kTime2LogPath contents:nil attributes:nil];
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [f stringFromDate:[NSDate date]], msg];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:kTime2LogPath];
    if (h) {
        [h seekToEndOfFile];
        [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    }
}

// ===================== 偏好读取（直接读盘 plist，不依赖跨进程 NSUserDefaults 内存同步） =====================
static NSDictionary *loadPrefs(void) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:kTime2PrefsPath];
    return prefs ?: @{};
}

static BOOL readBool(NSDictionary *prefs, NSString *key, BOOL def) {
    id v = prefs[key];
    if (v == nil || [v isKindOfClass:[NSNull class]]) return def;
    return [v boolValue];
}

static NSInteger readInt(NSDictionary *prefs, NSString *key, NSInteger def) {
    id v = prefs[key];
    if (v == nil || [v isKindOfClass:[NSNull class]]) return def;
    return [v integerValue];
}

static CGFloat readFloat(NSDictionary *prefs, NSString *key, CGFloat def) {
    id v = prefs[key];
    if (v == nil || [v isKindOfClass:[NSNull class]]) return def;
    return [v doubleValue];
}

static NSString *readString(NSDictionary *prefs, NSString *key, NSString *def) {
    id v = prefs[key];
    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) return (NSString *)v;
    return def;
}

static CGFloat clampFloat(CGFloat v, CGFloat lo, CGFloat hi) {
    return MAX(lo, MIN(hi, v));
}

static BOOL gPrefsEnabled = YES;
static BOOL gClockEnabled  = YES;
static BOOL gHideStockTime = YES;

static BOOL prefEnabled(void) { return gPrefsEnabled; }

// ===================== 自定义字体注册（公开 CoreText URL 属性模式，全程判空容错） =====================
static NSDictionary<NSString *, NSString *> *gFontMap = nil;
// 面板所选字体文件名（内置 axs66.otf；system-thin = 系统细体）
static NSString *gFontFileName = nil;
// 已尝试注册过的字体 URL，避免进程内重复注册反复返回 false 刷屏
static NSMutableSet<NSURL *> *gRegisteredURLs = nil;
// 文件名 -> 文件 URL 缓存：即使进程级 register 返回失败，也可直接由 URL descriptor 构造字体
static NSDictionary<NSString *, NSURL *> *gFontURLMap = nil;

static NSString *psNameForFontURL(NSURL *url) {
    if (!url) return nil;
    NSDictionary<NSString *, NSURL *> *attrs = @{ (__bridge NSString *)kCTFontURLAttribute: url };
    CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attrs);
    if (!desc) return nil;
    CTFontRef ct = CTFontCreateWithFontDescriptor(desc, 12.0, NULL);
    NSString *ps = nil;
    if (ct) {
        CFStringRef psRef = CTFontCopyPostScriptName(ct);
        if (psRef) ps = (__bridge_transfer NSString *)psRef;
        CFRelease(ct);
    }
    CFRelease(desc);
    return ps.length ? ps : nil;
}

static void registerCustomFonts(void) {
    if (gFontMap.count && gFontURLMap.count) return;  // 进程内已就绪，幂等返回
    NSFileManager *fm = [NSFileManager defaultManager];
    // 用户目录运行时创建；内置目录由 deb 随包安装，不创建
    [fm createDirectoryAtPath:kTime2UserFontsDir withIntermediateDirectories:YES attributes:nil error:nil];
    if (!gRegisteredURLs) gRegisteredURLs = [NSMutableSet set];

    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSURL *> *urlMap = [NSMutableDictionary dictionary];
    // 先扫内置目录，再扫用户目录；同名用户字体覆盖内置
    NSArray<NSString *> *fontDirs = @[ROOT_PATH_NS(kTime2BuiltinFontSubdir), kTime2UserFontsDir];
    for (NSString *dir in fontDirs) {
        if (!dir.length) continue;
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) {
            writeLog([NSString stringWithFormat:@"[FONT] 目录不存在或不可读: %@", dir]);
            continue;
        }
        NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[];
        writeLog([NSString stringWithFormat:@"[FONT] 扫描目录 %@ 共 %lu 个条目", dir, (unsigned long)files.count]);
        for (NSString *name in files) {
            NSString *lower = name.lowercaseString;
            if (![lower hasSuffix:@".ttf"] && ![lower hasSuffix:@".otf"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            BOOL fileOK = [fm isReadableFileAtPath:path];
            NSURL *url = [NSURL fileURLWithPath:path];
            // URL 始终入表：后续可直接由 URL descriptor 构造，不依赖进程级 register 是否成功
            urlMap[name] = url;
            if (!fileOK) {
                writeLog([NSString stringWithFormat:@"[FONT] 文件不可读: %@", path]);
                continue;
            }

            // 进程内同一 URL 只调一次 register；重复注册会返回 false 但字体仍可用
            if (![gRegisteredURLs containsObject:url]) {
                [gRegisteredURLs addObject:url];
                CFErrorRef err = NULL;
                Boolean ok = CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, &err);
                if (!ok) {
                    NSString *detail = @"未知错误";
                    if (err) {
                        CFStringRef dom = CFErrorGetDomain(err);
                        long code = CFErrorGetCode(err);
                        NSString *desc = (__bridge_transfer NSString *)CFErrorCopyDescription(err);
                        detail = [NSString stringWithFormat:@"domain=%@ code=%ld desc=%@",
                                  dom ? (__bridge NSString *)dom : @"(null)", code, desc ?: @"(null)"];
                        CFRelease(err);
                    }
                    writeLog([NSString stringWithFormat:@"[FONT] 注册返回失败 %@（仍走 URL descriptor 构造）: %@", name, detail]);
                }
            }

            // 无论 register 是否成功，都按 URL descriptor 取 PostScript 名备用
            NSString *ps = psNameForFontURL(url);
            if (ps.length) {
                map[name] = ps;
                writeLog([NSString stringWithFormat:@"[FONT] 已映射 %@ -> %@", name, ps]);
            } else {
                writeLog([NSString stringWithFormat:@"[FONT] 无法从 URL 取得 PostScript 名（将直接用 URL descriptor）: %@", path]);
            }
        }
    }
    gFontMap = [map copy];
    gFontURLMap = [urlMap copy];
    writeLog([NSString stringWithFormat:@"[FONT] 最终 ps 映射 %lu 个，URL 映射 %lu 个: %@",
              (unsigned long)gFontMap.count, (unsigned long)gFontURLMap.count, gFontMap]);
}

// ===================== 全局视图状态 =====================
static UIView             *gContainer     = nil;  // 全屏容器（挂锚点，clipsToBounds=NO）
static UIView             *gGlassHost     = nil;  // 字形磨砂宿主（frame = 字形包围盒）
static UIVisualEffectView *gBlurBackdrop = nil;  // 笔画内模糊层（layer.mask = 字形 mask）
static UIView             *gTintView      = nil;  // 笔画内染色层（layer.mask = 字形 mask）
static CALayer            *gBlurMaskLayer = nil; // 模糊层字形遮罩
static CALayer            *gTintMaskLayer  = nil;  // 染色层字形遮罩（两层不能共享同一 mask layer）
static UILabel            *gClockLabel     = nil; // 最上层清晰时钟文字

static BOOL      gLockVisible = NO;
static NSInteger gLastMinute = -1;
static NSInteger gDiagRound = 0;
static NSInteger gFrameCount = 0;   // DisplayLink 帧计数，用于低频刷新原生标签引用

// 当前生效的样式参数（高频回调内只读取，不重读盘）
// 基本
static CGFloat gClockSize = 110;          // 基础字号 pt
static CGFloat gClockOffsetY = 0;
static NSInteger gFPS = 60;
// 玻璃
static BOOL gGlassEnabled = YES;
static CGFloat gBezelWidth = 0.5;        // 边缘宽度（描边）
static CGFloat gBlurRadius = 5.0;        // 模糊强度 0–20
static CGFloat gLightTint  = 0.10;
static CGFloat gDarkTint   = 0.10;
static NSString *gTintMode = @"system";  // system / light / dark
// 可变字体
static BOOL gPresetFontEnabled = YES;
static CGFloat gFontWeight  = 400;       // wght 1–1000
static CGFloat gSizeScale   = 1.0;       // 大小倍率 0.5–3.0
static CGFloat gFontWidth   = 100;       // wdth 60–100
static CGFloat gFontHeight  = 100;       // HGHT 100–500
static CGFloat gFontSoftness = 70;       // SOFT 0–100

// BigTime 式联动：跟随被隐藏的系统原生时间标签实时 frame，不扫描通知 / 播放器卡片算避让
static UILabel      *gNativeTimeLabel = nil;  // 原生时间标签引用；系统重建视图后失效，由 sweep 刷新
static CADisplayLink *gDisplayLink = nil;     // 每帧驱动位置同步（对齐 BigTime AxsDisplayLinkDriver）

// ===================== 可变字体构造 =====================
// 最终字号 = 基础字号 × 大小倍率；粗细 / 宽度 / 高度 / 柔和走 axs66 可变字体轴。
// 优先直接由字体文件 URL descriptor 构造（不依赖进程级 register 是否成功 / 字体表是否已收录）；
// 取不到 URL 时回退 PostScript 名；再失败回退系统细体。
static UIFont *fontWithVariation(UIFontDescriptor *base, CGFloat size) {
    if (!base) return nil;
    if (gPresetFontEnabled) {
        NSDictionary<NSString *, NSNumber *> *variation = @{
            @"wght": @(gFontWeight),
            @"wdth": @(gFontWidth),
            @"HGHT": @(gFontHeight),
            @"SOFT": @(gFontSoftness),
        };
        NSDictionary *attrs =
            @{ (__bridge id)kCTFontVariationAttribute: variation };
        UIFontDescriptor *varDesc = [base fontDescriptorByAddingAttributes:attrs];
        UIFont *vf = [UIFont fontWithDescriptor:varDesc size:size];
        if (vf) return vf;
        writeLog(@"[FONT] 可变轴应用失败，回退普通字体");
    }
    return [UIFont fontWithDescriptor:base size:size];
}

static UIFont *clockFont(void) {
    CGFloat size = gClockSize * gSizeScale;
    NSString *choice = gFontFileName.length ? gFontFileName : kTime2BuiltinFontFile;
    if ([choice isEqualToString:@"system-thin"])
        return [UIFont systemFontOfSize:size weight:UIFontWeightThin];

    // 路径一：直接由文件 URL descriptor 构造（最稳，绕开进程字体表注册状态）
    NSURL *url = gFontURLMap[choice] ?: gFontURLMap[kTime2BuiltinFontFile];
    if (url) {
        NSDictionary *baseAttrs = @{ (__bridge id)kCTFontURLAttribute: url };
        UIFontDescriptor *base = [UIFontDescriptor fontDescriptorWithFontAttributes:baseAttrs];
        UIFont *f = fontWithVariation(base, size);
        if (f) return f;
    }

    // 路径二：按已注册 PostScript 名构造
    NSString *ps = gFontMap[choice] ?: gFontMap[kTime2BuiltinFontFile];
    if (ps) {
        UIFontDescriptor *base = [UIFontDescriptor fontDescriptorWithName:ps size:size];
        UIFont *f = fontWithVariation(base, size);
        if (f) return f;
        UIFont *plain = [UIFont fontWithName:ps size:size];
        if (plain) return plain;
    }

    writeLog(@"[FONT] 自定义字体构造失败，回退系统细体");
    return [UIFont systemFontOfSize:size weight:UIFontWeightThin];
}

// ===================== 文本特征识别（sweep 兜底，不依赖私有类名） =====================
static BOOL matchesTimeText(NSString *s) {
    if (!s.length) return NO;
    static NSPredicate *predicate = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        predicate = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"^\\d{1,2}:\\d{2}$"];
    });
    return [predicate evaluateWithObject:s];
}

// ===================== 视图辅助 =====================
static NSString *labelText(UILabel *lab) {
    if (lab.text.length) return lab.text;
    return lab.attributedText.string;
}

static NSString *viewPath(UIView *v) {
    NSMutableArray *parts = [NSMutableArray array];
    UIView *cur = v;
    while (cur) {
        [parts insertObject:NSStringFromClass([cur class]) atIndex:0];
        cur = cur.superview;
    }
    return [parts componentsJoinedByString:@" > "];
}

static BOOL isStatusBarOrSwitcher(UIView *v) {
    NSString *cls = NSStringFromClass([v class]);
    if ([cls containsString:@"StatusBar"]) return YES;
    if ([viewPath(v) containsString:@"StatusBar"]) return YES;
    UIWindow *win = v.window;
    if (win && [NSStringFromClass([win class]) containsString:@"Switcher"]) return YES;
    return NO;
}

static UIView *fullscreenAncestor(UIView *label) {
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    UIView *node = label;
    while (node.superview) {
        node = node.superview;
        if (node.bounds.size.height >= screenH * 0.75) return node;
    }
    return label.superview;
}

static UIView *visibleAnchor(UIView *anchor) {
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    UIView *node = anchor;
    while (node) {
        if (!node.isHidden && node.bounds.size.height >= screenH * 0.50) return node;
        node = node.superview;
    }
    return anchor;
}

static NSArray<UIView *> *superviewChain(UIView *label) {
    NSMutableArray<UIView *> *chain = [NSMutableArray array];
    UIView *node = label.superview;
    while (node) { [chain addObject:node]; node = node.superview; }
    return chain;
}

static UIView *commonAncestorOfChains(NSArray<NSArray<UIView *> *> *chains) {
    if (chains.count == 0) return nil;
    if (chains.count == 1) return chains[0].firstObject;
    NSUInteger minLen = NSNotFound;
    for (NSArray *c in chains) minLen = MIN(minLen, c.count);
    UIView *common = nil;
    for (NSUInteger i = 0; i < minLen; i++) {
        UIView *ref = chains[0][i];
        BOOL same = YES;
        for (NSArray *c in chains) { if (c[i] != ref) { same = NO; break; } }
        if (!same) break;
        common = ref;
    }
    return common;
}

static NSMutableSet *collectWindows(void) {
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableSet *windows = [NSMutableSet set];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in app.windows) [windows addObject:w];
#pragma clang diagnostic pop
    for (UIScene *sc in app.connectedScenes)
        if ([sc respondsToSelector:@selector(windows)])
            for (UIWindow *w in [(id)sc windows]) [windows addObject:w];
    return windows;
}

static UIWindow *bestDisplayWindow(void) {
    UIWindow *best = nil;
    for (UIWindow *w in collectWindows()) {
        if (w.isHidden) continue;
        if (!best || w.bounds.size.height > best.bounds.size.height) best = w;
    }
    return best;
}

// ===================== 挂载锚点（纯文本特征 sweep，不依赖私有类名） =====================
static UIView *findNativeAnchor(void) {
    NSMutableArray<NSArray<UIView *> *> *chains = [NSMutableArray array];
    UIView *timeLabel = nil;
    UIView *firstLabel = nil;
    BOOL diag = (gDiagRound < 10);
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    NSInteger visited = 0;

    for (UIWindow *win in collectWindows()) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
        while (stack.count) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            if (++visited > 4000) break;  // 视图树异常膨胀时兜底，避免主线程卡死
            if ([v isKindOfClass:[UILabel class]]) {
                NSString *text = labelText((UILabel *)v);
                if (matchesTimeText(text)) {
                    [chains addObject:superviewChain(v)];
                    if (!firstLabel) firstLabel = v;
                    if (!timeLabel) timeLabel = v;
                    if (diag) writeLog([NSString stringWithFormat:
                        @"[ANCHOR-DIAG] text=%@ label=%@ path=%@",
                        text, NSStringFromClass([v class]), viewPath(v)]);
                }
            }
            for (UIView *sub in v.subviews) [stack addObject:sub];
        }
    }

    UIView *common = commonAncestorOfChains(chains);
    UIView *anchor = nil;
    if (common && common.bounds.size.height >= screenH * 0.50) anchor = common;
    else if (timeLabel ?: firstLabel) anchor = fullscreenAncestor(timeLabel ?: firstLabel);
    if (anchor) anchor = visibleAnchor(anchor);

    if (anchor) writeLog([NSString stringWithFormat:
        @"[ANCHOR-CHOICE] anchor=%@ window=%@ bounds=%@",
        NSStringFromClass([anchor class]),
        NSStringFromClass([anchor.window class]),
        NSStringFromCGRect(anchor.bounds)]);
    return anchor;
}

// ===================== 自定义视图构建（字形磨砂：模糊 / 染色只落在笔画内） =====================
static UIBlurEffectStyle thinBlurStyleForDark(BOOL dark) {
    return dark ? UIBlurEffectStyleSystemUltraThinMaterialDark
                : UIBlurEffectStyleSystemUltraThinMaterialLight;
}

static void ensureContainer(void) {
    if (gContainer) return;

    UIView *anchor = findNativeAnchor();
    BOOL fellBackToWindow = NO;
    if (!anchor) { anchor = bestDisplayWindow(); fellBackToWindow = YES; }
    if (!anchor) { writeLog(@"[ERR] 找不到挂载锚点"); return; }

    gContainer = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gContainer.backgroundColor = [UIColor clearColor];
    gContainer.userInteractionEnabled = NO;
    gContainer.clipsToBounds = NO;
    gContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [anchor addSubview:gContainer];

    BOOL dark = (gContainer.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);

    // 1) 字形磨砂宿主：frame 后续按字形包围盒设置；不裁剪，避免笔画被切
    gGlassHost = [[UIView alloc] init];
    gGlassHost.userInteractionEnabled = NO;
    gGlassHost.clipsToBounds = NO;
    [gContainer addSubview:gGlassHost];

    // 2) 笔画内模糊层：UIVisualEffectView，外层 layer.mask 用字形遮罩
    gBlurBackdrop = [[UIVisualEffectView alloc] initWithEffect:
                     [UIBlurEffect effectWithStyle:thinBlurStyleForDark(dark)]];
    gBlurBackdrop.userInteractionEnabled = NO;
    gBlurBackdrop.clipsToBounds = NO;
    [gGlassHost addSubview:gBlurBackdrop];

    // 3) 笔画内染色层：同样挂字形遮罩
    gTintView = [[UIView alloc] init];
    gTintView.userInteractionEnabled = NO;
    gTintView.clipsToBounds = NO;
    gTintView.backgroundColor = [UIColor whiteColor];
    [gGlassHost addSubview:gTintView];

    // 4) 两个独立字形遮罩层（CALayer.mask 不能被两个 layer 共享）
    gBlurMaskLayer = [CALayer layer];
    gBlurMaskLayer.contentsGravity = kCAGravityResize;
    gTintMaskLayer = [CALayer layer];
    gTintMaskLayer.contentsGravity = kCAGravityResize;

    // 5) 时钟文字（最上层清晰）
    gClockLabel = [[UILabel alloc] init];
    gClockLabel.backgroundColor = [UIColor clearColor];
    gClockLabel.adjustsFontSizeToFitWidth = NO;
    gClockLabel.textAlignment = NSTextAlignmentCenter;
    gClockLabel.userInteractionEnabled = NO;
    [gContainer addSubview:gClockLabel];

    writeLog([NSString stringWithFormat:
        @"[OK]%s anchor=%@ window=%@ bounds=%@",
        fellBackToWindow ? " [FALLBACK-WINDOW]" : "",
        NSStringFromClass([anchor class]),
        NSStringFromClass([anchor.window class]),
        NSStringFromCGRect(anchor.bounds)]);
}

static void relinkIfNeeded(void) {
    if (!gContainer) return;
    if (gContainer.window) return;
    UIView *anchor = findNativeAnchor();
    if (!anchor) anchor = bestDisplayWindow();
    if (!anchor) return;
    gContainer.frame = [UIScreen mainScreen].bounds;
    gContainer.clipsToBounds = NO;
    [anchor addSubview:gContainer];
    writeLog([NSString stringWithFormat:@"[RELINK] anchor=%@", NSStringFromClass([anchor class])]);
}

// ===================== 字形遮罩图像（同文字 / 同字体 / 离屏渲染，白字透明底作为 alpha mask） =====================
static UIImage *glyphMaskImage(NSString *text, UIFont *font, CGSize *outSize) {
    NSDictionary<NSAttributedStringKey, id> *attr = @{ NSFontAttributeName: font };
    CGSize textSize = [text sizeWithAttributes:attr];
    CGFloat pad = MAX(10.0, gBezelWidth * 2.0 + 8.0);
    CGSize size = CGSizeMake(ceil(textSize.width + pad * 2.0),
                             ceil(textSize.height + pad * 2.0));
    CGFloat scale = [UIScreen mainScreen].scale;

    UIGraphicsBeginImageContextWithOptions(size, NO, scale);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (ctx) {
        CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
        [text drawInRect:CGRectMake(pad, pad, textSize.width, textSize.height)
          withAttributes:attr];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (outSize) *outSize = size;
    return img;
}

// ===================== 文本刷新 =====================
static NSString *clockText(void) { return t2ClockString(); }

static void refreshTexts(void) {
    if (!gClockLabel) return;
    NSString *text = clockText();
    UIFont *font = clockFont();
    NSMutableAttributedString *mas =
        [[NSMutableAttributedString alloc] initWithString:text
            attributes:@{ NSFontAttributeName: font,
                          NSForegroundColorAttributeName: [UIColor colorWithWhite:0.95 alpha:1.0] }];
    if (gBezelWidth > 0) {
        [mas addAttribute:NSStrokeWidthAttributeName value:@(gBezelWidth)
                    range:NSMakeRange(0, mas.length)];
        [mas addAttribute:NSStrokeColorAttributeName value:[UIColor colorWithWhite:0.95 alpha:1.0]
                    range:NSMakeRange(0, mas.length)];
    }
    gClockLabel.attributedText = mas;
}

// ===================== 原生视图隐藏（sweep 文本特征兜底；跳过状态栏 / 切换器 / 自身子树） =====================
static void dumpAndHideNative(void) {
    if (!prefEnabled() || !gHideStockTime || !gClockEnabled) return;
    BOOL diag = (gDiagRound < 10);
    int hidden = 0;

    for (UIWindow *win in collectWindows()) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
        while (stack.count) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            if (v == gContainer || v == gClockLabel || v == gGlassHost) continue;
            if (isStatusBarOrSwitcher(v)) {
                for (UIView *sub in v.subviews) [stack addObject:sub];
                continue;
            }
            if (![v isKindOfClass:[UILabel class]]) {
                for (UIView *sub in v.subviews) [stack addObject:sub];
                continue;
            }
            UILabel *lab = (UILabel *)v;
            NSString *text = labelText(lab);
            UIWindow *labWin = lab.window;
            CGPoint originInWindow = labWin ? [lab convertPoint:CGPointZero toView:labWin] : lab.frame.origin;
            BOOL inStatusBar = (originInWindow.y < 50);
            // 只隐藏原生时间；原生日期 / 星期保留系统原样
            BOOL hit = !inStatusBar && matchesTimeText(text);
            if (diag && hit) {
                writeLog([NSString stringWithFormat:
                    @"[DIAG] text=%@ frame=%@ path=%@",
                    text, NSStringFromCGRect(lab.frame), viewPath(lab)]);
            }
            // 命中即缓存原生时间标签引用（BigTime sourceLabel），供每帧读取实时 frame 做联动；
            // 无论此前是否已隐藏，都刷新到当前有效标签，系统重建视图后由下一轮 sweep 替换旧引用
            if (hit) gNativeTimeLabel = lab;
            if (hit && !lab.isHidden) {
                lab.hidden = YES;
                hidden++;
                writeLog([NSString stringWithFormat:@"[HIDE] %@ text=%@",
                          NSStringFromClass([lab class]), text]);
            }
            for (UIView *sub in v.subviews) [stack addObject:sub];
        }
    }
    if (hidden > 0) writeLog([NSString stringWithFormat:@"[SWEEP] hidden=%d", hidden]);
    if (diag) gDiagRound++;
}

// 关闭总开关：恢复此前被 sweep 隐藏的原生时间标签（日期从未隐藏，保持系统原样）
static void restoreNative(void) {
    for (UIWindow *win in collectWindows()) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
        while (stack.count) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            if (isStatusBarOrSwitcher(v)) {
                for (UIView *sub in v.subviews) [stack addObject:sub];
                continue;
            }
            if ([v isKindOfClass:[UILabel class]]) {
                UILabel *lab = (UILabel *)v;
                NSString *text = labelText(lab);
                UIWindow *labWin = lab.window;
                CGPoint originInWindow = labWin ? [lab convertPoint:CGPointZero toView:labWin] : lab.frame.origin;
                BOOL inStatusBar = (originInWindow.y < 50);
                if (!inStatusBar && lab.isHidden && matchesTimeText(text)) {
                    lab.hidden = NO;
                    writeLog([NSString stringWithFormat:@"[RESTORE] %@ text=%@",
                              NSStringFromClass([lab class]), text]);
                }
            }
            for (UIView *sub in v.subviews) [stack addObject:sub];
        }
    }
    gNativeTimeLabel = nil;  // 关闭插件后释放旧原生标签引用，避免残留指针
}

// ===================== BigTime 式联动：跟随系统原生时间标签实时 frame =====================
// 只读原生标签 frame，不修改系统视图；不 hook setFrame:/setCenter:，不扫描通知 / 播放器卡片。
// 原生标签被 hidden 后其 frame 仍由系统布局更新；播放器 / 通知上推、回缩时系统移动该标签，
// 自定义时钟对齐到它的实时 frame，自然跟随联动、回缩（对齐 BigTime syncFromSourceLabel: 模式）。

// 原生时间标签在 gContainer 坐标系中的 frame；标签失效 / 脱离视图树时返回 CGRectZero
static CGRect nativeFrameInContainer(void) {
    UILabel *src = gNativeTimeLabel;
    if (!src || !src.superview || !src.window || !gContainer) return CGRectZero;
    CGRect f = [src convertRect:src.bounds toView:gContainer];
    if (f.size.width < 10 || f.size.height < 10) return CGRectZero;
    return f;
}

// 仅同步自定义时钟与玻璃宿主位置（每帧 DisplayLink 调用；不重建遮罩、不重读盘）。
// 优先对齐原生时间标签实时 frame；标签失效时回退默认垂直位置。
static void syncClockPosition(void) {
    if (!gContainer || !gClockLabel || !gClockEnabled) return;
    CGFloat containerW = gContainer.bounds.size.width;
    CGFloat containerH = gContainer.bounds.size.height;

    CGRect src = nativeFrameInContainer();
    CGFloat centerX, centerY;
    if (!CGRectIsEmpty(src)) {
        // BigTime syncFromSourceLabel: 模式：中心跟随原生标签实时 frame，系统上推 / 回缩时同步联动
        centerX = CGRectGetMidX(src);
        centerY = CGRectGetMidY(src) + gClockOffsetY;
    } else {
        centerX = containerW / 2.0;
        centerY = containerH * 0.30 + gClockOffsetY;
    }
    // 位置保护：坐标异常时也不允许时钟飞出可见屏幕区域
    centerY = MAX(containerH * 0.08, MIN(containerH * 0.72, centerY));

    gClockLabel.center = CGPointMake(centerX, centerY);
    gGlassHost.center = gClockLabel.center;
}

// ===================== 完整重排视图（样式变更 / 分钟切换调用；高频回调只缓存参数） =====================
static void relayoutViews(void) {
    if (!gContainer || !gClockLabel) return;

    BOOL showClock = gClockEnabled;

    gClockLabel.hidden = !showClock;
    gGlassHost.hidden  = !showClock;
    gBlurBackdrop.hidden = !(showClock && gGlassEnabled);
    gTintView.hidden  = !(showClock && gGlassEnabled);

    if (!showClock) return;

    refreshTexts();
    [gClockLabel sizeToFit];

    // 位置：跟随原生标签 frame（内部含回退与钳制）
    syncClockPosition();

    // 重建字形遮罩（文字 / 字体 / 尺寸变化时同步）；磨砂宿主尺寸 = 遮罩图像尺寸，中心与文字对齐
    NSString *text = gClockLabel.attributedText.string ?: gClockLabel.text;
    UIFont *font = clockFont();
    CGSize glyphSize;
    UIImage *maskImg = glyphMaskImage(text, font, &glyphSize);

    gGlassHost.bounds = CGRectMake(0, 0, glyphSize.width, glyphSize.height);
    gGlassHost.center = gClockLabel.center;
    gBlurBackdrop.frame = gGlassHost.bounds;
    gTintView.frame = gGlassHost.bounds;

    if (maskImg) {
        gBlurMaskLayer.frame = gGlassHost.bounds;
        gTintMaskLayer.frame = gGlassHost.bounds;
        gBlurMaskLayer.contents = (__bridge id)maskImg.CGImage;
        gTintMaskLayer.contents = (__bridge id)maskImg.CGImage;
        gBlurBackdrop.layer.mask = gBlurMaskLayer;
        gTintView.layer.mask = gTintMaskLayer;
    }

    // 模糊强度：UIVisualEffectView 档位固定，用整体 alpha 近似 0–20 区间
    gBlurBackdrop.alpha = (gBlurRadius <= 0) ? 0.0 : MIN(1.0, gBlurRadius / 10.0);

    // 染色 alpha：按深浅模式选择浅色 / 深色染色值
    BOOL dark;
    if ([gTintMode isEqualToString:@"light"]) dark = NO;
    else if ([gTintMode isEqualToString:@"dark"]) dark = YES;
    else dark = (gContainer.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    gTintView.alpha = dark ? gDarkTint : gLightTint;
    gTintView.backgroundColor = dark ? [UIColor colorWithWhite:0.1 alpha:1.0]
                                     : [UIColor whiteColor];
}

// ===================== 样式应用（必须主线程；从磁盘读盘只在这里与 DisplayLink 状态切换时调用） =====================
static void applyStyles(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ applyStyles(); });
        return;
    }

    NSDictionary *prefs = loadPrefs();
    gPrefsEnabled  = readBool(prefs, @"Enable", YES);
    gClockEnabled  = readBool(prefs, @"ClockEnabled", YES);
    gHideStockTime = readBool(prefs, @"HideStockTime", YES);

    if (!gPrefsEnabled) {
        if (gContainer) gContainer.hidden = YES;
        restoreNative();
        return;
    }

    if (!gFontMap.count || !gFontURLMap.count) registerCustomFonts();
    ensureContainer();
    relinkIfNeeded();
    if (!gContainer) return;

    // 基本
    gClockSize    = readFloat(prefs, @"ClockSize", 110);
    gClockOffsetY = readFloat(prefs, @"ClockVerticalOffset", 0);
    gFPS          = MAX(1, MIN(120, readInt(prefs, @"FPS", 60)));

    // 玻璃
    gGlassEnabled = readBool(prefs, @"GlassEnabled", YES);
    gBezelWidth   = clampFloat(readFloat(prefs, @"BezelWidth", 0.5), 0, 10);
    gBlurRadius   = clampFloat(readFloat(prefs, @"Blur", 5.0), 0, 20);
    gLightTint    = clampFloat(readFloat(prefs, @"LightTintAlpha", 0.10), 0, 1);
    gDarkTint     = clampFloat(readFloat(prefs, @"DarkTintAlpha", 0.10), 0, 1);
    gTintMode     = readString(prefs, @"TintOverrideMode", @"system");

    // 可变字体
    gPresetFontEnabled = readBool(prefs, @"PresetFontEnabled", YES);
    id fontChoice = prefs[@"FontName"];
    gFontFileName = ([fontChoice isKindOfClass:[NSString class]] && [(NSString *)fontChoice length])
                    ? [((NSString *)fontChoice) copy] : kTime2BuiltinFontFile;
    gFontWeight   = clampFloat(readFloat(prefs, @"FontWeight", 400), 1, 1000);
    gSizeScale    = clampFloat(readFloat(prefs, @"SizeScale", 1.0), 0.5, 3.0);
    gFontWidth    = clampFloat(readFloat(prefs, @"FontWidth", 100), 60, 100);
    gFontHeight   = clampFloat(readFloat(prefs, @"FontHeight", 100), 100, 500);
    gFontSoftness = clampFloat(readFloat(prefs, @"FontSoftness", 70), 0, 100);

    gContainer.hidden = NO;
    [gContainer.superview bringSubviewToFront:gContainer];

    dumpAndHideNative();
    relayoutViews();
    refreshTexts();

    writeLog([NSString stringWithFormat:
        @"[STYLE] 开关=%d 时钟=%d 隐藏原生=%d 基础字号=%.0f 倍率=%.2f 偏移=%.0f 字体=%@ FPS=%ld | 玻璃=%d 边缘=%.1f 模糊=%.1f 浅染=%.2f 深染=%.2f 模式=%@ | 粗细=%.0f 宽=%.0f 高=%.0f 柔和=%.0f 跟随原生=%d",
        gPrefsEnabled, gClockEnabled, gHideStockTime, gClockSize, gSizeScale,
        gClockOffsetY, gFontFileName, (long)gFPS,
        gGlassEnabled, gBezelWidth, gBlurRadius, gLightTint, gDarkTint, gTintMode,
        gFontWeight, gFontWidth, gFontHeight, gFontSoftness, gNativeTimeLabel != nil]);
}

// ===================== CADisplayLink 每帧驱动（对齐 BigTime AxsDisplayLinkDriver；非 1 秒定时器） =====================
// 每帧只做轻量位置同步；分钟切换才刷新文字 / 重建遮罩；低频兜底刷新原生标签引用。
@interface Time2DisplayLinkBridge : NSObject
@property (nonatomic, copy) void (^tickBlock)(void);
- (void)tick:(CADisplayLink *)link;
@end
@implementation Time2DisplayLinkBridge
- (void)tick:(CADisplayLink *)link { (void)link; if (self.tickBlock) self.tickBlock(); }
@end

static Time2DisplayLinkBridge *gBridge = nil;

static void startDisplayLinkIfNeeded(void) {
    if (gDisplayLink || !gLockVisible) return;
    if (!gBridge) gBridge = [[Time2DisplayLinkBridge alloc] init];
    gBridge.tickBlock = ^{
        if (!gLockVisible) return;
        gFrameCount++;

        NSCalendar *cal = [NSCalendar currentCalendar];
        NSInteger minute = [cal component:NSCalendarUnitMinute fromDate:[NSDate date]];

        if (minute != gLastMinute) {
            gLastMinute = minute;
            refreshTexts();
            dumpAndHideNative();
            relayoutViews();
        } else {
            // 每帧跟随原生标签实时 frame，系统上推 / 回缩时平滑联动
            syncClockPosition();
            // 约每秒刷新一次原生标签引用，应对系统重建视图导致旧引用失效
            if (gFrameCount % 30 == 0) dumpAndHideNative();
        }
    };
    gDisplayLink = [CADisplayLink displayLinkWithTarget:gBridge selector:@selector(tick:)];
    gDisplayLink.preferredFramesPerSecond = gFPS;
    [gDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

static void stopDisplayLink(void) {
    if (gDisplayLink) {
        [gDisplayLink invalidate];
        gDisplayLink = nil;
    }
    if (gBridge) gBridge.tickBlock = nil;
}

// ===================== 锁屏可见状态（由系统公开通知 + 延时 sweep 驱动，不 hook 私有控制器） =====================
static void lockScreenDidAppear(NSString *source) {
    BOOL wasHidden = !gLockVisible;
    gLockVisible = YES;
    writeLog([NSString stringWithFormat:@"[APPEAR] source=%@%s", source, wasHidden ? " (was hidden)" : ""]);
    dispatch_async(dispatch_get_main_queue(), ^{
        applyStyles();
        dumpAndHideNative();
        refreshTexts();
        startDisplayLinkIfNeeded();
    });
}

static void lockScreenDidDisappear(NSString *source) {
    gLockVisible = NO;
    writeLog([NSString stringWithFormat:@"[DISAPPEAR] source=%@", source]);
    dispatch_async(dispatch_get_main_queue(), ^{
        stopDisplayLink();
        if (gContainer) gContainer.hidden = YES;
    });
}

// ===================== 偏好变更（Darwin 通知，主线程实时生效） =====================
static void prefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                         const void *object, CFDictionaryRef userInfo) {
    writeLog(@"[NOTIFY] 设置变更，实时刷新");
    dispatch_async(dispatch_get_main_queue(), ^{
        // 直接读盘判断总开关，避免沿用上一次内存中的旧全局值
        NSDictionary *prefs = loadPrefs();
        if (readBool(prefs, @"Enable", YES)) {
            registerCustomFonts();
            applyStyles();
            dumpAndHideNative();
        } else {
            gPrefsEnabled = NO;
            if (gContainer) gContainer.hidden = YES;
            restoreNative();
        }
    });
}

// ===================== 加载入口 =====================
%ctor {
    writeLog(@"Time2 已加载（v1.0.0-6：字形磨砂 + 可变字体轴 + DisplayLink 跟随原生标签联动，仅 sweep 兜底，无私有类 hook）");
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{ registerCustomFonts(); });
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                         NULL, &prefsChanged,
                                         (__bridge CFStringRef)kTime2PrefsChangedNotification,
                                         NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

        // BigTime 11.4.5 实证的应用生命周期公开通知（不依赖私有控制器类名）
        NSArray *appearNames = @[
            UIApplicationDidFinishLaunchingNotification,
            UIApplicationDidBecomeActiveNotification,
            UIApplicationWillEnterForegroundNotification
        ];
        for (NSString *n in appearNames)
            [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil
                                                                queue:[NSOperationQueue mainQueue]
                                                           usingBlock:^(NSNotification *note) {
            lockScreenDidAppear([NSString stringWithFormat:@"notify:%@", n]);
        }];

        NSArray *disappearNames = @[
            UIApplicationWillResignActiveNotification,
            UIApplicationDidEnterBackgroundNotification
        ];
        for (NSString *n in disappearNames)
            [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil
                                                                queue:[NSOperationQueue mainQueue]
                                                           usingBlock:^(NSNotification *note) {
            lockScreenDidDisappear([NSString stringWithFormat:@"notify:%@", n]);
        }];

        // 启动兜底：SpringBoard 视图树就绪后多次尝试挂载与 sweep
        for (NSNumber *d in @[@1.0, @2.5, @5.0, @9.0]) {
            NSString *src = [NSString stringWithFormat:@"boot-%.1fs", d.doubleValue];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ lockScreenDidAppear(src); });
        }
    }
}
