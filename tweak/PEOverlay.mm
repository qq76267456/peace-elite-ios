// PEOverlay.mm - 覆盖窗口与采样线程实现。
#import "PEOverlay.h"
#import "PECompat.h"
#import "PERender.h"
#import "PEAim.h"
#import "PEMenu.h"
#import "PEEngine.h"
#import "PEHID.h"
#import "PEOffsets.h"

#include <mutex>
#include <mach/mach.h>

namespace {
constexpr int kBufferCount = 3;
// 62Hz 采样：ESP 在 60fps 游戏里已经足够跟手，
// 把每秒 mach_vm_read 次数与主线程同步次数砍一半，峰值内存与卡顿一起降。
constexpr int kSampleIntervalMs = 33;

// 物理占用（含 GPU 映射页）：jetsam 看的就是这个值，
// 8 秒后退的场合必须每秒记一次才知道是不是被内存带走。
double PEResidentMB(void)
{
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS)
        return 0;
    return (double)info.phys_footprint / (1024.0 * 1024.0);
}
}

@interface PEEspView : UIView
@property (nonatomic, weak) PEConfig *config;
@property (nonatomic, weak) PEAimController *aim;
@end

@implementation PEEspView
- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.clearsContextBeforeDrawing = YES;
    }
    return self;
}

- (void)drawRect:(CGRect)rect
{
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    const PEFrame *frame = PEOverlay.shared.currentFrame;
    if (!frame) return;
    PERenderFrame(ctx, self.bounds.size, self, frame, self.config, self.aim);
}
@end

#pragma mark - 根视图：菜单隐藏时让触摸穿透到游戏

@interface PEOverlayRootView : UIView
@property (nonatomic, weak) UIView *menuView;
@property (nonatomic, weak) UIView *ballView;
@property (nonatomic) BOOL menuVisible;
@end

@implementation PEOverlayRootView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    // 悬浮球永远优先命中：菜单展开时点它也能立刻收起。
    // 旧实现把"菜单可见时菜单区域外一律穿透"写在最前面，悬浮球就被游戏吃掉了。
    if (self.ballView && !self.ballView.hidden) {
        const CGPoint ballPoint = [self.ballView convertPoint:point fromView:self];
        if (CGRectContainsPoint(self.ballView.bounds, ballPoint)) return self.ballView;
    }
    if (self.menuVisible && self.menuView && !self.menuView.hidden) {
        // 菜单带 scale transform，frame 是包围盒（比可见卡片大一圈），
        // 用 frame 判命中会把卡片外的透明区域也截住，公告的 X 就点不到。
        // 改成 pointInside（认 transform）+ 递归 hitTest（透明处返回 nil 继续穿透）。
        const CGPoint menuPoint = [self.menuView convertPoint:point fromView:self];
        if ([self.menuView pointInside:menuPoint withEvent:event])
            return [self.menuView hitTest:menuPoint withEvent:event];
        return nil;
    }
    return nil;   // 触摸穿透
}

@end

@implementation PEOverlay {
    UIWindow *_window;
    PEOverlayRootView *_root;
    PEEspView *_espView;
    UIButton *_ball;
    PEMenuController *_menu;
    CADisplayLink *_link;
    dispatch_source_t _sampleSource;
    dispatch_queue_t _sampleQueue;
    std::mutex _bufferMutex;
    PEFrame *_buffers[kBufferCount];
    int _publishedIndex;
    bool _busy[kBufferCount];
    BOOL _installed;
    uint64_t _lastMenuUpdateMs;
}

@synthesize menuVisible = _menuVisible;
@synthesize installed = _installed;

+ (instancetype)shared
{
    static PEOverlay *overlay = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ overlay = [PEOverlay new]; });
    return overlay;
}

- (instancetype)init
{
    if ((self = [super init])) {
        for (int i = 0; i < kBufferCount; ++i) {
            _buffers[i] = new PEFrame{};
            _busy[i] = false;
        }
        _publishedIndex = -1;
    }
    return self;
}

- (UIWindow *)hostWindow
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow) return window;
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

