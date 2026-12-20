// PEMenu.m - 菜单实现：分段页面 + 开关/滑条行 + 偏移校准页。
#import "PEMenu.h"
#import "PEOffsets.h"
#import "PEEngine.h"
#import "PECompat.h"
#import "PERender.h"
#import "PEHID.h"

#include <math.h>

#pragma mark - 行定义

typedef NS_ENUM(NSInteger, PERowKind) { PERowSwitch, PERowFloat, PERowInt, PERowAction };

@interface PERow : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *key;
@property (nonatomic) PERowKind kind;
@property (nonatomic) float minimum;
@property (nonatomic) float maximum;
@property (nonatomic, copy) NSString *action;
@property (nonatomic, copy) NSString *hint;
+ (instancetype)title:(NSString *)title key:(NSString *)key;
+ (instancetype)floatTitle:(NSString *)title key:(NSString *)key min:(float)min max:(float)max;
+ (instancetype)intTitle:(NSString *)title key:(NSString *)key min:(int)min max:(int)max;
+ (instancetype)action:(NSString *)title name:(NSString *)name hint:(NSString *)hint;
@end

@implementation PERow
+ (instancetype)title:(NSString *)title key:(NSString *)key
{
    PERow *row = [PERow new];
    row.title = title; row.key = key; row.kind = PERowSwitch;
    return row;
}
+ (instancetype)floatTitle:(NSString *)title key:(NSString *)key min:(float)min max:(float)max
{
    PERow *row = [PERow new];
    row.title = title; row.key = key; row.kind = PERowFloat; row.minimum = min; row.maximum = max;
    return row;
}
+ (instancetype)intTitle:(NSString *)title key:(NSString *)key min:(int)min max:(int)max
{
    PERow *row = [PERow new];
    row.title = title; row.key = key; row.kind = PERowInt; row.minimum = (float)min; row.maximum = (float)max;
    return row;
}
+ (instancetype)action:(NSString *)title name:(NSString *)name hint:(NSString *)hint
{
    PERow *row = [PERow new];
    row.title = title; row.key = @""; row.kind = PERowAction; row.action = name; row.hint = hint;
    return row;
}
@end

@interface PESection : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) NSArray<PERow *> *rows;
@end
@implementation PESection @end

#pragma mark - 页面定义

