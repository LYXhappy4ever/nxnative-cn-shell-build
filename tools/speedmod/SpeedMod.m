// SpeedMod.m — Auto-hiding top-right black-bar gear menu for Ace Attorney Trilogy iOS:
//   - Auto-fades to invisible after 3s (tap top-right black bar to open)
//   - Speed presets: 1x / 1.5x / 2x / 3x (Unity Time.timeScale + 120Hz targetFrameRate)
//   - Live render resolution readout + Native 3x Retina scale boost
//   - Zero-server Wi-Fi / Bluetooth direct save transfer with iPad Switch version (AA123PeerSync)
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#import "AA123PeerSync.h"

typedef void *(*il2cpp_resolve_icall_fn)(const char *name);
typedef float (*unity_get_timescale_fn)(void);
typedef void (*unity_set_timescale_fn)(float scale);
typedef void (*unity_set_fps_fn)(int fps);
typedef void (*unity_set_vsync_fn)(int count);
typedef int (*unity_get_int_fn)(void);

static unity_get_timescale_fn g_get_ts = NULL;
static unity_set_timescale_fn g_set_ts = NULL;
static unity_set_fps_fn g_set_fps = NULL;
static unity_set_vsync_fn g_set_vsync = NULL;
static unity_get_int_fn g_get_w = NULL;
static unity_get_int_fn g_get_h = NULL;

static const float kSpeeds[] = { 1.0f, 1.5f, 2.0f, 3.0f };
static NSString *const kLabels[] = { @"1x", @"1.5x", @"2x", @"3x" };
static const int kSpeedCount = 4;

static int g_speed_idx = 0;
static BOOL g_hd_boost = YES;
static UIButton *g_gear = nil;
static UIView *g_backdrop = nil;
static UIView *g_panel = nil;
static UILabel *g_res_lb = nil;
static UILabel *g_sync_lb = nil;
static UIButton *g_speed_btns[4];
static UIButton *g_hd_btn = nil;
static NSTimer *g_tick_timer = nil;
static uint64_t g_hide_seq = 0;
static uint64_t g_panel_auto_seq = 0;
static BOOL g_sync_busy = NO;

static BOOL resolve_unity_icalls(void) {
    if (g_set_ts) return YES;
    il2cpp_resolve_icall_fn resolver = (il2cpp_resolve_icall_fn)dlsym(RTLD_DEFAULT, "il2cpp_resolve_icall");
    if (!resolver) return NO;
    g_get_ts = (unity_get_timescale_fn)resolver("UnityEngine.Time::get_timeScale");
    g_set_ts = (unity_set_timescale_fn)resolver("UnityEngine.Time::set_timeScale");
    g_set_fps = (unity_set_fps_fn)resolver("UnityEngine.Application::set_targetFrameRate");
    g_set_vsync = (unity_set_vsync_fn)resolver("UnityEngine.QualitySettings::set_vSyncCount");
    g_get_w = (unity_get_int_fn)resolver("UnityEngine.Screen::get_width");
    g_get_h = (unity_get_int_fn)resolver("UnityEngine.Screen::get_height");
    return g_set_ts != NULL;
}

static void apply_speed_now(BOOL forceNormal) {
    if (!resolve_unity_icalls()) return;
    float s = kSpeeds[g_speed_idx];
    if (s <= 1.01f) {
        if (forceNormal) {
            if (!g_get_ts || g_get_ts() > 0.01f) g_set_ts(1.0f);
            if (g_set_fps) g_set_fps(60);
        }
        return;
    }
    if (g_get_ts && g_get_ts() <= 0.01f) return;
    g_set_ts(s);
    if (g_set_vsync) g_set_vsync(0);
    if (g_set_fps) g_set_fps(s >= 2.0f ? 120 : 90);
}

static void boost_metal_scale_in_view(UIView *v, CGFloat targetScale) {
    if (!v) return;
    if ([v.layer isKindOfClass:CAMetalLayer.class]) {
        CAMetalLayer *ml = (CAMetalLayer *)v.layer;
        if (ml.contentsScale < targetScale - 0.05) {
            v.contentScaleFactor = targetScale;
            ml.contentsScale = targetScale;
            ml.drawableSize = CGSizeMake(v.bounds.size.width * targetScale, v.bounds.size.height * targetScale);
        }
    }
    for (UIView *sub in v.subviews) boost_metal_scale_in_view(sub, targetScale);
}

