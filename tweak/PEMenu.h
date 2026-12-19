// PEMenu.h - 白玻璃菜单（UIKit 版）。
// Android 菜单是 ImGui 自绘；iOS 用 UIKit 原生控件，分组、开关名与顺序对齐 menu.h：
// 绘制 / 自瞄 / 物资 / 雷达 / 世界 / 偏移 / 设置。
#pragma once

#import <UIKit/UIKit.h>
#import "PEConfig.h"

@interface PEMenuController : UIViewController <UITableViewDataSource, UITableViewDelegate>
- (instancetype)initWithConfig:(PEConfig *)config;
// 状态栏文本（帧率、连接状态、耗时）。
@property (nonatomic, copy) NSString *statusText;
@end