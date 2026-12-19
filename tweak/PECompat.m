#import "PECompat.h"
#include <os/lock.h>
#include <pthread.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

static NSMutableString *g_PELogBuffer = nil;
static os_unfair_lock g_PELogLock = OS_UNFAIR_LOCK_INIT;
static const NSUInteger kPELogLimit = 256 * 1024;

// 逐行落盘用的裸 fd：走 open/write，不经过 ObjC，
// 这样崩溃信号处理里也能安全写同一份日志。
//
// 关键：游戏进程带沙箱，写不进 /var/mobile/Library/Preferences。
// 只有它自己的容器（getenv("HOME")）一定有写权限，所以 HOME 下的
// Documents / tmp 放在最前面，全局 Preferences 作为兜底候选。
static int g_PELogFd = -1;
static char g_PELogPath[1024] = {0};

static int PELogDescriptor(void)
{
    if (g_PELogFd >= 0) return g_PELogFd;

    char directories[3][1024];
    int count = 0;
    const char *home = getenv("HOME");
    if (home) {
        snprintf(directories[count++], sizeof(directories[0]), "%s/Documents", home);
        snprintf(directories[count++], sizeof(directories[0]), "%s/tmp", home);
    }
    snprintf(directories[count++], sizeof(directories[0]),
             "/var/mobile/Library/Preferences/com.gtq.peaceelite");

    for (int i = 0; i < count; ++i) {
        mkdir(directories[i], 0755);
        char path[1024];
        snprintf(path, sizeof(path), "%s/peace-elite.log", directories[i]);
        const int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd < 0) continue;
        // 单份日志超过 4MB 就清空，避免长期运行把容器撑爆。
        struct stat info = {0};
        if (fstat(fd, &info) == 0 && info.st_size > 4 * 1024 * 1024)
            ftruncate(fd, 0);
        g_PELogFd = fd;
        snprintf(g_PELogPath, sizeof(g_PELogPath), "%s", path);
        break;
    }
    return g_PELogFd;
}

const char *PELogFilePath(void)
{
    PELogDescriptor();
    return g_PELogPath[0] ? g_PELogPath : "";
}

static void PELogRawWrite(const char *text, size_t length)
{
    const int fd = PELogDescriptor();
    if (fd < 0 || !text || !length) return;
    ssize_t ignored = write(fd, text, length);
    (void)ignored;
}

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
    PELogRawWrite(line, strlen(line));
}

void PELogPhase(const char *phase)
{
    if (!phase) return;
    char line[512];
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    const int n = snprintf(line, sizeof(line), "[%3ld.%03ld] >>> %s\n",
                           (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000L), phase);
    if (n <= 0) return;
    fputs(line, stderr);
    PELogRawWrite(line, (size_t)n);
}

static void PESignalHandler(int sig, siginfo_t *info, void *context)
{
    (void)context;
    char line[320];
    const int n = snprintf(line, sizeof(line),
                           "[崩溃] signal=%d(%s) addr=%p pid=%d tid=%llu\n",
                           sig,
                           sig == SIGSEGV ? "SIGSEGV" :
                           sig == SIGBUS  ? "SIGBUS"  :
                           sig == SIGABRT ? "SIGABRT" :
                           sig == SIGILL  ? "SIGILL"  :
                           sig == SIGFPE  ? "SIGFPE"  : "SIGTRAP",
                           info ? info->si_addr : NULL,
                           (int)getpid(),
                           (unsigned long long)pthread_mach_thread_np(pthread_self()));
    if (n > 0) {
        PELogRawWrite(line, (size_t)n);
        ssize_t ignored = write(STDERR_FILENO, line, (size_t)n);
        (void)ignored;
    }
    _exit(139);
}

void PECrashHandlerInstall(void)
{
    static char alternateStack[SIGSTKSZ * 4];
    stack_t stack = {0};
    stack.ss_sp = alternateStack;
    stack.ss_size = sizeof(alternateStack);
    sigaltstack(&stack, NULL);

    // 提前把日志 fd 打开：崩溃发生时权限/路径都已经验证过，只做 write。
    PELogDescriptor();

    struct sigaction action = {0};
    action.sa_sigaction = PESignalHandler;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    const int signals[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP};
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); ++i)
        sigaction(signals[i], &action, NULL);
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
        // 容器 Documents 优先：带沙箱的游戏进程只有自己容器内可靠可写。
        // 全局 Preferences 放在最后当兜底（TrollStore 环境下部分进程能写）。
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        if (documents.length)
            [candidates addObject:[documents stringByAppendingPathComponent:@"com.gtq.peaceelite"]];
        [candidates addObject:[NSTemporaryDirectory() stringByAppendingPathComponent:@"com.gtq.peaceelite"]];
        [candidates addObject:@"/var/mobile/Library/Preferences/com.gtq.peaceelite"];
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
    // 采样线程每秒调上百次：每次都 dispatch_sync 主线程会把游戏渲染主线程拖住。
    // 屏幕尺寸基本不变，缓存 1 秒，主线程同步次数从 ~125/s 降到 1/s。
    static CGSize cached = {0, 0};
    static uint64_t cachedAtMs = 0;
    const uint64_t nowMs = PEMonotonicMs();
    if (cached.width > 0 && nowMs - cachedAtMs < 1000) return cached;

    if ([NSThread isMainThread]) {
        UIWindow *window = PEKeyWindow();
        cached = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;
        cachedAtMs = nowMs;
        return cached;
    }
    __block CGSize size = CGSizeZero;
    dispatch_sync(dispatch_get_main_queue(), ^{
        UIWindow *window = PEKeyWindow();
        size = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;
    });
    if (size.width > 0) {
        cached = size;
        cachedAtMs = nowMs;
    }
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