static UIWindow *find_key_window(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows) if (w.isKeyWindow) return w;
        if (ws.windows.firstObject) return ws.windows.firstObject;
    }
    return nil;
}

static NSString *ios_save_path(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [doc stringByAppendingPathComponent:@"savedata/systemdata"];
}

static void schedule_gear_fade(double delay) {
    uint64_t seq = ++g_hide_seq;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (g_hide_seq != seq || !g_gear) return;
        if (g_panel && !g_panel.hidden) return;
        [UIView animateWithDuration:0.35 animations:^{
            // Virtually invisible in the top-right black bar, still tappable!
            g_gear.alpha = 0.02;
        }];
    });
}

static void update_panel_ui(void) {
    for (int i = 0; i < kSpeedCount; i++) {
        UIButton *b = g_speed_btns[i];
        if (!b) continue;
        BOOL sel = (i == g_speed_idx);
        b.backgroundColor = sel ? [UIColor colorWithRed:0.16 green:0.56 blue:0.32 alpha:0.95]
                                : [UIColor colorWithWhite:1.0 alpha:0.12];
        b.layer.borderColor = (sel ? [UIColor colorWithRed:0.42 green:0.95 blue:0.60 alpha:0.9]
                                   : [UIColor colorWithWhite:1.0 alpha:0.18]).CGColor;
    }
    if (g_hd_btn) {
        [g_hd_btn setTitle:g_hd_boost ? @"原生高清：已开启 ✓" : @"原生高清：已关闭" forState:UIControlStateNormal];
        g_hd_btn.backgroundColor = g_hd_boost ? [UIColor colorWithRed:0.14 green:0.36 blue:0.62 alpha:0.9]
                                              : [UIColor colorWithWhite:1.0 alpha:0.12];
    }
    if (g_res_lb) {
        int w = g_get_w ? g_get_w() : 0;
        int h = g_get_h ? g_get_h() : 0;
        CGFloat ns = UIScreen.mainScreen.nativeScale;
        g_res_lb.text = (w > 0 && h > 0)
            ? [NSString stringWithFormat:@"当前渲染 %d×%d (%.0fx)", w, h, ns]
            : [NSString stringWithFormat:@"屏幕倍率 %.0fx", ns];
    }
    if (g_gear) {
        NSString *t = g_speed_idx > 0 ? kLabels[g_speed_idx] : @"⚙";
        [g_gear setTitle:t forState:UIControlStateNormal];
    }
}

static void close_panel(void) {
    if (!g_panel || g_panel.hidden) return;
    [UIView animateWithDuration:0.2 animations:^{
        g_panel.alpha = 0;
        g_backdrop.alpha = 0;
    } completion:^(BOOL finished) {
        (void)finished;
        g_panel.hidden = YES;
        g_backdrop.hidden = YES;
        schedule_gear_fade(2.0);
    }];
}

static void schedule_panel_autoclose(double delay) {
    uint64_t seq = ++g_panel_auto_seq;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (g_panel_auto_seq != seq || g_sync_busy) return;
        close_panel();
    });
}

static void peer_status_cb(const char *msg, int kind) {
    NSString *s = msg ? @(msg) : @"";
    if (kind != 0) g_sync_busy = NO;
    if (g_sync_lb) {
        g_sync_lb.text = s;
        g_sync_lb.textColor = kind > 0 ? [UIColor colorWithRed:0.45 green:0.95 blue:0.60 alpha:1.0]
                            : kind < 0 ? [UIColor colorWithRed:1.00 green:0.52 blue:0.45 alpha:1.0]
                                       : [UIColor colorWithRed:0.70 green:0.88 blue:1.00 alpha:1.0];
    }
}

@interface SpeedModUI : NSObject
+ (instancetype)shared;
- (void)onGearTap:(id)sender;
- (void)onBackdropTap:(id)sender;
- (void)onSpeedTap:(UIButton *)sender;
- (void)onHDTap:(id)sender;
- (void)onSendTap:(id)sender;
- (void)onRecvTap:(id)sender;
- (void)onTick:(NSTimer *)timer;
@end

