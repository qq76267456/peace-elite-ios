// PECompat.h - 平台兼容层：把 Android 源码里的日志/时间/文件路径映射到 iOS。
// 本文件被所有 iOS 移植模块包含，保持与 jni/ 下源码相同的语义。
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <mach/mach_time.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#ifdef __cplusplus
extern "C" {
#endif

// 与 Android 的 __android_log_print 等价；同时写系统日志和内存环形缓冲，
// 供 PEOverlay 的终端页 / 启动器日志页读取。
void PELog(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void PELogFlushToFile(void);

// 诊断阶段标记：写到 stderr 的同时立刻 append 到磁盘日志，
// 保证"崩溃前最后一行"一定留在文件里，适合抓 8 秒后那种喷发式退出。
void PELogPhase(const char *phase);

// 当前实际生效的日志文件路径（容器内 Documents 优先），首次调用会打开 fd。
const char *PELogFilePath(void);

// 安装 SIGSEGV/SIGBUS/SIGABRT/SIGILL/SIGFPE/SIGTRAP 兜底：
// 崩溃时把信号名与故障地址写进同一个日志文件，再退出。
void PECrashHandlerInstall(void);

// 终端页读取：返回当前环形缓冲的全部文本（自动加锁拷贝）。
NSString *PELogSnapshot(void);

// 配置与日志落盘目录：/var/mobile/Library/Preferences/com.gtq.peaceelite/
// TrollStore 签名（platform-application）下进程可写该目录。
NSString *PEPreferencesDirectory(void);
NSString *PEPathInPreferences(NSString *leaf);

// 单调毫秒，替代 std::chrono::steady_clock。
uint64_t PEMonotonicMs(void);

// 屏幕像素尺寸（含旋转），替代 ANativeWindow 尺寸。
CGSize PEScreenPixelSize(void);
// 当前 UI 旋转方向：0=竖屏 1=左横 2=倒竖 3=右横，与 Android SensorEvent 对齐。
uint32_t PEDisplayOrientation(void);

#ifdef __cplusplus
}
#endif
