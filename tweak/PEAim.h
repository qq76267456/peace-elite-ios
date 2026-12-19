// PEAim.h - 自瞄 / 扳机 / 子弹追踪 / 陀螺仪辅助。
// 数学核心逐行移植自源码：
//   jni/aimbot/so_touch_math.h   （相机基变换、step、会话规划、坐标映射）
//   jni/aimbot/aim_curve.h       （贝塞尔瞄准轨迹）
//   jni/aimbot/aimbot_touch.h    （单触点会话式触摸自瞄）
// 差异只在输入输出端：Android 经 DriverBackend::TouchDown/Move/Up，
// iOS 经 PEHID 投递数字转换器事件；陀螺仪从内核注入改为 CoreMotion 读取 + 触摸拖动。
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "PEEngine.h"
#import "PEConfig.h"

@interface PEAimController : NSObject

+ (instancetype)shared;

// 每帧由采样线程调用：viewport 为像素尺寸，orientation 同 PEDisplayOrientation。
- (void)updateWithFrame:(const PEFrame *)frame config:(PEConfig *)config;

// 停用/退出时统一抬起所有触点。
- (void)releaseAll;

// 供绘制层显示：当前锁定目标、目标屏幕点、FOV 圆心半径。
@property (nonatomic, readonly) uint64_t lockedActor;
@property (nonatomic, readonly) CGPoint lockedScreenPoint;
@property (nonatomic, readonly) BOOL touchAiming;
@property (nonatomic, readonly) BOOL gyroActive;
@property (nonatomic, readonly) BOOL triggerHolding;
@property (nonatomic, readonly) float adaptiveStrength;
@property (nonatomic, readonly) int lastErrorCode;

@end