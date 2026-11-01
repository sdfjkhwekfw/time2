//
//  Time2.xm
//  时间2（Time2）— 复刻 BigTime 精简版
//
//  范围（本版）：
//    - 隐藏系统原生时间；挂载自定义大字时钟（24h HH:mm，内置 axs66.otf，面板可切换预设字体）
//    - 原生日期 / 星期保留系统原样显示，本插件不渲染日期
//    - 时钟垂直偏移、字号、帧率上限、基础模糊 + 高光 + 染色玻璃近似
//  不做（后续版本）：渐变 / 描边 / 可变字体五轴 / 颜色选择 / 农历 / 日期自定义 /
//                    backboardd Metal 折射色散菲涅尔 / 通知上推高度联动。
//
//  结构保持模块化，便于之后整体平移并入 LockTime 主插件。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <rootless.h>
#import <substrate.h>
#import "clockformat.h"

// ===================== 常量（并入 LockTime 时仅需改本段域 / 路径 / 通知名） =====================
static NSString *const kTime2Domain   = @"com.xiaoyu.time2";
static NSString *const kTime2PrefsPath = @"/var/mobile/Library/Preferences/com.xiaoyu.time2.plist";
static NSString *const kTime2LogPath  = @"/var/mobile/Time2.log";
// 随包内置字体目录：rootless 前缀下（layout/Library/Time2/Fonts → /var/jb/Library/Time2/Fonts）
// ROOT_PATH_NS 为运行时调用，不能用于 const 编译期初始化，注册时再取路径
static NSString *const kTime2BuiltinFontSubdir = @"/Library/Time2/Fonts";
// 用户可替换 / 追加字体目录：运行时创建，不随包安装
static NSString *const kTime2UserFontsDir = @"/var/mobile/Time2/Fonts";
static NSString *const kTime2PrefsChangedNotification = @"com.xiaoyu.time2.prefschanged";
// 随包内置字体文件名（位于 kTime2BuiltinFontsDir）
static NSString *const kTime2BuiltinFontFile = @"axs66.otf";

// ===================== 日志（追加写 /var/mobile/Time2.log） =====================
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

static BOOL gPrefsEnabled = YES;
static BOOL gClockEnabled  = YES;
static BOOL gHideStockTime = YES;

static BOOL prefEnabled(void) { return gPrefsEnabled; }

// ===================== 自定义字体注册（复用已验证 CoreText URL 模式） =====================
static NSDictionary<NSString *, NSString *> *gFontMap = nil;
// 面板所选字体文件名（内置 axs66.otf；system-thin = 系统细体）
static NSString *gFontFileName = nil;

