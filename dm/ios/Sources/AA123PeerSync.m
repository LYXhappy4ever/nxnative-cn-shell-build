// AA123PeerSync.m — Zero-server Wi-Fi + Bluetooth direct save transfer (MultipeerConnectivity)
// with built-in exact bidirectional Switch (1,492,008 B, 0x1002) <-> iOS App Store (1,492,016 B, 0x1001) conversion.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MultipeerConnectivity/MultipeerConnectivity.h>
#include <stdint.h>
#include <string.h>
#import "AA123PeerSync.h"

static NSString *const kAA123Service = @"aa123sync";
static const NSUInteger kSwitchSaveLen = 1492008;
static const NSUInteger kMobileSaveLen = 1492016;

// Exact offsets verified against XcantloadX/PWAAT-Save-Editor:
//   save_ver:                        0..3
//   OptionWork:                   4808..4823 (16 bytes)
//     Switch: [bgm, se, skip, shake, vibe, window_type, language_type, window_mode(u8), pad(u8)]
//     Mobile: [bgm, se, skip, shake, vibe, flash_type,  window_type,   language_type]
//   reserve_work_.reserve[1..2]:  5212..5219
//   slot[i].game_reserve_work[0]: 20068 + i * 14860 (100 slots)
static NSData *convert_switch_to_mobile(NSData *swData) {
    if (swData.length != kSwitchSaveLen) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:kMobileSaveLen];
    uint8_t *dst = (uint8_t *)out.mutableBytes;
    const uint8_t *src = (const uint8_t *)swData.bytes;

    // Leading 4-byte save_version_ = 1
    uint32_t outerVer = 1;
    memcpy(dst, &outerVer, 4);

    // Core 1,492,008-byte body at dst + 4
    uint8_t *body = dst + 4;
    memcpy(body, src, kSwitchSaveLen);

    // SystemData.save_ver = 0x1001
    uint32_t sysVer = 0x1001;
    memcpy(body, &sysVer, 4);

    // OptionWork: shift window_type (4818) and language_type (4820) +2 bytes, set flash_type (4818) = 0
    uint16_t winType = 0, langType = 5;
    memcpy(&winType, src + 4818, 2);
    memcpy(&langType, src + 4820, 2);
    if (langType > 6) langType = 1; // mobile supports 0..6 (5 = Simplified Chinese)
    uint16_t flashType = 0;
    memcpy(body + 4818, &flashType, 2);
    memcpy(body + 4820, &winType, 2);
    memcpy(body + 4822, &langType, 2);

    // Clear Steam/0x1002 reserve[1] and reserve[2]
    memset(body + 5212, 0, 8);

    // Clear 0x1002 chapter-select flag reserve[0] on each of 100 slots
    for (int i = 0; i < 100; i++) {
        size_t off = 20068 + (size_t)i * 14860;
        if (off + 4 <= kSwitchSaveLen) memset(body + off, 0, 4);
    }

    // Trailing 4-byte ExpansionData.is_agree = 1
    uint32_t isAgree = 1;
    memcpy(dst + 4 + kSwitchSaveLen, &isAgree, 4);
    return out;
}

static NSData *convert_mobile_to_switch(NSData *mobData) {
    if (mobData.length != kMobileSaveLen) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:kSwitchSaveLen];
    uint8_t *body = (uint8_t *)out.mutableBytes;
    const uint8_t *src = (const uint8_t *)mobData.bytes + 4;

    memcpy(body, src, kSwitchSaveLen);

    // SystemData.save_ver = 0x1002 (Switch 1.1.0)
    uint32_t sysVer = 0x1002;
    memcpy(body, &sysVer, 4);

    // OptionWork: shift window_type (4820) -> 4818, language_type (4822) -> 4820, window_mode (4822..4823) = 0
    uint16_t winType = 0, langType = 5;
    memcpy(&winType, src + 4820, 2);
    memcpy(&langType, src + 4822, 2);
    uint16_t winMode = 0;
    memcpy(body + 4818, &winType, 2);
    memcpy(body + 4820, &langType, 2);
    memcpy(body + 4822, &winMode, 2);
    return out;
}