- (void)install
{
    if (_installed) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self install]; });
        return;
    }
    UIWindow *host = [self hostWindow];
    if (!host) {
        PELog("[覆盖层] 主窗口尚未就绪，稍后重试");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [self install];
        });
        return;
    }

    PEConfig *config = [PEConfig shared];
    [config load];
    PEOffsetsLoad();
    PEItemTableLoad();

    _window = [[UIWindow alloc] initWithFrame:host.bounds];
    _window.windowLevel = UIWindowLevelAlert + 1;
    _window.backgroundColor = UIColor.clearColor;
    _window.opaque = NO;
    _window.hidden = NO;
    if (@available(iOS 13.0, *)) _window.windowScene = host.windowScene;

    _root = [[PEOverlayRootView alloc] initWithFrame:_window.bounds];
    _root.backgroundColor = UIColor.clearColor;
    _root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _window.rootViewController = [UIViewController new];
    // 直接把 _root 顶上 rootViewController 的 view 位置。
    // 中间若再多一层全屏透明容器，标准 UIView.hitTest 在子视图全返回 nil 时
    // 会返回"容器自己"，穿透就此断掉，游戏侧按钮（公告的 X）收不到触摸。
    _window.rootViewController.view = _root;

    CGRect screenBounds = _window.bounds;
    _espView = [[PEEspView alloc] initWithFrame:screenBounds];
    _espView.config = config;
    _espView.aim = [PEAimController shared];
    // 1x 位图：全屏 ESP 只画线框，1x 就够，位图内存直接降到 1/9。
    // 3x 全屏后备存储在 120fps 下每秒要吃几十 MB，正是 jetsam 的入口。
    _espView.contentScaleFactor = 1.0;
    _espView.layer.drawsAsynchronously = NO;
    _espView.layer.shouldRasterize = NO;
    [_root addSubview:_espView];

    _menu = [[PEMenuController alloc] initWithConfig:config];
    // 灵动岛/刘海机型（iPhone 14 Pro Max 等）顶部避开安全区，底部让出 Home 手势条。
    const UIEdgeInsets insets = _window.safeAreaInsets;
    const CGFloat topInset = MAX(insets.top, 8.f) + 4.f;
    const CGFloat bottomInset = MAX(insets.bottom, 8.f) + 4.f;
    const CGFloat menuWidth = MIN(560.f, screenBounds.size.width * .56f);
    _menu.view.frame = CGRectMake(screenBounds.size.width - menuWidth - 10.f, topInset,
                                  menuWidth, screenBounds.size.height - topInset - bottomInset);
    _menu.view.layer.cornerRadius = 16.f;
    _menu.view.layer.masksToBounds = YES;
    _menu.view.layer.borderWidth = .8f;
    _menu.view.layer.borderColor = [UIColor colorWithWhite:1 alpha:.55].CGColor;
    // 界面缩放锚在右上角，透明度直接作用在整块菜单上。
    const CGFloat interfaceScale = MIN(MAX(config.interfaceScale, .6f), 1.8f);
    _menu.view.layer.anchorPoint = CGPointMake(1, 0);
    _menu.view.layer.position = CGPointMake(CGRectGetMaxX(_menu.view.frame), CGRectGetMinY(_menu.view.frame));
    _menu.view.transform = CGAffineTransformMakeScale(interfaceScale, interfaceScale);
    _menu.view.alpha = MIN(MAX(config.interfaceOpacity, .4f), 1.f);
    _menu.view.hidden = !config.showMenu;
    _root.menuView = _menu.view;
    _root.menuVisible = config.showMenu;
    _menuVisible = config.showMenu;
    [_root addSubview:_menu.view];
    [_window.rootViewController addChildViewController:_menu];

    // 悬浮球：拖动会同步到配置，点一下即呼出/收起菜单。
    _ball = [UIButton buttonWithType:UIButtonTypeCustom];
    const CGFloat ballSize = MAX(28.f, config.aimBallSize * .32f);
    _ball.frame = CGRectMake(config.aimBallX * screenBounds.size.width - ballSize * .5f,
                             config.aimBallY * screenBounds.size.height - ballSize * .5f,
                             ballSize, ballSize);
    // 悬浮球同样钳在安全区内，免得贴到灵动岛或手势条上点不到。
    CGRect ballFrame = _ball.frame;
    ballFrame.origin.y = MAX(CGRectGetMinY(ballFrame), topInset);
    ballFrame.origin.x = MIN(MAX(CGRectGetMinX(ballFrame), 4.f),
                             screenBounds.size.width - CGRectGetWidth(ballFrame) - 4.f);
    _ball.frame = ballFrame;
    _ball.backgroundColor = [UIColor colorWithWhite:1 alpha:.28];
    _ball.layer.cornerRadius = ballSize * .5f;
    _ball.layer.borderWidth = 1;
    _ball.layer.borderColor = [UIColor colorWithWhite:1 alpha:.7].CGColor;
    _ball.titleLabel.font = [UIFont boldSystemFontOfSize:10];
    [_ball setTitle:@"AI" forState:UIControlStateNormal];
    [_ball setTitleColor:[UIColor colorWithWhite:.15 alpha:.9] forState:UIControlStateNormal];
    [_ball addTarget:self action:@selector(ballTapped) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(ballPanned:)];
    [_ball addGestureRecognizer:pan];
    _root.ballView = _ball;
    [_root addSubview:_ball];

    // menuToggleMode 0：三指轻点 + 悬浮球；1：只用悬浮球。
    if (config.menuToggleMode == 0) {
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(handleTripleTap)];
        tap.numberOfTouchesRequired = 3;
        tap.cancelsTouchesInView = NO;
        [_root addGestureRecognizer:tap];
    }

    // 只把窗口挂上来，不抢 key：让游戏窗口一直握着键盘焦点，
    // 避免覆盖层一挂就让 Metal 层重排尺寸／丢焦点。
    _window.hidden = NO;
    if (host && !host.isKeyWindow) [host makeKeyAndVisible];

    _installed = YES;
    PELog("[覆盖层] 已安装：窗口 %.0fx%.0f 菜单宽度 %.0f", screenBounds.size.width,
          screenBounds.size.height, menuWidth);
    PELog("[引擎] %s", PEEngineDiagnostics());
    PELog("[触摸] %s", PEHIDDiagnostics());
    PELogPhase("层1 UI 完成");
    PELog("[内存] 层1 %.1f MB", PEResidentMB());
    [self scheduleStagedStartup];
}