@implementation SpeedModUI
+ (instancetype)shared {
    static SpeedModUI *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SpeedModUI new]; });
    return inst;
}

- (void)onGearTap:(id)sender {
    (void)sender;
    resolve_unity_icalls();
    if (g_panel && !g_panel.hidden) { close_panel(); return; }
    UIWindow *win = find_key_window();
    if (!win || !g_panel) return;
    g_hide_seq++;
    g_gear.alpha = 0.85;
    update_panel_ui();
    g_backdrop.frame = win.bounds;
    CGFloat pw = 290, ph = 226;
    g_panel.frame = CGRectMake(floor((win.bounds.size.width - pw) * 0.5),
                               floor((win.bounds.size.height - ph) * 0.5), pw, ph);
    g_backdrop.hidden = NO;
    g_panel.hidden = NO;
    g_backdrop.alpha = 0;
    g_panel.alpha = 0;
    [win bringSubviewToFront:g_backdrop];
    [win bringSubviewToFront:g_panel];
    [win bringSubviewToFront:g_gear];
    [UIView animateWithDuration:0.2 animations:^{
        g_backdrop.alpha = 1.0;
        g_panel.alpha = 1.0;
    }];
    if (!g_sync_busy) schedule_panel_autoclose(8.0);
}

- (void)onBackdropTap:(id)sender {
    (void)sender;
    if (g_sync_busy) { aa123_peer_cancel(); g_sync_busy = NO; }
    close_panel();
}

- (void)onSpeedTap:(UIButton *)sender {
    g_speed_idx = (int)sender.tag;
    apply_speed_now(YES);
    update_panel_ui();
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    if (!g_sync_busy) schedule_panel_autoclose(2.2);
}

- (void)onHDTap:(id)sender {
    (void)sender;
    g_hd_boost = !g_hd_boost;
    if (g_hd_boost) {
        UIWindow *win = find_key_window();
        if (win) boost_metal_scale_in_view(win, UIScreen.mainScreen.nativeScale);
    }
    update_panel_ui();
    if (!g_sync_busy) schedule_panel_autoclose(3.0);
}

- (void)onSendTap:(id)sender {
    (void)sender;
    g_sync_busy = YES;
    g_panel_auto_seq++;
    aa123_peer_send(ios_save_path().fileSystemRepresentation, 1, peer_status_cb);
}

- (void)onRecvTap:(id)sender {
    (void)sender;
    g_sync_busy = YES;
    g_panel_auto_seq++;
    aa123_peer_receive(ios_save_path().fileSystemRepresentation, 1, peer_status_cb);
}

- (void)onTick:(NSTimer *)timer {
    (void)timer;
    if (g_speed_idx > 0) apply_speed_now(NO);
    if (g_hd_boost) {
        UIWindow *win = find_key_window();
        if (win) boost_metal_scale_in_view(win, UIScreen.mainScreen.nativeScale);
    }
    if (g_gear && g_gear.superview) {
        CGSize sz = g_gear.superview.bounds.size;
        g_gear.center = CGPointMake(sz.width - 24, 24);
        [g_gear.superview bringSubviewToFront:g_gear];
    }
}
@end