static void registerCustomFonts(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    // 用户目录运行时创建；内置目录由 deb 随包安装，不创建
    [fm createDirectoryAtPath:kTime2UserFontsDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    // 先扫内置目录，再扫用户目录；同名用户字体覆盖内置
    NSArray<NSString *> *fontDirs = @[ROOT_PATH_NS(kTime2BuiltinFontSubdir), kTime2UserFontsDir];
    for (NSString *dir in fontDirs) {
        NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[];
        for (NSString *name in files) {
            NSString *lower = name.lowercaseString;
            if (![lower hasSuffix:@".ttf"] && ![lower hasSuffix:@".otf"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            NSURL *url = [NSURL fileURLWithPath:path];
            CFErrorRef err = NULL;
            Boolean ok = CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, &err);
            if (!ok) {
                writeLog([NSString stringWithFormat:@"[FONT] 注册失败 %@", name]);
                if (err) CFRelease(err);
                continue;
            }
            NSDictionary<NSString *, NSURL *> *attrs = @{ (__bridge NSString *)kCTFontURLAttribute: url };
            CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attrs);
            if (desc) {
                CTFontRef ct = CTFontCreateWithFontDescriptor(desc, 12.0, NULL);
                if (ct) {
                    CFStringRef psRef = CTFontCopyPostScriptName(ct);
                    if (psRef) {
                        NSString *ps = (__bridge_transfer NSString *)psRef;
                        if (ps.length) map[name] = ps;
                    }
                    CFRelease(ct);
                }
                CFRelease(desc);
            }
        }
    }
    gFontMap = [map copy];
    if (gFontMap.count)
        writeLog([NSString stringWithFormat:@"[FONT] 已注册 %lu 个字体", (unsigned long)gFontMap.count]);
}

// 按面板所选字体文件名取字体；system-thin 走系统细体；找不到回退内置 axs66，再回退系统细体
static UIFont *clockFontOfSize(CGFloat size) {
    NSString *choice = gFontFileName.length ? gFontFileName : kTime2BuiltinFontFile;
    if ([choice isEqualToString:@"system-thin"]) {
        return [UIFont systemFontOfSize:size weight:UIFontWeightThin];
    }
    // 先按所选文件名查已注册字体的 PostScript 名
    NSString *ps = gFontMap[choice];
    if (!ps) ps = gFontMap[kTime2BuiltinFontFile];  // 所选缺失时回退内置
    if (ps) {
        UIFont *custom = [UIFont fontWithName:ps size:size];
        if (custom) return custom;
        writeLog([NSString stringWithFormat:@"[FONT] %@ 加载失败，回退系统细体", choice]);
    }
    return [UIFont systemFontOfSize:size weight:UIFontWeightThin];
}

// ===================== 全局视图状态 =====================
static UIView          *gContainer     = nil;
static UIView          *gAnchorView    = nil;
static UIVisualEffectView *gGlassBackdrop = nil;   // 模糊底板（围绕时钟文字）
static CAGradientLayer *gHighlightLayer = nil;    // 顶部高光渐变
static UIView          *gTintView      = nil;      // 整体染色层
static UILabel         *gClockLabel    = nil;

static BOOL      gLockVisible = NO;
static dispatch_source_t gTimer = nil;
static NSInteger gLastMinute = -1;
static NSInteger gDiagRound = 0;

// 当前生效的样式参数（高频回调内只读取，不重读盘）
static CGFloat gClockSize = 110;
static CGFloat gClockOffsetY = 0;
static CGFloat gBlurRadius   = 20;
static CGFloat gHighlightAlpha = 0.5;
static CGFloat gTintAlpha     = 0.3;
static NSInteger gFPS = 60;

// ===================== 文本特征识别 =====================
static BOOL matchesTimeText(NSString *s) {
    if (!s.length) return NO;
    NSPredicate *p = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"^\\d{1,2}:\\d{2}$"];
    return [p evaluateWithObject:s];
}

// ===================== 视图辅助（复用 LockTime 已验证模式） =====================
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