static NSArray<PESection *> *PESections(void)
{
    static NSArray<PESection *> *sections = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<PESection *> *all = [NSMutableArray array];
        void (^add)(NSString *, NSArray<PERow *> *) = ^(NSString *title, NSArray<PERow *> *rows) {
            PESection *section = [PESection new];
            section.title = title;
            section.rows = rows;
            [all addObject:section];
        };

        // ---- 绘制 ----
        add(@"总开关", @[
            [PERow title:@"世界绘制" key:@"enableESP"],
            [PERow title:@"渲染矩阵投影" key:@"useMatrixProjection"],
            [PERow title:@"防录屏" key:@"preventCapture"],
        ]);
        add(@"人物", @[
            [PERow title:@"方框" key:@"showBox"],
            [PERow title:@"3D 方框" key:@"showBox3D"],
            [PERow title:@"骨骼" key:@"showSkeleton"],
            [PERow title:@"骨骼着色" key:@"showChams"],
            [PERow title:@"血条" key:@"showHealth"],
            [PERow title:@"名字" key:@"showName"],
            [PERow title:@"队伍" key:@"showTeam"],
            [PERow title:@"距离" key:@"showDistance"],
            [PERow title:@"射线" key:@"showRay"],
            [PERow title:@"胶囊" key:@"showCapsule"],
            [PERow title:@"角色（真人/人机/倒地）" key:@"showPlayerState"],
            [PERow title:@"开火标记" key:@"showFiringTag"],
            [PERow title:@"可救援标记" key:@"showReviveTag"],
            [PERow title:@"装备" key:@"showEquip"],
            [PERow title:@"武器状态" key:@"showWeapon"],
        ]);
        add(@"战斗模式", @[
            [PERow title:@"只显示真人" key:@"battleMode"],
            [PERow title:@"隐藏名字" key:@"battleHideName"],
            [PERow title:@"隐藏血条" key:@"battleHideHealth"],
            [PERow title:@"隐藏骨骼" key:@"battleHideBones"],
            [PERow title:@"隐藏方框" key:@"battleHideBox"],
            [PERow title:@"隐藏射线" key:@"battleHideRay"],
            [PERow title:@"隐藏距离" key:@"battleHideDistance"],
            [PERow title:@"隐藏队伍" key:@"battleHideTeam"],
            [PERow title:@"隐藏角色" key:@"battleHideHero"],
            [PERow title:@"隐藏武器" key:@"battleHideWeapon"],
            [PERow title:@"隐藏护甲" key:@"battleHideArmor"],
            [PERow title:@"隐藏背包" key:@"battleHideBags"],
            [PERow title:@"隐藏耐久" key:@"battleHideDurability"],
            [PERow title:@"隐藏着色" key:@"battleHideChams"],
            [PERow title:@"隐藏负重" key:@"battleHideWeight"],
            [PERow title:@"战斗悬浮球" key:@"showBattleBall"],
            [PERow floatTitle:@"战斗球 X" key:@"battleBallX" min:0 max:1],
            [PERow floatTitle:@"战斗球 Y" key:@"battleBallY" min:0 max:1],
            [PERow floatTitle:@"战斗球大小" key:@"battleBallSize" min:40 max:180],
        ]);

        // ---- 自瞄 ----
        add(@"触摸自瞄", @[
            [PERow title:@"开关" key:@"aimbot"],
            [PERow title:@"输出模式 V2" key:@"aimV2"],
            [PERow floatTitle:@"FOV 半径" key:@"aimFov" min:10 max:600],
            [PERow floatTitle:@"强度" key:@"aimStrength" min:1 max:100],
            [PERow floatTitle:@"压枪" key:@"aimRecoil" min:0 max:100],
            [PERow floatTitle:@"平滑 0-0.9" key:@"aimSmooth" min:0 max:0.9],
            [PERow floatTitle:@"预判倍率" key:@"aimPrediction" min:0 max:2],
            [PERow intTitle:@"优先部位 0头1胸2腰3自适应" key:@"aimBone" min:0 max:3],
            [PERow intTitle:@"优先级 0角度1距离" key:@"aimPriority" min:0 max:1],
            [PERow title:@"忽略倒地" key:@"aimIgnoreDowned"],
            [PERow title:@"忽略人机" key:@"aimIgnoreBot"],
            [PERow title:@"忽略队友" key:@"aimIgnoreTeam"],
            [PERow title:@"目标连线" key:@"aimTargetLine"],
            [PERow title:@"自适应强度" key:@"aimAdaptive"],
            [PERow title:@"自适应轻辅助" key:@"aimAdaptiveSoftLock"],
            [PERow title:@"X 反向" key:@"touchAimReverseX"],
            [PERow title:@"Y 反向" key:@"touchAimReverseY"],
            [PERow title:@"显示 FOV 圈" key:@"showAimFovCircle"],
            [PERow title:@"自瞄悬浮球" key:@"showAimBall"],
            [PERow floatTitle:@"球 X" key:@"aimBallX" min:0 max:1],
            [PERow floatTitle:@"球 Y" key:@"aimBallY" min:0 max:1],
            [PERow floatTitle:@"球大小" key:@"aimBallSize" min:40 max:180],
        ]);
        add(@"瞄准轨迹", @[
            [PERow title:@"贝塞尔轨迹" key:@"aimCurveEnabled"],
            [PERow intTitle:@"时长(ms)" key:@"aimCurveMs" min:100 max:2000],
            [PERow title:@"随机起点" key:@"aimCurveRandomStart"],
        ]);
        add(@"陀螺仪辅助", @[
            [PERow title:@"开关" key:@"gyroAim"],
            [PERow floatTitle:@"强度" key:@"gyroStrength" min:1 max:100],
            [PERow floatTitle:@"范围" key:@"gyroFov" min:20 max:500],
            [PERow title:@"反向 X" key:@"gyroReverseX"],
            [PERow title:@"反向 Y" key:@"gyroReverseY"],
            [PERow title:@"开火触发" key:@"gyroFireTrigger"],
            [PERow title:@"开镜触发" key:@"gyroScopeTrigger"],
            [PERow title:@"保持锁定" key:@"gyroKeepLock"],
        ]);
        add(@"扳机", @[
            [PERow title:@"开关" key:@"triggerEnabled"],
            [PERow title:@"仅开镜" key:@"triggerScopeOnly"],
            [PERow intTitle:@"部位 0头1胸2腰" key:@"triggerBone" min:0 max:2],
            [PERow floatTitle:@"FOV" key:@"triggerFov" min:10 max:400],
            [PERow intTitle:@"优先级 0角度1距离" key:@"triggerPriority" min:0 max:1],
            [PERow intTitle:@"锁定 0部位1准星" key:@"triggerLinkMode" min:0 max:1],
            [PERow title:@"忽略人机" key:@"triggerIgnoreBot"],
            [PERow floatTitle:@"开火点 X" key:@"triggerX" min:0 max:1],
            [PERow floatTitle:@"开火点 Y" key:@"triggerY" min:0 max:1],
            [PERow floatTitle:@"容差(px)" key:@"triggerTolerance" min:1 max:80],
            [PERow intTitle:@"确认时间(ms)" key:@"triggerConfirmMs" min:0 max:500],
            [PERow intTitle:@"模式 0长按1连点" key:@"triggerFireMode" min:0 max:1],
            [PERow intTitle:@"连点间隔(ms)" key:@"triggerTapIntervalMs" min:30 max:800],
            [PERow title:@"显示扳机球" key:@"showTriggerBall"],
        ]);
        add(@"子弹追踪", @[
            [PERow title:@"开关" key:@"enableBulletTrack"],
            [PERow intTitle:@"部位 0头1胸2腰3自适应" key:@"bulletTrackBone" min:0 max:3],
            [PERow intTitle:@"优先级" key:@"bulletTrackPriority" min:0 max:1],
            [PERow intTitle:@"命中率(%)" key:@"bulletTrackProbability" min:0 max:100],
            [PERow floatTitle:@"FOV" key:@"bulletTrackFov" min:10 max:400],
            [PERow floatTitle:@"预判系数" key:@"bulletTrackLeadScale" min:0 max:3],
            [PERow floatTitle:@"开火点 X" key:@"bulletTrackTriggerX" min:0 max:1],
            [PERow floatTitle:@"开火点 Y" key:@"bulletTrackTriggerY" min:0 max:1],
            [PERow title:@"360 度" key:@"bulletTrack360"],
            [PERow title:@"自动开火" key:@"bulletTrackAutoTrigger"],
            [PERow title:@"忽略倒地" key:@"bulletTrackIgnoreDowned"],
            [PERow title:@"忽略人机" key:@"bulletTrackIgnoreBot"],
            [PERow title:@"显示追踪球" key:@"showBulletTrackBall"],
            [PERow title:@"显示追踪 FOV" key:@"showTrackFovCircle"],
        ]);
        add(@"自动动作", @[
            [PERow title:@"身法绘制" key:@"realDrawEnabled"],
            [PERow title:@"自动闪身" key:@"autoFlash"],
            [PERow floatTitle:@"闪身距离" key:@"autoFlashDistance" min:1 max:120],
            [PERow title:@"自动连跳" key:@"bunnyHop"],
            [PERow intTitle:@"连跳间隔(ms)" key:@"bunnyHopIntervalMs" min:120 max:1500],
        ]);

        // ---- 物资 ----
        add(@"总开关", @[
            [PERow title:@"物资绘制" key:@"showLoot"],
            [PERow title:@"地面物资" key:@"showLootGround"],
            [PERow title:@"容器" key:@"showLootContainer"],
            [PERow title:@"盒子" key:@"showLootBody"],
            [PERow title:@"保险箱" key:@"showLootSafe"],
            [PERow title:@"空投" key:@"showLootAirDrop"],
            [PERow title:@"载具" key:@"showLootVehicle"],
            [PERow title:@"隐藏已搜刮盒子" key:@"hideOpenedLootBodies"],
            [PERow title:@"距离" key:@"showLootDistance"],
            [PERow title:@"分类标签" key:@"showLootCategoryTag"],
            [PERow floatTitle:@"文字大小" key:@"lootDrawScale" min:0.5 max:2.5],
        ]);
        add(@"品质筛选", @[
            [PERow title:@"白" key:@"showLootGradeWhite"],
            [PERow title:@"绿" key:@"showLootGradeGreen"],
            [PERow title:@"蓝" key:@"showLootGradeBlue"],
            [PERow title:@"紫" key:@"showLootGradePurple"],
            [PERow title:@"金" key:@"showLootGradeGold"],
            [PERow title:@"红" key:@"showLootGradeRed"],
            [PERow title:@"价值过滤" key:@"enableLootValueFilter"],
            [PERow intTitle:@"最低价值" key:@"lootMinValue" min:1000 max:500000],
        ]);
        add(@"物资列表", @[
            [PERow title:@"显示列表" key:@"showLootList"],
            [PERow floatTitle:@"列表 X" key:@"lootListX" min:0 max:1],
            [PERow floatTitle:@"列表 Y" key:@"lootListY" min:0 max:1],
            [PERow floatTitle:@"列表字号" key:@"lootListScale" min:0.5 max:2.5],
        ]);

        // ---- 雷达 ----
        add(@"雷达", @[
            [PERow title:@"人物雷达" key:@"showRadar"],
            [PERow floatTitle:@"中心 X" key:@"radarX" min:0 max:1],
            [PERow floatTitle:@"中心 Y" key:@"radarY" min:0 max:1],
            [PERow floatTitle:@"半径" key:@"radarRadius" min:40 max:260],
            [PERow floatTitle:@"缩放" key:@"radarScale" min:0.4 max:2.5],
            [PERow title:@"背敌指示" key:@"showBeidi"],
            [PERow title:@"大地图标记" key:@"showBigMap"],
            [PERow title:@"小地图标记" key:@"showMiniMap"],
            [PERow floatTitle:@"小地图偏移 X" key:@"miniMapOffsetX" min:-1 max:1],
            [PERow floatTitle:@"小地图偏移 Y" key:@"miniMapOffsetY" min:-1 max:1],
            [PERow title:@"开大地图时隐藏世界" key:@"hideWorldOverlayOnBigMap"],
        ]);
        add(@"预警", @[
            [PERow title:@"疑似被瞄" key:@"aimWarning"],
            [PERow floatTitle:@"被瞄距离" key:@"aimWarningDistance" min:20 max:800],
            [PERow title:@"手雷预警" key:@"grenadeWarning"],
            [PERow floatTitle:@"手雷距离" key:@"grenadeWarningDistance" min:5 max:200],
            [PERow title:@"近距离提示" key:@"proximityWarning"],
            [PERow floatTitle:@"提示距离" key:@"proximityWarningDistance" min:5 max:400],
            [PERow title:@"投掷物提示" key:@"showProjectileWarning"],
            [PERow floatTitle:@"投掷物距离" key:@"projectileMaxDistance" min:5 max:300],
        ]);

        // ---- 世界 ----
        add(@"界面", @[
            [PERow title:@"显示菜单" key:@"showMenu"],
            [PERow floatTitle:@"界面缩放" key:@"interfaceScale" min:0.6 max:1.8],
            [PERow floatTitle:@"界面透明度" key:@"interfaceOpacity" min:0.4 max:1],
            [PERow floatTitle:@"人物文字缩放" key:@"playerDrawScale" min:0.5 max:2.5],
            [PERow intTitle:@"菜单呼出 0三指1悬浮球" key:@"menuToggleMode" min:0 max:1],
            [PERow title:@"绘制预览" key:@"showDrawingPreview"],
            [PERow floatTitle:@"预览 X" key:@"drawingPreviewX" min:0 max:1],
            [PERow floatTitle:@"预览 Y" key:@"drawingPreviewY" min:0 max:1],
            [PERow floatTitle:@"预览缩放" key:@"drawingPreviewScale" min:0.4 max:2.5],
        ]);
        add(@"帧率", @[
            [PERow title:@"自适应帧率" key:@"adaptiveFrameRate"],
            [PERow intTitle:@"目标帧率" key:@"targetFrameRate" min:30 max:120],
            [PERow title:@"帧率自检" key:@"showPlayerState"],
        ]);
        add(@"状态", @[
            [PERow action:@"保存全部配置" name:@"save" hint:@"写入 config.plist，重启游戏后仍生效"],
            [PERow action:@"重新连接游戏" name:@"attach" hint:@"重新定位主映像与 UWorld"],
            [PERow action:@"重置为源码默认值" name:@"defaults" hint:@"恢复安卓版默认开关组合"],
            [PERow action:@"导出日志" name:@"exportLog" hint:@"写入 peace-elite.log"],
        ]);

        // ---- 偏移 ----
        add(@"全局校准", @[
            [PERow action:@"扫描候选全局" name:@"probe" hint:@"扫描主映像数据段，校验 GNames 与 UWorld"],
            [PERow action:@"应用最高分候选" name:@"applyTop" hint:@"把候选地址写回 GWorld/GNames 并保存"],
            [PERow action:@"打印当前偏移" name:@"dumpOffsets" hint:@"终端页输出全部偏移值"],
        ]);

        // ---- 设置 ----
        add(@"故障排查", @[
            [PERow action:@"触摸通道自检" name:@"hidCheck" hint:@"检查 IOHID 符号与方向映射"],
            [PERow action:@"方向校准 0 竖屏" name:@"orient0" hint:@"强制数字转换器方向"],
            [PERow action:@"方向校准 1 横屏左" name:@"orient1" hint:@"强制数字转换器方向"],
            [PERow action:@"方向校准 3 横屏右" name:@"orient3" hint:@"强制数字转换器方向"],
            [PERow action:@"方向跟随系统" name:@"orientAuto" hint:@"恢复自动方向"],
        ]);
        add(@"关于", @[
            [PERow action:@"打印构建信息" name:@"about" hint:@"模块版本、基址、HID、采样状态"],
        ]);

        sections = all;
    });
    return sections;
}

