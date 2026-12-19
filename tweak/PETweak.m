// PETweak.m - 注入入口。
// 触发时机与 Android 的 apk_launcher 一致：进程起来 → 定位引擎 → 起覆盖层。
// iOS 侧的"进程起来"就是 dylib 构造函数，之后等 UIApplication 完成启动再挂窗口。
//
// 真机诊断约定（很重要）：
//   * 构造函数里只写一行日志就返回 → 若"点开立刻闪退"，崩溃发生在 dyld/构造器之前（容器问题）；
//   * 实际 boot 延后 PE_BOOT_DELAY_MS 再跑 → 若"进画面后 3 秒闪退"，崩溃在引擎/覆盖层初始化；
//   * boot 整体包 @try/@catch，ObjC 异常不会把进程带走，只会记一条日志。
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

#import "PECompat.h"
#import "PEOverlay.h"
#import "PEEngine.h"
#import "PEConfig.h"
#import "PEOffsets.h"
#import "PEHID.h"
#import "PEMemory.h"

// 12 秒：避开游戏加载大厅资源的内存高峰（实测 8~11 秒是 phys_footprint 爬升最猛的段），
// 等它自己落到平台期再装覆盖层，jetsam 就不会把我算进峰值里。
static const int64_t PE_BOOT_DELAY_MS = 12000;

static void PBootOverlay(void)
{
    @autoreleasepool {
        @try {
            PELogPhase("boot 开始");
            PELog("==== 光头强AI · 和平精英 iOS 启动 ====");

            PELogPhase("阶段1 定位主映像");
            PEImage image = {0};
            const bool hasImage = PEImageMain(&image);
            PELog("[引擎] 主映像基址 0x%llX（%s）",
                  (unsigned long long)image.base, hasImage ? image.name : "未找到");

            PELogPhase("阶段2 连接引擎");
            const bool attached = PEAttach();
            PELog("[引擎] 首次连接 %s", attached ? "成功" : "待重试（采样线程会持续重连）");
            PELog("[引擎] %s", PEEngineDiagnostics());

            PELogPhase("阶段3 触摸通道");
            PEHIDReset();
            PELog("[触摸] %s", PEHIDDiagnostics());

            PELogPhase("阶段4 安装覆盖层");
            [[PEOverlay shared] install];
            PELog("[覆盖层] 已安装");
            PELogPhase("boot 完成");
        } @catch (NSException *exception) {
            PELog("[崩溃保护] boot 抛异常 %s: %s",
                  exception.name.UTF8String ?: "?",
                  exception.reason.UTF8String ?: "?");
            PELogPhase("boot 抛异常");
        }
    }
}

static void PEScheduleBoot(void)
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, PE_BOOT_DELAY_MS * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        PBootOverlay();
    });
}

// 用 C 函数递归轮询，避免 block 自捕获造成的 ARC retain cycle。
static int PEKeyWindowAttempts = 0;

static void PEProbeKeyWindow(void);

static void PEWaitKeyWindowStep(void)
{
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow) { key = window; break; }
        if (key) break;
    }
    if (!key) key = UIApplication.sharedApplication.windows.firstObject;

    if (key || ++PEKeyWindowAttempts > 200) {
        PELog("[启动] 窗口就位（尝试 %d 次），%lld ms 后 boot", PEKeyWindowAttempts, (long long)PE_BOOT_DELAY_MS);
        PEScheduleBoot();
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        PEWaitKeyWindowStep();
    });
}

__attribute__((constructor))
static void PECtor(void)
{
    // 兜底信号处理要最早装：引擎/渲染起来之后的崩溃也能留下信号名与故障地址。
    PECrashHandlerInstall();
    // 只有一句日志：这一步都不执行，说明 dylib 根本没被 dyld 载入。
    PELogPhase("构造器进入");
    PELog("dylib 已加载，pid=%d，boot 延迟 %lld ms", (int)getpid(), (long long)PE_BOOT_DELAY_MS);
    PELog("日志文件 %s", PELogFilePath());

    @try {
        if (UIApplication.sharedApplication) {
            dispatch_async(dispatch_get_main_queue(), ^{ PEScheduleBoot(); });
            return;
        }
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            PEWaitKeyWindowStep();
        }];
    } @catch (NSException *exception) {
        PELog("[崩溃保护] 构造器抛异常 %s: %s",
              exception.name.UTF8String ?: "?", exception.reason.UTF8String ?: "?");
    }
}

__attribute__((destructor))
static void PEDtor(void)
{
    PELog("dylib 卸载，清理覆盖层");
    [[PEOverlay shared] uninstall];
}