// 把采样、重绘、防录屏拆到三个时间点分段拉起：
// 每一层单独留阶段行和内存读数，崩在哪一层就不再靠猜。
- (void)scheduleStagedStartup
{
    __weak PEOverlay *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        PEOverlay *strong = weakSelf;
        if (!strong || !strong->_installed) return;
        PELogPhase("层2 采样线程启动");
        PELog("[内存] 层2 %.1f MB", PEResidentMB());
        [strong startSampling];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3000 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        PEOverlay *strong = weakSelf;
        if (!strong || !strong->_installed) return;
        PELogPhase("层3 显示链启动");
        PELog("[内存] 层3 %.1f MB", PEResidentMB());
        [strong startDisplayLink];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4500 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        PEOverlay *strong = weakSelf;
        if (!strong || !strong->_installed) return;
        PELogPhase("层4 防录屏");
        if ([PEConfig shared].preventCapture) [strong applyCapturePrevention];
        PELog("[内存] 层4 %.1f MB", PEResidentMB());
        PELogPhase("层4 完成，全部功能在线");
    });
}

- (void)startSampling
{
    if (_sampleSource) return;
    _sampleQueue = dispatch_queue_create("com.gtq.peaceelite.sample", DISPATCH_QUEUE_SERIAL);
    _sampleSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _sampleQueue);
    dispatch_source_set_timer(_sampleSource,
                              dispatch_time(DISPATCH_TIME_NOW, 0),
                              (uint64_t)kSampleIntervalMs * NSEC_PER_MSEC,
                              (uint64_t)kSampleIntervalMs * NSEC_PER_MSEC / 4);
    dispatch_source_set_event_handler(_sampleSource, ^{ [self sampleOnce]; });
    dispatch_resume(_sampleSource);
    PELog("[采样] 已启动 %d ms 周期", kSampleIntervalMs);
}

- (void)startDisplayLink
{
    if (_link) return;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    if (@available(iOS 15.0, *)) {
        _link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 90);
    }
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    PELog("[渲染] 显示链已挂载");
}