#pragma mark - 单元格

@interface PESwitchCell : UITableViewCell
@property (nonatomic, strong) UISwitch *control;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, weak) PEConfig *config;
@end

@implementation PESwitchCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = UIColor.clearColor;
        self.textLabel.font = [UIFont systemFontOfSize:14];
        self.textLabel.textColor = [UIColor colorWithWhite:.22 alpha:1];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _control = [UISwitch new];
        _control.onTintColor = [UIColor colorWithRed:.16 green:.45 blue:.95 alpha:1];
        [_control addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
        self.accessoryView = _control;
    }
    return self;
}
- (void)bind:(NSString *)key config:(PEConfig *)config
{
    self.key = key;
    self.config = config;
    self.textLabel.text = self.textLabel.text;
    self.control.on = [[config valueForKey:key] boolValue];
}
- (void)changed:(UISwitch *)sender
{
    if (self.key.length) [self.config setValue:@(sender.on) forKey:self.key];
}
@end

@interface PESliderCell : UITableViewCell
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, copy) NSString *key;
@property (nonatomic) BOOL integer;
@property (nonatomic, weak) PEConfig *config;
@end

@implementation PESliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.font = [UIFont systemFontOfSize:13.5];
        self.textLabel.textColor = [UIColor colorWithWhite:.22 alpha:1];
        _slider = [UISlider new];
        _slider.minimumTrackTintColor = [UIColor colorWithRed:.16 green:.45 blue:.95 alpha:1];
        [_slider addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
        _valueLabel = [UILabel new];
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
        _valueLabel.textColor = [UIColor colorWithWhite:.35 alpha:1];
        _valueLabel.textAlignment = NSTextAlignmentRight;
    }
    return self;
}
- (void)layoutSubviews
{
    [super layoutSubviews];
    const CGRect bounds = self.contentView.bounds;
    self.textLabel.frame = CGRectMake(14, 0, bounds.size.width * .52f, bounds.size.height);
    self.slider.frame = CGRectMake(bounds.size.width * .53f, 0, bounds.size.width * .34f, bounds.size.height);
    self.valueLabel.frame = CGRectMake(bounds.size.width * .88f, 0, bounds.size.width * .1f, bounds.size.height);
}
- (void)bind:(NSString *)key config:(PEConfig *)config integer:(BOOL)integer min:(float)min max:(float)max
{
    self.key = key;
    self.config = config;
    self.integer = integer;
    self.slider.minimumValue = min;
    self.slider.maximumValue = max;
    const float value = [[config valueForKey:key] floatValue];
    self.slider.value = value;
    self.valueLabel.text = integer ? [NSString stringWithFormat:@"%d", (int)value]
                                   : [NSString stringWithFormat:@"%.2f", value];
}
- (void)changed:(UISlider *)sender
{
    const float value = self.integer ? roundf(sender.value) : sender.value;
    self.valueLabel.text = self.integer ? [NSString stringWithFormat:@"%d", (int)value]
                                        : [NSString stringWithFormat:@"%.2f", value];
    if (self.key.length)
        [self.config setValue:self.integer ? @((int)value) : @(value) forKey:self.key];
}
@end