static void build_panel_if_needed(UIWindow *win) {
    if (g_panel) return;
    g_backdrop = [[UIView alloc] initWithFrame:win.bounds];
    g_backdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    g_backdrop.hidden = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:SpeedModUI.shared action:@selector(onBackdropTap:)];
    [g_backdrop addGestureRecognizer:tap];
    [win addSubview:g_backdrop];

    g_panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 290, 226)];
    g_panel.backgroundColor = [UIColor colorWithRed:0.10 green:0.12 blue:0.17 alpha:0.94];
    g_panel.layer.cornerRadius = 16;
    g_panel.layer.borderWidth = 1.0;
    g_panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    g_panel.hidden = YES;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 10, 140, 22)];
    title.text = @"⚙ 逆转工具箱";
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    title.textColor = UIColor.whiteColor;
    [g_panel addSubview:title];

    g_res_lb = [[UILabel alloc] initWithFrame:CGRectMake(136, 12, 140, 18)];
    g_res_lb.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    g_res_lb.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    g_res_lb.textAlignment = NSTextAlignmentRight;
    [g_panel addSubview:g_res_lb];

    // Speed buttons row
    CGFloat bx = 14, bw = 60, gap = 7;
    for (int i = 0; i < kSpeedCount; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(bx + i * (bw + gap), 42, bw, 34);
        b.tag = i;
        b.layer.cornerRadius = 9;
        b.layer.borderWidth = 1.0;
        b.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightBold];
        [b setTitle:kLabels[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [b addTarget:SpeedModUI.shared action:@selector(onSpeedTap:) forControlEvents:UIControlEventTouchUpInside];
        g_speed_btns[i] = b;
        [g_panel addSubview:b];
    }

    // HD scale boost row
    g_hd_btn = [UIButton buttonWithType:UIButtonTypeCustom];
    g_hd_btn.frame = CGRectMake(14, 86, 262, 32);
    g_hd_btn.layer.cornerRadius = 9;
    g_hd_btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [g_hd_btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [g_hd_btn addTarget:SpeedModUI.shared action:@selector(onHDTap:) forControlEvents:UIControlEventTouchUpInside];
    [g_panel addSubview:g_hd_btn];

    // Divider label
    UILabel *slb = [[UILabel alloc] initWithFrame:CGRectMake(14, 126, 262, 16)];
    slb.text = @"局域网 / 蓝牙直传存档（互通 iPad）";
    slb.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
    slb.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    [g_panel addSubview:slb];

    UIButton *sendBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    sendBtn.frame = CGRectMake(14, 146, 126, 36);
    sendBtn.layer.cornerRadius = 9;
    sendBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.42 blue:0.75 alpha:0.92];
    sendBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [sendBtn setTitle:@"📤 发送存档" forState:UIControlStateNormal];
    [sendBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [sendBtn addTarget:SpeedModUI.shared action:@selector(onSendTap:) forControlEvents:UIControlEventTouchUpInside];
    [g_panel addSubview:sendBtn];

    UIButton *recvBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    recvBtn.frame = CGRectMake(150, 146, 126, 36);
    recvBtn.layer.cornerRadius = 9;
    recvBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.52 blue:0.36 alpha:0.92];
    recvBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [recvBtn setTitle:@"📥 接收存档" forState:UIControlStateNormal];
    [recvBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [recvBtn addTarget:SpeedModUI.shared action:@selector(onRecvTap:) forControlEvents:UIControlEventTouchUpInside];
    [g_panel addSubview:recvBtn];

    g_sync_lb = [[UILabel alloc] initWithFrame:CGRectMake(14, 188, 262, 30)];
    g_sync_lb.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
    g_sync_lb.textColor = [UIColor colorWithWhite:1.0 alpha:0.60];
    g_sync_lb.textAlignment = NSTextAlignmentCenter;
    g_sync_lb.numberOfLines = 2;
    g_sync_lb.text = @"点右上角黑边随时呼出，调完自动隐藏";
    [g_panel addSubview:g_sync_lb];

    [win addSubview:g_panel];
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
    build_panel_if_needed(win);
    if (!g_gear) {
        g_gear = [UIButton buttonWithType:UIButtonTypeCustom];
        // Generous 44x44 tap target tucked in top-right black bar
        g_gear.frame = CGRectMake(0, 0, 44, 44);
        g_gear.layer.cornerRadius = 22;
        g_gear.backgroundColor = [UIColor colorWithRed:0.10 green:0.12 blue:0.16 alpha:0.55];
        g_gear.layer.borderWidth = 1.0;
        g_gear.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
        g_gear.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightBold];
        [g_gear setTitle:@"⚙" forState:UIControlStateNormal];
        [g_gear setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [g_gear addTarget:SpeedModUI.shared action:@selector(onGearTap:) forControlEvents:UIControlEventTouchUpInside];
    }
    if (g_gear.superview != win) {
        [win addSubview:g_gear];
        g_gear.center = CGPointMake(win.bounds.size.width - 24, 24);
    }
    [win bringSubviewToFront:g_gear];
    schedule_gear_fade(3.0);
    if (!g_tick_timer) {
        g_tick_timer = [NSTimer scheduledTimerWithTimeInterval:0.35 target:SpeedModUI.shared selector:@selector(onTick:) userInfo:nil repeats:YES];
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