- (void)applyCapturePrevention
{
    // iOS 侧没有 FLAG_SECURE：把覆盖层挂进 secureTextEntry 的文本框视图树，
    // 录制/截图管线会跳过该子树，效果等价于安卓的防录屏。
    @try {
        UITextField *secure = [[UITextField alloc] initWithFrame:_root.bounds];
        secure.secureTextEntry = YES;
        secure.userInteractionEnabled = NO;
        secure.backgroundColor = UIColor.clearColor;
        [_root insertSubview:secure atIndex:0];
        UIView *canvas = secure.subviews.firstObject;
        if (canvas) [canvas addSubview:_espView];
        PELog("[覆盖层] 防录屏已应用");
    } @catch (NSException *exception) {
        PELog("[覆盖层] 防录屏应用失败: %s", exception.reason.UTF8String);
    }
}

- (void)uninstall
{
    [_link invalidate];
    _link = nil;
    if (_sampleSource) {
        dispatch_source_cancel(_sampleSource);
        _sampleSource = nil;
    }
    [[PEAimController shared] releaseAll];
    PEHIDReleaseAll();
    _window.hidden = YES;
    _window = nil;
    _installed = NO;
}

- (void)sampleOnce
{
    @autoreleasepool {
        PEConfig *config = [PEConfig shared];
        // 未连上引擎时退避重连：旧实现 30Hz 空转会让每个 tick 都走一遍
        // 偏移加载 + mach_vm_read 链路，日志里那段 +131 MB 就是它。
        static uint64_t reconnectAtMs = 0;
        static uint64_t reconnectBackoffMs = 1000;
        static uint64_t idleTicks = 0;
        if (!PEIsAttached()) {
            const uint64_t nowMs = PEMonotonicMs();
            if (nowMs >= reconnectAtMs) {
                PEAttach();
                reconnectAtMs = nowMs + reconnectBackoffMs;
                reconnectBackoffMs = std::min<uint64_t>(reconnectBackoffMs * 2ull, 8000ull);
                PELog("[引擎] 重连尝试（下次退避 %llu ms）", (unsigned long long)reconnectBackoffMs);
            }
            if ((++idleTicks % 300) == 0)
                PELog("[引擎] 等待连接中（第 %llu 轮）内存=%.1f MB",
                      (unsigned long long)idleTicks, PEResidentMB());
            return;
        }
        reconnectBackoffMs = 1000;
        reconnectAtMs = 0;
        int index = -1;
        {
            std::lock_guard<std::mutex> lock(_bufferMutex);
            for (int i = 0; i < kBufferCount; ++i) {
                if (!_busy[i] && i != _publishedIndex) { index = i; break; }
            }
        }
        if (index < 0) return;
        PEFrame *frame = _buffers[index];
        const bool wantBones = config.enableESP && (config.showSkeleton || config.showChams);
        // 分段测内存：采样段与瞄准段谁在吃内存，心跳里直接看出来。
        const double memBefore = PEResidentMB();
        PESampleFrame(frame, wantBones, false, 24);
        const double memAfterSample = PEResidentMB();
        [[PEAimController shared] updateWithFrame:frame config:config];
        const double memAfterAim = PEResidentMB();
        {
            std::lock_guard<std::mutex> lock(_bufferMutex);
            _publishedIndex = index;
        }
        // 每秒一行心跳：崩溃前最后一条心跳的时间点与内存就是死因证据。
        static uint64_t heartbeat = 0;
        if ((++heartbeat % 62) == 0) {
            PELog("[采样心跳] #%llu 角色=%d 内存=%.1f MB (采样+%.1f 瞄准+%.1f) 状态=%s",
                  (unsigned long long)heartbeat, frame->actorCount, memAfterAim,
                  memAfterSample - memBefore, memAfterAim - memAfterSample,
                  frame->status[0] ? frame->status : "-");
        }
        // 采样到一半被菜单读取时，读取方拿的是 published 指针并置 busy。
    }
}

- (const PEFrame *)currentFrame
{
    std::lock_guard<std::mutex> lock(_bufferMutex);
    if (_publishedIndex < 0) return nullptr;
    _busy[_publishedIndex] = true;
    return _buffers[_publishedIndex];
}

