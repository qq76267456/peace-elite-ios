// PEHID.h - 触摸注入（IOHIDEvent 数字转换器事件）。
// Android 侧通过 /dev/input/event* 注入 MT 事件；iOS 侧通过 IOHIDEventSystemClient
// 投递 DigitizerFinger 事件，落点与真手指一致，游戏读到的仍是原生触摸。
#pragma once

#include <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 初始化 HID 客户端。返回是否拿到创建/投递函数的符号。
bool PEHIDAvailable(void);
void PEHIDReset(void);

// 单指注入：屏幕像素坐标 (0..width-1, 0..height-1)。
// orientation 与 PEDisplayOrientation 一致，用于换算数字转换器的方向。
void PEHIDTouchDown(int slot, int x, int y, int width, int height);
void PEHIDTouchMove(int slot, int x, int y, int width, int height);
void PEHIDTouchUp(int slot, int x, int y, int width, int height);

// 连点（扳机连发模式）：在一点上快速 down/up。
void PEHIDTap(int slot, int x, int y, int width, int height, int holdMs);

// 当前是否有触点仍按下（用于退出时统一抬起）。
bool PEHIDAnyActive(void);
void PEHIDReleaseAll(void);

// 诊断文本（符号缺失时给出缺失项）。
const char *PEHIDDiagnostics(void);

// 方向覆盖：-1 跟随系统，0 竖屏，1 横屏左，2 倒屏，3 横屏右（与 PEDisplayOrientation 一致）。
void PEHIDSetOrientationOverride(int orientation);

#ifdef __cplusplus
}
#endif