// SpeedMod.m — Lightweight floating Unity speed-up button (1x / 1.5x / 2x / 3x) for iOS Unity IL2CPP games
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>

typedef void *(*il2cpp_resolve_icall_fn)(const char *name);
typedef float (*unity_get_timescale_fn)(void);
typedef void (*unity_set_timescale_fn)(float scale);
typedef void (*unity_set_fps_fn)(int fps);
typedef void (*unity_set_vsync_fn)(int count);

static unity_get_timescale_fn g_get_ts = NULL;
static unity_set_timescale_fn g_set_ts = NULL;
static unity_set_fps_fn g_set_fps = NULL;
static unity_set_vsync_fn g_set_vsync = NULL;

static const float kSpeeds[] = { 1.0f, 1.5f, 2.0f, 3.0f };
static NSString *const kLabels[] = { @"1x", @"1.5x", @"2x", @"3x" };
static const int kSpeedCount = 4;

static int g_speed_idx = 0;
static UIButton *g_btn = nil;
static NSTimer *g_timer = nil;

static BOOL resolve_unity_icalls(void) {
    if (g_set_ts) return YES;
    il2cpp_resolve_icall_fn resolver = (il2cpp_resolve_icall_fn)dlsym(RTLD_DEFAULT, "il2cpp_resolve_icall");
    if (!resolver) return NO;
    g_get_ts = (unity_get_timescale_fn)resolver("UnityEngine.Time::get_timeScale");
    g_set_ts = (unity_set_timescale_fn)resolver("UnityEngine.Time::set_timeScale");
    g_set_fps = (unity_set_fps_fn)resolver("UnityEngine.Application::set_targetFrameRate");
    g_set_vsync = (unity_set_vsync_fn)resolver("UnityEngine.QualitySettings::set_vSyncCount");
    return g_set_ts != NULL;
}

static void apply_speed_now(BOOL forceNormal) {
    if (!resolve_unity_icalls()) return;
    float s = kSpeeds[g_speed_idx];
    if (s <= 1.01f) {
        if (forceNormal) {
            if (g_get_ts && g_get_ts() > 0.01f) g_set_ts(1.0f);
            else if (!g_get_ts) g_set_ts(1.0f);
            if (g_set_fps) g_set_fps(60);
        }
        return;
    }
    // Never unpause if the game explicitly paused timeScale to 0
    if (g_get_ts && g_get_ts() <= 0.01f) return;
    g_set_ts(s);
    if (g_set_vsync) g_set_vsync(0);
    if (g_set_fps) g_set_fps(s >= 2.0f ? 120 : 90);
}

static void style_button(void) {
    if (!g_btn) return;
    [g_btn setTitle:kLabels[g_speed_idx] forState:UIControlStateNormal];
    UIColor *bg, *border;
    switch (g_speed_idx) {
        case 0:
            bg = [UIColor colorWithRed:0.10 green:0.12 blue:0.16 alpha:0.62];
            border = [UIColor colorWithWhite:1.0 alpha:0.28];
            break;
        case 1:
            bg = [UIColor colorWithRed:0.08 green:0.35 blue:0.32 alpha:0.84];
            border = [UIColor colorWithRed:0.35 green:0.90 blue:0.80 alpha:0.70];
            break;
        case 2:
            bg = [UIColor colorWithRed:0.08 green:0.36 blue:0.18 alpha:0.86];
            border = [UIColor colorWithRed:0.35 green:0.92 blue:0.52 alpha:0.75];
            break;
        default:
            bg = [UIColor colorWithRed:0.48 green:0.24 blue:0.06 alpha:0.88];
            border = [UIColor colorWithRed:1.00 green:0.65 blue:0.25 alpha:0.80];
            break;
    }
    g_btn.backgroundColor = bg;
    g_btn.layer.borderColor = border.CGColor;
}

@interface SpeedModController : NSObject
+ (instancetype)shared;
- (void)onTap:(UIButton *)sender;
- (void)onLongPress:(UILongPressGestureRecognizer *)gr;
- (void)onPan:(UIPanGestureRecognizer *)gr;
- (void)onTick:(NSTimer *)timer;
@end

