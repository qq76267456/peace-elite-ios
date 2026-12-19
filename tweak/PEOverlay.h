// PEOverlay.h - 覆盖窗口：透明绘制层 + 菜单 + 采样线程。
// Android 版是独立 Surface + ImGui 输入线程；iOS 版是进程内 UIWindow，
// 采样与绘制分离，帧数据在 3 块缓冲间轮换，绘制只读快照。
#pragma once

#import <UIKit/UIKit.h>
#import "PEConfig.h"
#import "PEEngine.h"

@interface PEOverlay : NSObject

+ (instancetype)shared;

// 在游戏进程里创建覆盖窗口并启动采样线程。可重复调用（幂等）。
- (void)install;
- (void)uninstall;

- (void)toggleMenu;
- (void)setMenuVisible:(BOOL)visible;
@property (nonatomic, readonly) BOOL menuVisible;
@property (nonatomic, readonly) BOOL installed;

// 当前帧快照（线程安全拷贝指针，绘制期间不会采样覆盖）。
- (const PEFrame *)currentFrame;

@end