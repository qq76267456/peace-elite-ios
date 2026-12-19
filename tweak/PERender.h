// PERender.h - 世界绘制层（方框/骨骼/血条/名字/雷达/物资/预警）。
// Android 用 ImGui + Vulkan 在独立 surface 上画；iOS 在同进程覆盖窗口的
// CoreGraphics 上下文里画，绘制规则、分类配色与显示条件照搬 esp_overlay.h。
#pragma once

#import <UIKit/UIKit.h>
#import "PEEngine.h"
#import "PEConfig.h"
#import "PEAim.h"

// 帧率/耗时统计，供菜单显示。
typedef struct {
    float framesPerSecond;
    float drawMs;
    float sampleMs;
    int actorsDrawn;
    int lootDrawn;
} PERenderStats;

#ifdef __cplusplus
extern "C" {
#endif

// 单帧绘制入口。view 用于取 UIKit 文字绘制能力，ctx 为覆盖层当前上下文。
void PERenderFrame(CGContextRef ctx, CGSize size, UIView *view, const PEFrame *frame,
                   PEConfig *config, PEAimController *aim);

PERenderStats PERenderLastStats(void);

#ifdef __cplusplus
}
#endif
