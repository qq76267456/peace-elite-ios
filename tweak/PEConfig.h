// PEConfig.h - 配置结构。
// 字段与 jni/app/core/config.h 的 ESPConfig 对齐（去掉已停止使用的解密/UDP/卡密槽位），
// 持久化与菜单都由运行时属性反射自动遍历，新增字段无需改两处。
#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface PEConfig : NSObject

// ---- 绘制总控 ----
@property (nonatomic) BOOL enableESP;
@property (nonatomic) BOOL useMatrixProjection;
@property (nonatomic) BOOL showBox;
@property (nonatomic) BOOL showBox3D;
@property (nonatomic) BOOL showHealth;
@property (nonatomic) BOOL showRay;
@property (nonatomic) BOOL showName;
@property (nonatomic) BOOL showEquip;
@property (nonatomic) BOOL showChams;
@property (nonatomic) BOOL showSkeleton;
@property (nonatomic) BOOL showDistance;
@property (nonatomic) BOOL showTeam;
@property (nonatomic) BOOL showWeapon;
@property (nonatomic) BOOL showRole;
@property (nonatomic) BOOL showPlayerState;
@property (nonatomic) BOOL showBotHealth;
@property (nonatomic) BOOL showBossHealth;
@property (nonatomic) BOOL showCapsule;
@property (nonatomic) BOOL showReviveTag;
@property (nonatomic) BOOL showFiringTag;

// ---- 战斗模式 ----
@property (nonatomic) BOOL battleMode;
@property (nonatomic) BOOL battleHideName;
@property (nonatomic) BOOL battleHideHealth;
@property (nonatomic) BOOL battleHideBones;
@property (nonatomic) BOOL battleHideBox;
@property (nonatomic) BOOL battleHideRay;
@property (nonatomic) BOOL battleHideDistance;
@property (nonatomic) BOOL battleHideTeam;
@property (nonatomic) BOOL battleHideHero;
@property (nonatomic) BOOL battleHideWeapon;
@property (nonatomic) BOOL battleHideArmor;
@property (nonatomic) BOOL battleHideBags;
@property (nonatomic) BOOL battleHideDurability;
@property (nonatomic) BOOL battleHideChams;
@property (nonatomic) BOOL battleHideWeight;
@property (nonatomic) BOOL showBattleBall;
@property (nonatomic) float battleBallX;
@property (nonatomic) float battleBallY;
@property (nonatomic) float battleBallSize;

// ---- 预警 ----
@property (nonatomic) BOOL aimWarning;
@property (nonatomic) float aimWarningDistance;
@property (nonatomic) BOOL grenadeWarning;
@property (nonatomic) float grenadeWarningDistance;
@property (nonatomic) BOOL proximityWarning;
@property (nonatomic) float proximityWarningDistance;
@property (nonatomic) BOOL showProjectileWarning;
@property (nonatomic) BOOL showProjectileTrajectory;
@property (nonatomic) float projectileMaxDistance;

// ---- 雷达/地图 ----
@property (nonatomic) BOOL showRadar;
@property (nonatomic) float radarX;
@property (nonatomic) float radarY;
@property (nonatomic) float radarRadius;
@property (nonatomic) float radarScale;
@property (nonatomic) BOOL showBeidi;
@property (nonatomic) BOOL showBigMap;
@property (nonatomic) BOOL showMiniMap;
@property (nonatomic) float miniMapOffsetX;
@property (nonatomic) float miniMapOffsetY;
@property (nonatomic) BOOL hideWorldOverlayOnBigMap;

// ---- 物资 ----
@property (nonatomic) BOOL showLoot;
@property (nonatomic) BOOL showLootGround;
@property (nonatomic) BOOL showLootContainer;
@property (nonatomic) BOOL showLootBody;
@property (nonatomic) BOOL showLootSafe;
@property (nonatomic) BOOL showLootAirDrop;
@property (nonatomic) BOOL showLootVehicle;
@property (nonatomic) BOOL hideOpenedLootBodies;
@property (nonatomic) BOOL showLootGradeWhite;
@property (nonatomic) BOOL showLootGradeGreen;
@property (nonatomic) BOOL showLootGradeBlue;
@property (nonatomic) BOOL showLootGradePurple;
@property (nonatomic) BOOL showLootGradeGold;
@property (nonatomic) BOOL showLootGradeRed;
@property (nonatomic) BOOL enableLootValueFilter;
@property (nonatomic) int lootMinValue;
@property (nonatomic) BOOL showLootList;
@property (nonatomic) float lootListX;
@property (nonatomic) float lootListY;
@property (nonatomic) float lootListScale;
@property (nonatomic) float lootDrawScale;
@property (nonatomic) BOOL showLootDistance;
@property (nonatomic) BOOL showLootCategoryTag;

