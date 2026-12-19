// PETweak.m - 注入入口。
// 触发时机与 Android 的 apk_launcher 一致：进程起来 → 定位引擎 → 起覆盖层。
// iOS 侧的"进程起来"就是 dylib 构造函数，之后等 UIApplication 完成启动再挂窗口。
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

#import "PECompat.h"
#import "PEOverlay.h"
#import "PEEngine.h"
#import "PEConfig.h"
#import "PEOffsets.h"
#import "PEHID.h"
#import "PEMemory.h"

static void PBootOverlay(void)
{
    @autoreleasepool {
        PELog("==== 光头强AI · 和平精英 iOS 启动 ====");
        PEImage image = {0};
        const bool hasImage = PEImageMain(&image);
        PELog("[引擎] 主映像基址 0x%llX（%s）",
              (unsigned long long)image.base, hasImage ? image.name : "未找到");
        const bool attached = PEAttach();
        PELog("[引擎] 首次连接 %s", attached ? "成功" : "待重试（采样线程会持续重连）");
        PELog("[引擎] %s", PEEngineDiagnostics());
        PEHIDReset();
        PELog("[触摸] %s", PEHIDDiagnostics());
        [[PEOverlay shared] install];
    }
}

__attribute__((constructor))
static void PECtor(void)
{
    PELog("dylib 已加载，pid=%d", (int)getpid());
    // UIKit 尚未初始化时直接建窗口会崩，挂到启动完成通知上。
    if (UIApplication.sharedApplication) {
        dispatch_async(dispatch_get_main_queue(), ^{ PBootOverlay(); });
        return;
    }
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        // 部分游戏在 SwiftUI/自定义启动流程里会晚一帧才建 keyWindow，轮询到就位。
        __block int attempts = 0;
        __block void (^probe)(void);
        probe = ^{
            UIWindow *key = nil;
            for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                for (UIWindow *window in ((UIWindowScene *)scene).windows)
                    if (window.isKeyWindow) { key = window; break; }
                if (key) break;
            }
            if (!key) key = UIApplication.sharedApplication.windows.firstObject;
            if (key || ++attempts > 200) {
                PBootOverlay();
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                               dispatch_get_main_queue(), probe);
            }
        };
        probe();
    }];
}

__attribute__((destructor))
static void PEDtor(void)
{
    PELog("dylib 卸载，清理覆盖层");
    [[PEOverlay shared] uninstall];
}