// ===================== 挂载锚点（真机实证 CSProminentDisplayView 为时间父容器） =====================
static UIView *findNativeAnchor(void) {
    NSMutableArray<NSArray<UIView *> *> *chains = [NSMutableArray array];
    UIView *timeLabel = nil;
    UIView *firstLabel = nil;
    BOOL diag = (gDiagRound < 10);
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;

    for (UIWindow *win in collectWindows()) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
        while (stack.count) {
            UIView *v = stack.lastObject; [stack removeLastObject];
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

// ===================== 自定义视图构建 =====================
static UILabel *makeLabel(void) {
    UILabel *l = [[UILabel alloc] init];
    l.backgroundColor = [UIColor clearColor];
    l.adjustsFontSizeToFitWidth = NO;
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

static void ensureContainer(void) {
    if (gContainer) return;

    UIView *anchor = findNativeAnchor();
    BOOL fellBackToWindow = NO;
    if (!anchor) { anchor = bestDisplayWindow(); fellBackToWindow = YES; }
    if (!anchor) { writeLog(@"[ERR] 找不到挂载锚点"); return; }

    gAnchorView = anchor;
    gContainer = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gContainer.backgroundColor = [UIColor clearColor];
    gContainer.userInteractionEnabled = NO;
    gContainer.clipsToBounds = NO;
    gContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [anchor addSubview:gContainer];

    // 层级：模糊底板 → 高光 → 染色 → 时钟文字（原生日期保留系统原样，不挂自定义日期）
    gGlassBackdrop = [[UIVisualEffectView alloc] initWithEffect:
                      [UIBlurEffect effectWithStyle:UIBlurEffectStyleRegular]];
    gGlassBackdrop.userInteractionEnabled = NO;
    gGlassBackdrop.layer.cornerRadius = 28;
    gGlassBackdrop.layer.masksToBounds = YES;
    [gContainer addSubview:gGlassBackdrop];

    gHighlightLayer = [CAGradientLayer layer];
    gHighlightLayer.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:gHighlightAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor
    ];
    gHighlightLayer.locations = @[@0.0, @1.0];
    gHighlightLayer.startPoint = CGPointMake(0.5, 0.0);
    gHighlightLayer.endPoint = CGPointMake(0.5, 1.0);
    [gGlassBackdrop.layer addSublayer:gHighlightLayer];

    gTintView = [[UIView alloc] init];
    gTintView.userInteractionEnabled = NO;
    gTintView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:gTintAlpha];
    gTintView.layer.cornerRadius = 28;
    gTintView.layer.masksToBounds = YES;
    [gGlassBackdrop addSubview:gTintView];

    gClockLabel = makeLabel();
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
    gAnchorView = anchor;
    gContainer.frame = [UIScreen mainScreen].bounds;
    gContainer.clipsToBounds = NO;
    [anchor addSubview:gContainer];
    writeLog([NSString stringWithFormat:@"[RELINK] anchor=%@", NSStringFromClass([anchor class])]);
}

// ===================== 文本刷新 =====================
static void refreshTexts(void) {
    if (gClockLabel) gClockLabel.text = t2ClockString();
}

// ===================== 原生视图隐藏（遍历兜底） =====================
static void dumpAndHideNative(void) {
    if (!prefEnabled() || !gHideStockTime || !gClockEnabled) return;
    BOOL diag = (gDiagRound < 10);
    int hidden = 0;

    for (UIWindow *win in collectWindows()) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
        while (stack.count) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            if (v == gContainer || v == gClockLabel) continue;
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
}

// 仅按已落到全局的参数重排视图（高频布局回调调用，不重读磁盘 plist）
static void relayoutViews(void) {
    if (!gContainer || !gClockLabel) return;

    CGFloat containerW = gContainer.bounds.size.width;
    CGFloat containerH = gContainer.bounds.size.height;
    BOOL showClock = gClockEnabled;

    gClockLabel.hidden = !showClock;
    gGlassBackdrop.hidden = !showClock;
    gTintView.hidden = !showClock;

    if (!showClock) return;

    gClockLabel.font = clockFontOfSize(gClockSize);
    gClockLabel.textColor = [UIColor colorWithWhite:0.95 alpha:1.0];
    gClockLabel.frame = CGRectMake(0, 0, containerW, gClockSize + 20);
    gClockLabel.textAlignment = NSTextAlignmentCenter;
    [gClockLabel sizeToFit];
    CGFloat clockTopY = containerH * 0.30 + gClockOffsetY;
    gClockLabel.center = CGPointMake(containerW / 2.0, clockTopY + gClockLabel.bounds.size.height / 2.0);

    CGFloat padX = 28, padY = 16;
    gGlassBackdrop.frame = CGRectInset(gClockLabel.frame, -padX, -padY);
    gHighlightLayer.frame = gGlassBackdrop.bounds;
    gHighlightLayer.opacity = gHighlightAlpha;
    gHighlightLayer.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:gHighlightAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor
    ];
    gTintView.frame = gGlassBackdrop.bounds;
    gTintView.alpha = gTintAlpha;
    gGlassBackdrop.alpha = (gBlurRadius <= 0) ? 0.0 : MIN(1.0, gBlurRadius / 20.0);
}

