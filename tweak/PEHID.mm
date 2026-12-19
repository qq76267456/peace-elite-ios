// PEHID.mm - IOHIDEvent 触摸注入实现。
#import "PEHID.h"
#import "PECompat.h"

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <string>

#if __has_include(<IOKit/hid/IOHIDEventTypes.h>)
#include <IOKit/hid/IOHIDEventTypes.h>
#endif

#ifndef kIOHIDDigitizerTransducerTypeHand
#define kIOHIDDigitizerTransducerTypeHand 3
#endif
#ifndef kIOHIDDigitizerTransducerTypeFinger
#define kIOHIDDigitizerTransducerTypeFinger 1
#endif
#ifndef kIOHIDEventFieldDigitizerIsDisplayIntegrated
#define kIOHIDEventFieldDigitizerIsDisplayIntegrated 0x2C
#endif

typedef struct __IOHIDEvent *PEHIDEventRef;
typedef struct __IOHIDEventSystemClient *PEHIDClientRef;

// 数字转换器事件掩码：range/touch/position，与 IOHIDEventTypes 的定义一致。
enum {
    kPEHIDDigitizerEventRange = 1u << 0,
    kPEHIDDigitizerEventTouch = 1u << 1,
    kPEHIDDigitizerEventPosition = 1u << 2,
    kPEHIDDigitizerEventStop = 1u << 3,
};

typedef PEHIDEventRef (*PECreateDigitizerEventFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                                  uint32_t, double, double, double, double, double,
                                                  bool, bool, uint32_t);
typedef PEHIDEventRef (*PECreateFingerEventFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                               uint32_t, double, double, double, double, double,
                                               bool, bool, uint32_t);
typedef PEHIDClientRef (*PEClientCreateFn)(CFAllocatorRef);
typedef void (*PEDispatchFn)(PEHIDClientRef, PEHIDEventRef);
typedef void (*PESetDispatchQueueFn)(PEHIDClientRef, dispatch_queue_t);
typedef void (*PEScheduleRunLoopFn)(PEHIDClientRef, CFRunLoopRef, CFStringRef);
typedef void (*PEAppendEventFn)(PEHIDEventRef, PEHIDEventRef);
typedef void (*PESetIntegerFn)(PEHIDEventRef, uint32_t, int64_t);

namespace {

PECreateDigitizerEventFn g_CreateDigitizer = nullptr;
PECreateFingerEventFn g_CreateFinger = nullptr;
PEClientCreateFn g_ClientCreate = nullptr;
PEDispatchFn g_Dispatch = nullptr;
PESetDispatchQueueFn g_SetDispatchQueue = nullptr;
PEScheduleRunLoopFn g_ScheduleRunLoop = nullptr;
PEAppendEventFn g_AppendEvent = nullptr;
PESetIntegerFn g_SetInteger = nullptr;
PEHIDClientRef g_Client = nullptr;
bool g_Ready = false;
bool g_Tried = false;
std::string g_Diagnostics = "未初始化";
bool g_Active[16]{};
int g_OrientationOverride = -1;

void *OpenIOKit(void)
{
    static void *handle = nullptr;
    if (handle) return handle;
    for (const char *path : {"/System/Library/Frameworks/IOKit.framework/IOKit",
                             "/usr/lib/libIOKit.dylib"}) {
        handle = dlopen(path, RTLD_NOW);
        if (handle) return handle;
    }
    // 已链接 IOKit 时 dlopen 可能失败，退回 RTLD_DEFAULT。
    return RTLD_DEFAULT;
}

void ResolveSymbols(void)
{
    if (g_Tried) return;
    g_Tried = true;
    void *handle = OpenIOKit();
    const auto load = [handle](const char *name) { return dlsym(handle ? handle : RTLD_DEFAULT, name); };
    g_CreateDigitizer = (PECreateDigitizerEventFn)load("IOHIDEventCreateDigitizerEvent");
    g_CreateFinger = (PECreateFingerEventFn)load("IOHIDEventCreateDigitizerFingerEvent");
    g_ClientCreate = (PEClientCreateFn)load("IOHIDEventSystemClientCreate");
    g_Dispatch = (PEDispatchFn)load("IOHIDEventSystemClientDispatchEvent");
    g_SetDispatchQueue = (PESetDispatchQueueFn)load("IOHIDEventSystemClientSetDispatchQueue");
    g_ScheduleRunLoop = (PEScheduleRunLoopFn)load("IOHIDEventSystemClientScheduleWithRunLoop");
    g_AppendEvent = (PEAppendEventFn)load("IOHIDEventAppendEvent");
    g_SetInteger = (PESetIntegerFn)load("IOHIDEventSetIntegerValue");

    if (!g_ClientCreate || !g_Dispatch || !g_CreateFinger) {
        g_Diagnostics = "IOHIDEventSystemClient / DigitizerFinger 符号缺失";
        PELog("[触摸] %s", g_Diagnostics.c_str());
        return;
    }
    g_Client = g_ClientCreate(kCFAllocatorDefault);
    if (!g_Client) {
        g_Diagnostics = "IOHIDEventSystemClientCreate 返回空";
        PELog("[触摸] %s", g_Diagnostics.c_str());
        return;
    }
    if (g_SetDispatchQueue) g_SetDispatchQueue(g_Client, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0));
    else if (g_ScheduleRunLoop) g_ScheduleRunLoop(g_Client, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    g_Ready = true;
    g_Diagnostics = "IOHIDEvent 通道就绪";
    PELog("[触摸] %s", g_Diagnostics.c_str());
}

// 屏幕像素坐标 -> 数字转换器归一化坐标（自然竖屏空间）。
void Normalize(int x, int y, int width, int height, double &nx, double &ny)
{
    if (width < 2 || height < 2) { nx = .5; ny = .5; return; }
    const double ux = (double)std::min(std::max(x, 0), width - 1) / (double)(width - 1);
    const double uy = (double)std::min(std::max(y, 0), height - 1) / (double)(height - 1);
    const int orientation = g_OrientationOverride >= 0 ? g_OrientationOverride : (int)PEDisplayOrientation();
    switch (orientation) {
        case 1: nx = 1.0 - uy; ny = ux; break;          // 横屏（左转）
        case 2: nx = 1.0 - ux; ny = 1.0 - uy; break;    // 倒竖屏
        case 3: nx = uy; ny = 1.0 - ux; break;          // 横屏（右转）
        default: nx = ux; ny = uy; break;               // 竖屏
    }
}

bool Post(int slot, double nx, double ny, bool down, bool move, bool up)
{
    ResolveSymbols();
    if (!g_Ready || !g_Client) return false;
    const uint64_t timestamp = mach_absolute_time();
    uint32_t mask = 0;
    if (move) mask |= kPEHIDDigitizerEventPosition;
    if (down || up) mask |= kPEHIDDigitizerEventRange | kPEHIDDigitizerEventTouch;
    const bool range = down || move;
    const bool touch = down || move;

    PEHIDEventRef finger = g_CreateFinger(kCFAllocatorDefault, timestamp, (uint32_t)slot, (uint32_t)slot,
                                          mask, nx, ny, 0.0, 0.0, 0.0, range, touch, 0);
    if (!finger) return false;

    PEHIDEventRef parent = finger;
    if (g_CreateDigitizer && g_AppendEvent) {
        PEHIDEventRef hand = g_CreateDigitizer(kCFAllocatorDefault, timestamp,
                                               kIOHIDDigitizerTransducerTypeHand, 0, 0,
                                               nx, ny, 0.0, 0.0, 0.0, range, touch, 0);
        if (hand) {
            if (g_SetInteger) g_SetInteger(hand, kIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);
            g_AppendEvent(hand, finger);
            parent = hand;
        }
    }
    g_Dispatch(g_Client, parent);
    return true;
}

} // namespace