@interface PEActionCell : UITableViewCell
@end
@implementation PEActionCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = UIColor.clearColor;
        self.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        self.textLabel.textColor = [UIColor colorWithRed:.12 green:.38 blue:.85 alpha:1];
        self.detailTextLabel.font = [UIFont systemFontOfSize:11];
        self.detailTextLabel.textColor = [UIColor colorWithWhite:.55 alpha:1];
        self.detailTextLabel.numberOfLines = 2;
    }
    return self;
}
@end

#pragma mark - 控制器

@implementation PEMenuController {
    PEConfig *_config;
    UITableView *_table;
    UISegmentedControl *_pages;
    UILabel *_status;
    UIVisualEffectView *_glass;
    NSArray<PESection *> *_sections;
    NSArray<NSString *> *_pageTitles;
    NSInteger _page;
    PEOffsetCandidate _candidates[16];
    int _candidateCount;
    NSString *_probeReport;
}

- (instancetype)initWithConfig:(PEConfig *)config
{
    if ((self = [super init])) {
        _config = config;
        _sections = PESections();
        _pageTitles = @[@"绘制", @"自瞄", @"物资", @"雷达/地图", @"世界", @"偏移", @"设置"];
        _probeReport = @"尚未探测";
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    _glass = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialLight]];
    _glass.frame = self.view.bounds;
    _glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _glass.alpha = 0.96;
    [self.view addSubview:_glass];

    _status = [[UILabel alloc] initWithFrame:CGRectMake(16, 44, self.view.bounds.size.width - 32, 34)];
    _status.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    _status.textColor = [UIColor colorWithWhite:.3 alpha:1];
    _status.numberOfLines = 2;
    _status.text = @"光头强AI · 和平精英 iOS";
    _status.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:_status];

    _pages = [[UISegmentedControl alloc] initWithItems:_pageTitles];
    _pages.frame = CGRectMake(12, 82, self.view.bounds.size.width - 24, 32);
    _pages.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _pages.selectedSegmentIndex = 0;
    _pages.apportionsSegmentWidthsByContent = YES;
    [_pages addTarget:self action:@selector(pageChanged:) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:_pages];

    const CGFloat headerHeight = 122.f;
    _table = [[UITableView alloc] initWithFrame:CGRectMake(0, headerHeight, self.view.bounds.size.width,
                                                           MAX(self.view.bounds.size.height - headerHeight, 120.f))
                                          style:UITableViewStyleGrouped];
    _table.backgroundColor = UIColor.clearColor;
    _table.separatorColor = [UIColor colorWithWhite:.5 alpha:.25];
    _table.dataSource = self;
    _table.delegate = self;
    _table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    // 底部留白：滚到最后几行时不被卡片圆角与悬浮球压住，
    // 旧实现滚到底仍有一行被裁，就是"菜单显示不全"的来源。
    _table.contentInset = UIEdgeInsetsMake(0, 0, 56.f, 0);
    _table.scrollIndicatorInsets = UIEdgeInsetsMake(0, 0, 56.f, 0);
    _table.alwaysBounceVertical = YES;
    _table.clipsToBounds = YES;
    [self.view addSubview:_table];
}

