#import "PECompat.h"
#include <os/lock.h>
#include <pthread.h>

static NSMutableString *g_PELogBuffer = nil;
static os_unfair_lock g_PELogLock = OS_UNFAIR_LOCK_INIT;
static const NSUInteger kPELogLimit = 256 * 1024;

void PELog(const char *fmt, ...)
{
    if (!fmt) return;
    char stackLine[2048];
    va_list args;
    va_start(args, fmt);
    vsnprintf(stackLine, sizeof(stackLine), fmt, args);
    va_end(args);

    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    char line[2304];
    snprintf(line, sizeof(line), "[%3ld.%03ld] %s\n",
             (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000L), stackLine);

    os_unfair_lock_lock(&g_PELogLock);
    if (!g_PELogBuffer) g_PELogBuffer = [NSMutableString new];
    [g_PELogBuffer appendString:[NSString stringWithUTF8String:line] ?: @""];
    if (g_PELogBuffer.length > kPELogLimit)
        [g_PELogBuffer deleteCharactersInRange:NSMakeRange(0, g_PELogBuffer.length - kPELogLimit / 2)];
    os_unfair_lock_unlock(&g_PELogLock);

    fputs(line, stderr);
}

NSString *PELogSnapshot(void)
{
    os_unfair_lock_lock(&g_PELogLock);
    NSString *copy = g_PELogBuffer ? [g_PELogBuffer copy] : @"";
    os_unfair_lock_unlock(&g_PELogLock);
    return copy;
}

void PELogFlushToFile(void)
{
    NSString *text = PELogSnapshot();
    NSString *path = PEPathInPreferences(@"peace-elite.log");
    NSError *error = nil;
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error];
    if (error) fprintf(stderr, "PELogFlushToFile: %s\n", error.localizedDescription.UTF8String);
}

NSString *PEPreferencesDirectory(void)
{
    static NSString *directory = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSString *> *candidates = @[
            @"/var/mobile/Library/Preferences/com.gtq.peaceelite",
            [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                stringByAppendingPathComponent:@"com.gtq.peaceelite"],
        ];
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *candidate in candidates) {
            if ([fm createDirectoryAtPath:candidate withIntermediateDirectories:YES attributes:nil error:nil]) {
                directory = candidate;
                return;
            }
        }
        directory = NSTemporaryDirectory();
    });
    return directory;
}

NSString *PEPathInPreferences(NSString *leaf)
{
    return [PEPreferencesDirectory() stringByAppendingPathComponent:leaf];
}

uint64_t PEMonotonicMs(void)
{
    static mach_timebase_info_data_t info;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&info); });
    uint64_t ticks = mach_absolute_time();
    // timebase 在 arm64 上通常是 1/1，这里仍按比例换算保证正确。
    return ticks * info.numer / info.denom / 1000000ULL;
}

static UIWindow *PEKeyWindow(void)
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    for (UIWindow *window in UIApplication.sharedApplication.windows)
        if (window.isKeyWindow) return window;
    return UIApplication.sharedApplication.windows.firstObject;
}

CGSize PEScreenPixelSize(void)
{
    if ([NSThread isMainThread]) {
        UIWindow *window = PEKeyWindow();
        if (window) return window.bounds.size;
        return UIScreen.mainScreen.bounds.size;
    }
    __block CGSize size = CGSizeZero;
    dispatch_sync(dispatch_get_main_queue(), ^{
        UIWindow *window = PEKeyWindow();
        size = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;
    });
    return size;
}

uint32_t PEDisplayOrientation(void)
{
    UIWindow *window = PEKeyWindow();
    UIInterfaceOrientation orientation = UIInterfaceOrientationPortrait;
    if (window.windowScene) orientation = window.windowScene.interfaceOrientation;
    switch (orientation) {
        case UIInterfaceOrientationLandscapeLeft: return 1;
        case UIInterfaceOrientationPortraitUpsideDown: return 2;
        case UIInterfaceOrientationLandscapeRight: return 3;
        default: return 0;
    }
}