@interface AA123PeerManager : NSObject <MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate>
@property (nonatomic, strong) MCPeerID *myPeer;
@property (nonatomic, strong) MCSession *session;
@property (nonatomic, strong) MCNearbyServiceAdvertiser *advertiser;
@property (nonatomic, strong) MCNearbyServiceBrowser *browser;
@property (nonatomic, strong) NSData *payloadToSend;
@property (nonatomic, copy) NSString *savePath;
@property (nonatomic) BOOL localIsMobile;
@property (nonatomic) BOOL isSender;
@property (nonatomic) BOOL finished;
@property (nonatomic) aa123_peer_cb cb;
@property (nonatomic, strong) NSTimer *timeoutTimer;
+ (instancetype)shared;
- (void)stopAll;
- (void)startSend:(NSString *)path isMobile:(BOOL)isMobile cb:(aa123_peer_cb)cb;
- (void)startReceive:(NSString *)path isMobile:(BOOL)isMobile cb:(aa123_peer_cb)cb;
@end

@implementation AA123PeerManager
+ (instancetype)shared {
    static AA123PeerManager *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [AA123PeerManager new]; });
    return inst;
}

- (void)notify:(NSString *)msg kind:(int)kind {
    aa123_peer_cb cb = self.cb;
    if (!cb) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        cb(msg.UTF8String, kind);
    });
}

- (void)stopAll {
    [self.timeoutTimer invalidate];
    self.timeoutTimer = nil;
    [self.advertiser stopAdvertisingPeer];
    self.advertiser.delegate = nil;
    self.advertiser = nil;
    [self.browser stopBrowsingForPeers];
    self.browser.delegate = nil;
    self.browser = nil;
    [self.session disconnect];
    self.session.delegate = nil;
    self.session = nil;
    self.payloadToSend = nil;
}

- (void)setupSessionWithTimeout {
    [self stopAll];
    self.finished = NO;
    NSString *name = UIDevice.currentDevice.name ?: @"iOSDevice";
    if (name.length > 40) name = [name substringToIndex:40];
    self.myPeer = [[MCPeerID alloc] initWithDisplayName:name];
    self.session = [[MCSession alloc] initWithPeer:self.myPeer securityIdentity:nil encryptionPreference:MCEncryptionOptional];
    self.session.delegate = self;
    __weak typeof(self) weakSelf = self;
    self.timeoutTimer = [NSTimer scheduledTimerWithTimeInterval:60.0 repeats:NO block:^(NSTimer * _Nonnull t) {
        (void)t;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.finished) return;
        s.finished = YES;
        [s stopAll];
        [s notify:@"超时未连上另一台设备（请确认都在同一Wi-Fi或已开蓝牙）" kind:-1];
    }];
}

- (void)startSend:(NSString *)path isMobile:(BOOL)isMobile cb:(aa123_peer_cb)cb {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.cb = cb;
        self.savePath = path;
        self.localIsMobile = isMobile;
        self.isSender = YES;
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data || (data.length != kSwitchSaveLen && data.length != kMobileSaveLen)) {
            [self notify:@"未找到可发送的本地存档" kind:-1];
            return;
        }
        [self setupSessionWithTimeout];
        self.payloadToSend = data;
        NSDictionary *info = @{ @"role": @"sender", @"fmt": isMobile ? @"ios" : @"switch" };
        self.advertiser = [[MCNearbyServiceAdvertiser alloc] initWithPeer:self.myPeer discoveryInfo:info serviceType:kAA123Service];
        self.advertiser.delegate = self;
        [self.advertiser startAdvertisingPeer];
        [self notify:@"等待另一台设备点击「接收存档」…" kind:0];
    });
}