bool PEHIDAvailable(void)
{
    ResolveSymbols();
    return g_Ready;
}

void PEHIDReset(void)
{
    PEHIDReleaseAll();
    g_Ready = false;
    g_Tried = false;
    g_Client = nullptr;
    ResolveSymbols();
}

void PEHIDTouchDown(int slot, int x, int y, int width, int height)
{
    if (slot < 0 || slot >= 16) return;
    double nx = 0, ny = 0;
    Normalize(x, y, width, height, nx, ny);
    if (Post(slot, nx, ny, true, false, false)) g_Active[slot] = true;
}

void PEHIDTouchMove(int slot, int x, int y, int width, int height)
{
    if (slot < 0 || slot >= 16) return;
    double nx = 0, ny = 0;
    Normalize(x, y, width, height, nx, ny);
    Post(slot, nx, ny, false, true, false);
}

void PEHIDTouchUp(int slot, int x, int y, int width, int height)
{
    if (slot < 0 || slot >= 16) return;
    double nx = 0, ny = 0;
    Normalize(x, y, width, height, nx, ny);
    if (Post(slot, nx, ny, false, false, true)) g_Active[slot] = false;
}

void PEHIDTap(int slot, int x, int y, int width, int height, int holdMs)
{
    PEHIDTouchDown(slot, x, y, width, height);
    if (holdMs > 0) usleep((useconds_t)holdMs * 1000);
    PEHIDTouchUp(slot, x, y, width, height);
}

bool PEHIDAnyActive(void)
{
    for (bool active : g_Active) if (active) return true;
    return false;
}

void PEHIDReleaseAll(void)
{
    if (!g_Ready || !g_Client) return;
    const CGSize size = PEScreenPixelSize();
    for (int slot = 0; slot < 16; ++slot) {
        if (!g_Active[slot]) continue;
        PEHIDTouchUp(slot, (int)(size.width * .6f), (int)(size.height * .5f), (int)size.width, (int)size.height);
        g_Active[slot] = false;
    }
}

const char *PEHIDDiagnostics(void)
{
    return g_Diagnostics.c_str();
}

// 校准用：-1 自动跟随界面方向，0..3 强制指定。
void PEHIDSetOrientationOverride(int orientation)
{
    g_OrientationOverride = orientation;
    PELog("[触摸] 方向覆盖 = %d", orientation);
}