// 绘制完成后释放 busy 的辅助：在 view 下一次绘制前由 tick 统一清理。
- (void)tick:(CADisplayLink *)link
{
    const uint64_t now = PEMonotonicMs();
    {
        std::lock_guard<std::mutex> lock(_bufferMutex);
        for (int i = 0; i < kBufferCount; ++i) {
            if (i != _publishedIndex) _busy[i] = false;
        }
    }
    PEConfig *config = [PEConfig shared];
    static uint64_t renderTick = 0;
    if ((++renderTick % 60) == 0) {
        const PERenderStats heartbeatStats = PERenderLastStats();
        PELog("[渲染心跳] #%llu %.0ffps 绘制=%.1fms 采样=%.1fms 内存=%.1f MB",
              (unsigned long long)renderTick, heartbeatStats.framesPerSecond,
              heartbeatStats.drawMs, heartbeatStats.sampleMs, PEResidentMB());
    }

    // 内存护栏：接近 jetsam 阈值就停一轮重绘，把压力让给游戏。
    const double footprint = PEResidentMB();
    if (footprint > 600.0) {
        static uint64_t lastGuardMs = 0;
        if (now - lastGuardMs > 3000) {
            lastGuardMs = now;
            PELog("[护栏] 内存 %.1f MB 偏高，暂停重绘", footprint);
        }
        return;
    }

    // 强制限帧：没有对象时也按 120fps 重绘全屏，等于每秒凭空造几十 MB 位图。
    static uint64_t lastDrawMs = 0;
    const double targetFPS = config.adaptiveFrameRate ? 60.0 : MAX((double)config.targetFrameRate, 20.0);
    const uint64_t interval = (uint64_t)(1000.0 / targetFPS);
    if (now - lastDrawMs < interval) return;

    // 没有可画对象就跳过重绘：这是内存曲线归零的关键一步。
    const PEFrame *drawnFrame = [self currentFrame];
    if (drawnFrame && drawnFrame->actorCount > 0) {
        lastDrawMs = now;
        [_espView setNeedsDisplay];
    }

    if (now - _lastMenuUpdateMs > 900) {
        _lastMenuUpdateMs = now;
        const PERenderStats stats = PERenderLastStats();
        const PEFrame *frame = [self currentFrame];
        _menu.statusText = [NSString stringWithFormat:
            @"%@\n%.1ffps · 绘制 %.1fms · 采样 %.1fms · 角色 %d",
            frame && frame->status[0] ? [NSString stringWithUTF8String:frame->status] : @"等待采样",
            stats.framesPerSecond, stats.drawMs, stats.sampleMs, frame ? frame->actorCount : 0];
        {
            std::lock_guard<std::mutex> lock(_bufferMutex);
            if (_publishedIndex >= 0) _busy[_publishedIndex] = false;
        }
    }
}

- (void)ballTapped
{
    [self toggleMenu];
}

- (void)ballPanned:(UIPanGestureRecognizer *)pan
{
    const CGPoint delta = [pan translationInView:_root];
    [pan setTranslation:CGPointZero inView:_root];
    CGRect frame = _ball.frame;
    frame.origin.x += delta.x;
    frame.origin.y += delta.y;
    const CGSize size = _root.bounds.size;
    frame.origin.x = MIN(MAX(frame.origin.x, 0), size.width - frame.size.width);
    frame.origin.y = MIN(MAX(frame.origin.y, 0), size.height - frame.size.height);
    _ball.frame = frame;
    PEConfig *config = [PEConfig shared];
    config.aimBallX = (float)(CGRectGetMidX(frame) / MAX(size.width, 1));
    config.aimBallY = (float)(CGRectGetMidY(frame) / MAX(size.height, 1));
    if (pan.state == UIGestureRecognizerStateEnded) [config save];
}

- (void)handleTripleTap
{
    [self toggleMenu];
}

- (void)toggleMenu
{
    [self setMenuVisible:!_menuVisible];
}

- (void)setMenuVisible:(BOOL)visible
{
    _menuVisible = visible;
    _menu.view.hidden = !visible;
    _root.menuVisible = visible;
    [PEConfig shared].showMenu = visible;
    if (!visible) [[PEConfig shared] save];
}

@end