- (void)startReceive:(NSString *)path isMobile:(BOOL)isMobile cb:(aa123_peer_cb)cb {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.cb = cb;
        self.savePath = path;
        self.localIsMobile = isMobile;
        self.isSender = NO;
        [self setupSessionWithTimeout];
        self.browser = [[MCNearbyServiceBrowser alloc] initWithPeer:self.myPeer serviceType:kAA123Service];
        self.browser.delegate = self;
        [self.browser startBrowsingForPeers];
        [self notify:@"正在搜索附近发送存档的设备…" kind:0];
    });
}

// Advertiser (Sender) receives invitation from Browser (Receiver)
- (void)advertiser:(MCNearbyServiceAdvertiser *)advertiser didReceiveInvitationFromPeer:(MCPeerID *)peerID withContext:(NSData *)context invitationHandler:(void (^)(BOOL, MCSession * _Nullable))invitationHandler {
    (void)advertiser; (void)context;
    if (self.finished || !self.session) { invitationHandler(NO, nil); return; }
    [self notify:[NSString stringWithFormat:@"正在连接 %@…", peerID.displayName] kind:0];
    invitationHandler(YES, self.session);
}

- (void)advertiser:(MCNearbyServiceAdvertiser *)advertiser didNotStartAdvertisingPeer:(NSError *)error {
    (void)advertiser;
    if (self.finished) return;
    self.finished = YES;
    [self stopAll];
    [self notify:[NSString stringWithFormat:@"无法开启发送：%@", error.localizedDescription ?: @"权限不足"] kind:-1];
}

// Browser (Receiver) discovers Sender
- (void)browser:(MCNearbyServiceBrowser *)browser foundPeer:(MCPeerID *)peerID withDiscoveryInfo:(NSDictionary<NSString *,NSString *> *)info {
    if (self.finished || !self.session) return;
    if (![info[@"role"] isEqualToString:@"sender"]) return;
    [self notify:[NSString stringWithFormat:@"发现 %@，正在连接…", peerID.displayName] kind:0];
    [browser invitePeer:peerID toSession:self.session withContext:nil timeout:15.0];
}

- (void)browser:(MCNearbyServiceBrowser *)browser lostPeer:(MCPeerID *)peerID { (void)browser; (void)peerID; }

- (void)browser:(MCNearbyServiceBrowser *)browser didNotStartBrowsingForPeers:(NSError *)error {
    (void)browser;
    if (self.finished) return;
    self.finished = YES;
    [self stopAll];
    [self notify:[NSString stringWithFormat:@"无法搜索附近设备：%@", error.localizedDescription ?: @"权限不足"] kind:-1];
}

// Session delegate
- (void)session:(MCSession *)session peer:(MCPeerID *)peerID didChangeState:(MCSessionState)state {
    if (state == MCSessionStateConnected && self.isSender && self.payloadToSend && !self.finished) {
        [self notify:[NSString stringWithFormat:@"已连上 %@，正在发送存档…", peerID.displayName] kind:0];
        NSError *err = nil;
        BOOL ok = [session sendData:self.payloadToSend toPeers:@[peerID] withMode:MCSessionSendDataReliable error:&err];
        if (!ok) {
            self.finished = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ [self stopAll]; });
            [self notify:[NSString stringWithFormat:@"发送失败：%@", err.localizedDescription ?: @"连接断开"] kind:-1];
        }
    }
}