@implementation SpeedModController
+ (instancetype)shared {
    static SpeedModController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SpeedModController new]; });
    return inst;
}

- (void)onTap:(UIButton *)sender {
    (void)sender;
    g_speed_idx = (g_speed_idx + 1) % kSpeedCount;
    style_button();
    apply_speed_now(YES);
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
}

- (void)onLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    g_speed_idx = 0;
    style_button();
    apply_speed_now(YES);
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
}

- (void)onPan:(UIPanGestureRecognizer *)gr {
    UIView *v = gr.view;
    UIView *sup = v.superview;
    if (!sup) return;
    CGPoint delta = [gr translationInView:sup];
    [gr setTranslation:CGPointZero inView:sup];
    CGPoint c = CGPointMake(v.center.x + delta.x, v.center.y + delta.y);
    UIEdgeInsets ins = sup.safeAreaInsets;
    CGFloat hw = v.bounds.size.width * 0.5, hh = v.bounds.size.height * 0.5;
    c.x = MAX(ins.left + hw + 6, MIN(sup.bounds.size.width - ins.right - hw - 6, c.x));
    c.y = MAX(ins.top + hh + 6, MIN(sup.bounds.size.height - ins.bottom - hh - 6, c.y));
    v.center = c;
    if (gr.state == UIGestureRecognizerStateEnded) {
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud setDouble:c.x / MAX(sup.bounds.size.width, 1.0) forKey:@"SpeedModPosX"];
        [ud setDouble:c.y / MAX(sup.bounds.size.height, 1.0) forKey:@"SpeedModPosY"];
    }
}

- (void)onTick:(NSTimer *)timer {
    (void)timer;
    if (g_speed_idx > 0) apply_speed_now(NO);
    if (g_btn && g_btn.superview) [g_btn.superview bringSubviewToFront:g_btn];
}
@end

static UIWindow *find_key_window(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows) if (w.isKeyWindow) return w;
        if (ws.windows.firstObject) return ws.windows.firstObject;
    }
    return nil;
}

static void attach_overlay(int triesLeft) {
    UIWindow *win = find_key_window();
    if (!win) {
        if (triesLeft > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                attach_overlay(triesLeft - 1);
            });
        }
        return;
    }
    if (!g_btn) {
        g_btn = [UIButton buttonWithType:UIButtonTypeCustom];
        g_btn.frame = CGRectMake(0, 0, 54, 30);
        g_btn.layer.cornerRadius = 15;
        g_btn.layer.borderWidth = 1.0;
        g_btn.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightBold];
        [g_btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [g_btn addTarget:SpeedModController.shared action:@selector(onTap:) forControlEvents:UIControlEventTouchUpInside];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:SpeedModController.shared action:@selector(onPan:)];
        [g_btn addGestureRecognizer:pan];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:SpeedModController.shared action:@selector(onLongPress:)];
        lp.minimumPressDuration = 0.5;
        [g_btn addGestureRecognizer:lp];
        style_button();
    }
    if (g_btn.superview != win) {
        [win addSubview:g_btn];
        UIEdgeInsets ins = win.safeAreaInsets;
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        double rx = [ud doubleForKey:@"SpeedModPosX"], ry = [ud doubleForKey:@"SpeedModPosY"];
        if (rx > 0.01 && ry > 0.01) {
            g_btn.center = CGPointMake(rx * win.bounds.size.width, ry * win.bounds.size.height);
        } else {
            g_btn.center = CGPointMake(win.bounds.size.width - ins.right - 40, ins.top + 24);
        }
    }
    [win bringSubviewToFront:g_btn];
    if (!g_timer) {
        g_timer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:SpeedModController.shared selector:@selector(onTick:) userInfo:nil repeats:YES];
    }
}

__attribute__((constructor))
static void speedmod_init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        attach_overlay(15);
    });
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        (void)n;
        attach_overlay(5);
    }];
}