- (void)pageChanged:(UISegmentedControl *)sender
{
    _page = sender.selectedSegmentIndex;
    [_table reloadData];
}

- (void)setStatusText:(NSString *)statusText
{
    _statusText = [statusText copy];
    _status.text = statusText;
}

#pragma mark 数据源

- (NSArray<PESection *> *)sectionsForPage:(NSInteger)page
{
    // 页面分组：绘制=0-2，自瞄=3-9，物资=10-12，雷达=13-14，世界=15-17，偏移=18，设置=19-21
    // 与上面 add() 的调用顺序严格对应：
    // 0-2 绘制 / 3-8 自瞄 / 9-11 物资 / 12-13 雷达 / 14-16 世界 / 17 偏移 / 18-19 设置
    NSRange range;
    switch (page) {
        case 0: range = NSMakeRange(0, 3); break;
        case 1: range = NSMakeRange(3, 6); break;
        case 2: range = NSMakeRange(9, 3); break;
        case 3: range = NSMakeRange(12, 2); break;
        case 4: range = NSMakeRange(14, 3); break;
        case 5: range = NSMakeRange(17, 1); break;
        default: range = NSMakeRange(18, 2); break;
    }
    const NSUInteger max = _sections.count;
    if (range.location >= max) return @[];
    if (range.location + range.length > max) range.length = max - range.location;
    return [_sections subarrayWithRange:range];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return (NSInteger)[self sectionsForPage:_page].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)[self sectionsForPage:_page][section].rows.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return [self sectionsForPage:_page][section].title;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath
{
    PERow *row = [self sectionsForPage:_page][indexPath.section].rows[indexPath.row];
    return row.kind == PERowAction ? 58 : 44;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    PERow *row = [self sectionsForPage:_page][indexPath.section].rows[indexPath.row];
    switch (row.kind) {
        case PERowSwitch: {
            PESwitchCell *cell = [tableView dequeueReusableCellWithIdentifier:@"switch"];
            if (!cell) cell = [[PESwitchCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"switch"];
            cell.textLabel.text = row.title;
            [cell bind:row.key config:_config];
            return cell;
        }
        case PERowFloat:
        case PERowInt: {
            PESliderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"slider"];
            if (!cell) cell = [[PESliderCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"slider"];
            cell.textLabel.text = row.title;
            [cell bind:row.key config:_config integer:row.kind == PERowInt min:row.minimum max:row.maximum];
            return cell;
        }
        default: {
            PEActionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"action"];
            if (!cell) cell = [[PEActionCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"action"];
            cell.textLabel.text = row.title;
            cell.detailTextLabel.text = row.hint;
            return cell;
        }
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    PERow *row = [self sectionsForPage:_page][indexPath.section].rows[indexPath.row];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (row.kind != PERowAction) return;
    [self performAction:row.action];
}

- (void)performAction:(NSString *)action
{
    if ([action isEqualToString:@"save"]) {
        [_config save];
        _status.text = @"配置已保存";
    } else if ([action isEqualToString:@"attach"]) {
        const bool ok = PEAttach();
        _status.text = ok ? @"重新连接成功" : [NSString stringWithUTF8String:PEEngineDiagnostics()];
    } else if ([action isEqualToString:@"defaults"]) {
        [_config resetDefaults];
        [_table reloadData];
        _status.text = @"已恢复源码默认值";
    } else if ([action isEqualToString:@"exportLog"]) {
        PELogFlushToFile();
        _status.text = @"日志已写入 peace-elite.log";
    } else if ([action isEqualToString:@"probe"]) {
        // 扫描放到后台队列：主线程上跑几千次 mach_vm_read 会把渲染线程拖死。
        _status.text = @"扫描 __DATA 段中…";
        PELogPhase("扫描候选 开始");
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            PEOffsetCandidate *scratch = (PEOffsetCandidate *)calloc(16, sizeof(PEOffsetCandidate));
            if (!scratch) return;
            const int count = PEOffsetsProbeGlobals(scratch, 16);
            NSString *report = [NSString stringWithUTF8String:PEOffsetsDiagnostics()] ?: @"";
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_candidateCount = count;
                for (int i = 0; i < 16; ++i) self->_candidates[i] = scratch[i];
                NSMutableString *text = [NSMutableString stringWithFormat:@"%@", report];
                // 槽位 → 它指向的对象，两段地址都给出来，一眼能对上日志。
                for (int i = 0; i < MIN(count, 4); ++i)
                    [text appendFormat:@"\n槽=0x%llX → 0x%llX 分=%d %s",
                        (unsigned long long)scratch[i].address,
                        (unsigned long long)scratch[i].value,
                        scratch[i].score, scratch[i].note];
                self->_probeReport = text;
                self->_status.text = text;
                PELog("[偏移] %s", text.UTF8String);
                PELogPhase("扫描候选 完成");
                free(scratch);
            });
        });
    } else if ([action isEqualToString:@"applyTop"]) {
        if (_candidateCount <= 0) {
            _status.text = @"先执行扫描候选全局";
        } else if (PEOffsetsApplyCandidate(&_candidates[0])) {
            // 应用动作要落日志：之前这里一声不响，
            // 日志里完全看不到"点了哪个候选、写到了哪个槽位"，事后无从对照。
            PELog("[偏移] 应用候选 槽=0x%llX → 对象=0x%llX 分=%d %s",
                  (unsigned long long)_candidates[0].address,
                  (unsigned long long)_candidates[0].value,
                  _candidates[0].score, _candidates[0].note);
            const bool connected = PEAttach();
            PELog("[偏移] 应用后重连 %s（GWorld 槽=0x%llX）",
                  connected ? "成功" : "未通过校验",
                  (unsigned long long)g_Off.gworld);
            _status.text = connected ? @"候选已生效，引擎已连上" : @"已应用候选，校验未通过，换下一个";
        } else {
            _status.text = @"候选校验失败，换下一个版本候选";
        }
    } else if ([action isEqualToString:@"dumpOffsets"]) {
        NSMutableString *text = [NSMutableString string];
        [text appendFormat:@"GWorld=0x%llX GNames=0x%llX 基址=0x%llX 标记=%u\n",
                            (unsigned long long)g_Off.gworld, (unsigned long long)g_Off.gnames,
                            (unsigned long long)PEEngineBase(), g_Off.calibrated];
        [text appendFormat:@"AckPawn=0x%llX CamMgr=0x%llX Health=0x%llX\n",
                            (unsigned long long)g_Off.acknowledgedPawn,
                            (unsigned long long)g_Off.playerCameraManager,
                            (unsigned long long)g_Off.peaceHealth];
        PELog("[偏移] %s", text.UTF8String);
        _status.text = text;
    } else if ([action hasPrefix:@"hidCheck"]) {
        PEHIDReset();
        _status.text = [NSString stringWithFormat:@"%s / %s", PEHIDAvailable() ? "可用" : "不可用",
                                                  PEHIDDiagnostics()];
    } else if ([action hasPrefix:@"orient"]) {
        const int value = [action isEqualToString:@"orientAuto"] ? -1 : [action characterAtIndex:action.length - 1] - '0';
        PEHIDSetOrientationOverride(value);
        _status.text = [NSString stringWithFormat:@"方向覆盖 = %d", value];
    } else if ([action isEqualToString:@"about"]) {
        const PERenderStats stats = PERenderLastStats();
        _status.text = [NSString stringWithFormat:@"基址 0x%llX · %.1ffps · 绘制 %.1fms · 采样 %.1fms",
                                                  (unsigned long long)PEEngineBase(), stats.framesPerSecond,
                                                  stats.drawMs, stats.sampleMs];
    }
}

@end