// ---- 触摸自瞄 / 陀螺仪自瞄 ----
@property (nonatomic) BOOL aimbot;
@property (nonatomic) BOOL aimV2;
@property (nonatomic) BOOL gyroAim;
@property (nonatomic) int aimControlMode;
@property (nonatomic) float aimFov;
@property (nonatomic) int aimBone;
@property (nonatomic) int aimPriority;
@property (nonatomic) BOOL aimIgnoreDowned;
@property (nonatomic) BOOL aimIgnoreBot;
@property (nonatomic) BOOL aimIgnoreTeam;
@property (nonatomic) BOOL aimTargetLine;
@property (nonatomic) BOOL aimAdaptive;
@property (nonatomic) BOOL aimAdaptiveSoftLock;
@property (nonatomic) float aimSmooth;
@property (nonatomic) float aimStrength;
@property (nonatomic) float aimPrediction;
@property (nonatomic) float aimRecoil;
@property (nonatomic) BOOL aimCurveEnabled;
@property (nonatomic) int aimCurveMs;
@property (nonatomic) BOOL aimCurveRandomStart;
@property (nonatomic) BOOL gyroReverseX;
@property (nonatomic) BOOL gyroReverseY;
@property (nonatomic) BOOL touchAimReverseX;
@property (nonatomic) BOOL touchAimReverseY;
@property (nonatomic) float gyroStrength;
@property (nonatomic) float gyroFov;
@property (nonatomic) BOOL gyroFireTrigger;
@property (nonatomic) BOOL gyroScopeTrigger;
@property (nonatomic) BOOL gyroKeepLock;
@property (nonatomic) BOOL aimLeakDetect;

// ---- 扳机 ----
@property (nonatomic) BOOL triggerEnabled;
@property (nonatomic) BOOL triggerScopeOnly;
@property (nonatomic) int triggerBone;
@property (nonatomic) int triggerPriority;
@property (nonatomic) float triggerFov;
@property (nonatomic) BOOL triggerIgnoreDowned;
@property (nonatomic) BOOL triggerIgnoreBot;
@property (nonatomic) float triggerX;
@property (nonatomic) float triggerY;
@property (nonatomic) int triggerLinkMode;
@property (nonatomic) float triggerTolerance;
@property (nonatomic) int triggerConfirmMs;
@property (nonatomic) int triggerFireMode;
@property (nonatomic) int triggerTapIntervalMs;
@property (nonatomic) BOOL showTriggerBall;
@property (nonatomic) float triggerBallX;
@property (nonatomic) float triggerBallY;
@property (nonatomic) float triggerBallSize;

// ---- 子弹追踪 ----
@property (nonatomic) BOOL enableBulletTrack;
@property (nonatomic) int bulletTrackBone;
@property (nonatomic) int bulletTrackPriority;
@property (nonatomic) int bulletTrackProbability;
@property (nonatomic) float bulletTrackFov;
@property (nonatomic) BOOL bulletTrack360;
@property (nonatomic) BOOL bulletTrackAutoTrigger;
@property (nonatomic) BOOL bulletTrackIgnoreDowned;
@property (nonatomic) BOOL bulletTrackIgnoreBot;
@property (nonatomic) float bulletTrackLeadScale;
@property (nonatomic) BOOL showBulletTrackBall;
@property (nonatomic) float bulletTrackBallX;
@property (nonatomic) float bulletTrackBallY;
@property (nonatomic) float bulletTrackBallSize;
@property (nonatomic) float bulletTrackTriggerX;
@property (nonatomic) float bulletTrackTriggerY;

// ---- 自动动作 ----
@property (nonatomic) BOOL realDrawEnabled;
@property (nonatomic) BOOL autoFlash;
@property (nonatomic) float autoFlashDistance;
@property (nonatomic) float autoFlashX;
@property (nonatomic) float autoFlashY;
@property (nonatomic) BOOL bunnyHop;
@property (nonatomic) int bunnyHopIntervalMs;
@property (nonatomic) float bunnyHopX;
@property (nonatomic) float bunnyHopY;

// ---- 界面 ----
@property (nonatomic) BOOL showMenu;
@property (nonatomic) BOOL preventCapture;
@property (nonatomic) int menuToggleMode;
@property (nonatomic) BOOL showAimBall;
@property (nonatomic) BOOL showAimFovCircle;
@property (nonatomic) BOOL showTrackFovCircle;
@property (nonatomic) float aimBallX;
@property (nonatomic) float aimBallY;
@property (nonatomic) float aimBallSize;
@property (nonatomic) float interfaceScale;
@property (nonatomic) float interfaceOpacity;
@property (nonatomic) float playerDrawScale;
@property (nonatomic) BOOL showDrawingPreview;
@property (nonatomic) float drawingPreviewX;
@property (nonatomic) float drawingPreviewY;
@property (nonatomic) float drawingPreviewScale;

// ---- 帧率 ----
@property (nonatomic) BOOL adaptiveFrameRate;
@property (nonatomic) int targetFrameRate;

// ---- 配色（ARGB）----
@property (nonatomic) unsigned int colorPlayer;
@property (nonatomic) unsigned int colorBot;
@property (nonatomic) unsigned int colorTeam;
@property (nonatomic) unsigned int colorBone;
@property (nonatomic) unsigned int colorBox;
@property (nonatomic) unsigned int colorRay;
@property (nonatomic) unsigned int colorText;
@property (nonatomic) unsigned int colorWarning;

+ (instancetype)shared;
// 反射得到全部可持久化键名（BOOL/int/float/unsigned int）。
+ (NSArray<NSString *> *)allKeys;
- (void)load;
- (void)save;
- (void)resetDefaults;
@end