// ===================== 样式应用（必须主线程；从磁盘读盘只在这里与定时器状态切换时调用） =====================
static void applyStyles(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ applyStyles(); });
        return;
    }

    NSDictionary *prefs = loadPrefs();
    gPrefsEnabled = readBool(prefs, @"Enable", YES);
    gClockEnabled = readBool(prefs, @"ClockEnabled", YES);
    gHideStockTime = readBool(prefs, @"HideStockTime", YES);

    if (!gPrefsEnabled) {
        gContainer.hidden = YES;
        restoreNative();
        return;
    }

    if (!gFontMap) registerCustomFonts();
    ensureContainer();
    relinkIfNeeded();
    if (!gContainer) return;

    gClockSize    = readFloat(prefs, @"ClockSize", 110);
    gClockOffsetY = readFloat(prefs, @"ClockVerticalOffset", 0);
    gBlurRadius  = readFloat(prefs, @"Blur", 20);
    gHighlightAlpha = readFloat(prefs, @"HighlightAlpha", 0.5);
    gTintAlpha   = readFloat(prefs, @"TintAlpha", 0.3);
    gFPS         = MAX(1, MIN(120, readInt(prefs, @"FPS", 60)));
    id fontChoice = prefs[@"FontName"];
    gFontFileName = (fontChoice && ![fontChoice isKindOfClass:[NSNull class]] && [fontChoice length])
                    ? [[NSString stringWithFormat:@"%@", fontChoice] copy] : kTime2BuiltinFontFile;

    gContainer.hidden = NO;
    [gContainer.superview bringSubviewToFront:gContainer];

    relayoutViews();
    refreshTexts();
    dumpAndHideNative();

    writeLog([NSString stringWithFormat:
        @"[STYLE] 开关=%d 时钟=%d 隐藏原生=%d 字号=%.0f 时钟偏移=%.0f 字体=%@ FPS=%ld 模糊=%.0f 高光=%.2f 染色=%.2f",
        gPrefsEnabled, gClockEnabled, gHideStockTime, gClockSize,
        gClockOffsetY, gFontFileName, (long)gFPS, gBlurRadius, gHighlightAlpha, gTintAlpha]);
}

// ===================== 定时器（GCD，仅锁屏可见时运行；间隔受 FPS 上限约束） =====================
static void startTimerIfNeeded(void) {
    if (gTimer || !gLockVisible) return;
    gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    NSTimeInterval interval = 1.0 / (double)gFPS;
    if (interval < 0.1) interval = 0.1;
    uint64_t nsec = (uint64_t)(interval * NSEC_PER_SEC);
    dispatch_source_set_timer(gTimer, dispatch_time(DISPATCH_TIME_NOW, nsec), nsec, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(gTimer, ^{
        if (!gLockVisible) return;
        NSCalendar *cal = [NSCalendar currentCalendar];
        NSInteger minute = [cal component:NSCalendarUnitMinute fromDate:[NSDate date]];
        if (minute != gLastMinute) {
            gLastMinute = minute;
            refreshTexts();
            dumpAndHideNative();
        }
    });
    dispatch_resume(gTimer);
}

static void stopTimer(void) {
    if (gTimer) {
        dispatch_source_cancel(gTimer);
        gTimer = nil;
    }
}

// ===================== 锁屏状态 =====================
static void lockScreenDidAppear(NSString *source) {
    BOOL wasHidden = !gLockVisible;
    gLockVisible = YES;
    writeLog([NSString stringWithFormat:@"[APPEAR] source=%@%s", source, wasHidden ? " (was hidden)" : ""]);
    dispatch_async(dispatch_get_main_queue(), ^{
        applyStyles();
        dumpAndHideNative();
        refreshTexts();
        startTimerIfNeeded();
    });
}

static void lockScreenDidDisappear(NSString *source) {
    gLockVisible = NO;
    writeLog([NSString stringWithFormat:@"[DISAPPEAR] source=%@", source]);
    dispatch_async(dispatch_get_main_queue(), ^{
        stopTimer();
        gContainer.hidden = YES;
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
            gContainer.hidden = YES;
            restoreNative();
        }
    });
}