- (void)session:(MCSession *)session didReceiveData:(NSData *)data fromPeer:(MCPeerID *)peerID {
    if (self.finished) return;
    if (self.isSender) {
        // Expect "OK!!" ack from receiver
        if (data.length >= 2 && memcmp(data.bytes, "OK", 2) == 0) {
            self.finished = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ [self stopAll]; });
            [self notify:[NSString stringWithFormat:@"已发送给 %@ ✓", peerID.displayName] kind:1];
        }
        return;
    }
    // Receiver got save data
    NSData *toWrite = nil;
    if (self.localIsMobile) {
        if (data.length == kMobileSaveLen) toWrite = data;
        else if (data.length == kSwitchSaveLen) toWrite = convert_switch_to_mobile(data);
    } else {
        if (data.length == kSwitchSaveLen) toWrite = data;
        else if (data.length == kMobileSaveLen) toWrite = convert_mobile_to_switch(data);
    }
    if (!toWrite) {
        self.finished = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ [self stopAll]; });
        [self notify:[NSString stringWithFormat:@"收到的存档大小异常（%lu 字节）", (unsigned long)data.length] kind:-1];
        return;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [self.savePath stringByDeletingLastPathComponent];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    if ([fm fileExistsAtPath:self.savePath]) {
        NSString *bak = [self.savePath stringByAppendingString:@".bak"];
        [fm removeItemAtPath:bak error:nil];
        [fm copyItemAtPath:self.savePath toPath:bak error:nil];
    }
    NSError *we = nil;
    if (![toWrite writeToFile:self.savePath options:NSDataWritingAtomic error:&we]) {
        self.finished = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ [self stopAll]; });
        [self notify:[NSString stringWithFormat:@"写入存档失败：%@", we.localizedDescription ?: @"?"] kind:-1];
        return;
    }
    // Send ack back to sender
    NSData *ack = [NSData dataWithBytes:"OK!!\n" length:5];
    [session sendData:ack toPeers:@[peerID] withMode:MCSessionSendDataReliable error:nil];
    self.finished = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self stopAll];
    });
    [self notify:[NSString stringWithFormat:@"已接收 %@ 的存档 ✓ 重启游戏生效", peerID.displayName] kind:1];
}

- (void)session:(MCSession *)session didReceiveStream:(NSInputStream *)stream withName:(NSString *)streamName fromPeer:(MCPeerID *)peerID { (void)session; (void)stream; (void)streamName; (void)peerID; }
- (void)session:(MCSession *)session didStartReceivingResourceWithName:(NSString *)resourceName fromPeer:(MCPeerID *)peerID withProgress:(NSProgress *)progress { (void)session; (void)resourceName; (void)peerID; (void)progress; }
- (void)session:(MCSession *)session didFinishReceivingResourceWithName:(NSString *)resourceName fromPeer:(MCPeerID *)peerID atURL:(NSURL *)localURL withError:(NSError *)error { (void)session; (void)resourceName; (void)peerID; (void)localURL; (void)error; }
@end

void aa123_peer_send(const char *save_path, int local_is_mobile, aa123_peer_cb cb) {
    if (!save_path || !*save_path) return;
    [[AA123PeerManager shared] startSend:@(save_path) isMobile:local_is_mobile != 0 cb:cb];
}

void aa123_peer_receive(const char *save_path, int local_is_mobile, aa123_peer_cb cb) {
    if (!save_path || !*save_path) return;
    [[AA123PeerManager shared] startReceive:@(save_path) isMobile:local_is_mobile != 0 cb:cb];
}

void aa123_peer_cancel(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [AA123PeerManager shared].finished = YES;
        [[AA123PeerManager shared] stopAll];
    });
}

// Weak hook into nxnative's front_save_sync_toast (defined in front_ios.m on iPad; no-op in SpeedMod.dylib)
__attribute__((weak)) void front_save_sync_toast(const char *msg, int kind);

static void dm_peer_toast_cb(const char *msg, int kind) {
    if (front_save_sync_toast) front_save_sync_toast(msg, kind);
}

static NSString *dm_switch_save_path(void) {
    const char *env = getenv("DM_SAVE");
    if (env && *env) return [@(env) stringByAppendingPathComponent:@"systemdata"];
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [doc stringByAppendingPathComponent:@"save/systemdata"];
}

void dm_peer_sync_send(void) {
    aa123_peer_send(dm_switch_save_path().fileSystemRepresentation, 0, dm_peer_toast_cb);
}

void dm_peer_sync_receive(void) {
    aa123_peer_receive(dm_switch_save_path().fileSystemRepresentation, 0, dm_peer_toast_cb);
}

void dm_peer_sync_cancel(void) {
    aa123_peer_cancel();
    if (front_save_sync_toast) front_save_sync_toast("已取消存档传输", 0);
}