// ===================== hook：原生时间子视图隐藏 =====================
// 真机实证 iOS17：CSProminentTimeView 承载大字时间。只隐藏时间；
// CSProminentSubtitleDateView（原生日期）保留系统原样，本插件不干预。
// 不对整层大容器强制 hidden（父 hidden 会连带自定义容器子树不渲染）。
%hook CSProminentTimeView
- (void)setHidden:(BOOL)hidden {
    if (prefEnabled() && gHideStockTime && gClockEnabled) { %orig(YES); } else { %orig(hidden); }
}
- (void)layoutSubviews {
    %orig;
    if (prefEnabled() && gHideStockTime && gClockEnabled) [(UIView *)self setHidden:YES];
}
%end

// ===================== hook：锁屏控制器生命周期 =====================
%hook SBDashBoardViewController
- (void)viewDidAppear:(BOOL)animated  { %orig(animated); lockScreenDidAppear(@"hook:SBDashBoardViewController.viewDidAppear"); }
- (void)viewDidDisappear:(BOOL)animated { %orig(animated); lockScreenDidDisappear(@"hook:SBDashBoardViewController.viewDidDisappear"); }
- (void)viewDidLayoutSubviews { %orig; if (prefEnabled()) { relinkIfNeeded(); relayoutViews(); dumpAndHideNative(); } }
%end

%hook SBFLockScreenController
- (void)viewDidAppear:(BOOL)animated  { %orig(animated); lockScreenDidAppear(@"hook:SBFLockScreenController.viewDidAppear"); }
- (void)viewDidDisappear:(BOOL)animated { %orig(animated); lockScreenDidDisappear(@"hook:SBFLockScreenController.viewDidDisappear"); }
- (void)viewDidLayoutSubviews { %orig; if (prefEnabled()) { relinkIfNeeded(); relayoutViews(); dumpAndHideNative(); } }
%end

// 封面布局回调：轻量重挂与重排（不重读盘 plist），避免系统重建层级后一帧空隙
%hook CSCoverSheetView
- (void)layoutSubviews {
    %orig;
    if (prefEnabled()) { relinkIfNeeded(); relayoutViews(); dumpAndHideNative(); }
}
%end

%hook SBCoverSheetPositionView
- (void)layoutSubviews {
    %orig;
    if (prefEnabled()) { relinkIfNeeded(); relayoutViews(); dumpAndHideNative(); }
}
%end

%hook CSCoverSheetViewBase
- (void)layoutSubviews {
    %orig;
    if (prefEnabled()) { relinkIfNeeded(); relayoutViews(); dumpAndHideNative(); }
}
%end

// ===================== 加载入口 =====================
%ctor {
    writeLog(@"Time2 已加载（iOS17 nathanlr rootless，玻璃时钟 + 预设字体）");
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{ registerCustomFonts(); });
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                         NULL, &prefsChanged,
                                         (__bridge CFStringRef)kTime2PrefsChangedNotification,
                                         NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

        NSArray *appearNames = @[
            @"SBLockScreenViewDidAppearNotification",
            @"SBDashBoardViewPresentedNotification",
            @"SBFLockScreenPresentedNotification",
            @"SBLockScreenDidAppearNotification"
        ];
        NSArray *disappearNames = @[
            @"SBLockScreenViewDidDisappearNotification",
            @"SBDashBoardViewDismissedNotification",
            @"SBFLockScreenDismissedNotification",
            @"SBLockScreenDidDisappearNotification"
        ];
        for (NSString *n in appearNames)
            [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil
                                                                queue:[NSOperationQueue mainQueue]
                                                           usingBlock:^(NSNotification *note) { lockScreenDidAppear([NSString stringWithFormat:@"notify:%@", n]); }];
        for (NSString *n in disappearNames)
            [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil
                                                                queue:[NSOperationQueue mainQueue]
                                                           usingBlock:^(NSNotification *note) { lockScreenDidDisappear([NSString stringWithFormat:@"notify:%@", n]); }];

        // 启动兜底：SpringBoard 视图树就绪后多次尝试挂载
        for (NSNumber *d in @[@1.0, @2.5, @5.0, @9.0]) {
            NSString *src = [NSString stringWithFormat:@"boot-%.1fs", d.doubleValue];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ lockScreenDidAppear(src); });
        }
    }
}
