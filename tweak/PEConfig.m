// PEConfig.m - 配置默认值、反射持久化、复位。
#import "PEConfig.h"
#import "PECompat.h"
#include <objc/runtime.h>

@implementation PEConfig

+ (instancetype)shared
{
    static PEConfig *config = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ config = [PEConfig new]; });
    return config;
}

- (instancetype)init
{
    if ((self = [super init])) [self resetDefaults];
    return self;
}

- (void)resetDefaults
{
    // 默认值与 jni/app/core/config.h 的 ESPConfig 保持一致。
    self.enableESP = NO;
    self.useMatrixProjection = YES;
    self.showBox = NO;
    self.showBox3D = NO;
    self.showHealth = NO;
    self.showRay = NO;
    self.showName = NO;
    self.showEquip = NO;
    self.showChams = NO;
    self.showSkeleton = NO;
    self.showDistance = NO;
    self.showTeam = NO;
    self.showWeapon = NO;
    self.showRole = NO;
    self.showPlayerState = YES;
    self.showBotHealth = NO;
    self.showBossHealth = YES;
    self.showCapsule = NO;
    self.showReviveTag = YES;
    self.showFiringTag = YES;

    self.battleMode = NO;
    self.battleHideName = NO;
    self.battleHideHealth = NO;
    self.battleHideBones = NO;
    self.battleHideBox = NO;
    self.battleHideRay = NO;
    self.battleHideDistance = NO;
    self.battleHideTeam = NO;
    self.battleHideHero = NO;
    self.battleHideWeapon = NO;
    self.battleHideArmor = NO;
    self.battleHideBags = NO;
    self.battleHideDurability = NO;
    self.battleHideChams = NO;
    self.battleHideWeight = NO;
    self.showBattleBall = YES;
    self.battleBallX = .80f;
    self.battleBallY = .28f;
    self.battleBallSize = 96.f;

    self.aimWarning = NO;
    self.aimWarningDistance = 300.f;
    self.grenadeWarning = NO;
    self.grenadeWarningDistance = 30.f;
    self.proximityWarning = NO;
    self.proximityWarningDistance = 100.f;
    self.showProjectileWarning = NO;
    self.showProjectileTrajectory = NO;
    self.projectileMaxDistance = 50.f;

    self.showRadar = NO;
    self.radarX = .16f;
    self.radarY = .78f;
    self.radarRadius = 90.f;
    self.radarScale = 1.f;
    self.showBeidi = NO;
    self.showBigMap = NO;
    self.showMiniMap = NO;
    self.miniMapOffsetX = 0.f;
    self.miniMapOffsetY = 0.f;
    self.hideWorldOverlayOnBigMap = NO;

    self.showLoot = NO;
    self.showLootGround = YES;
    self.showLootContainer = YES;
    self.showLootBody = YES;
    self.showLootSafe = YES;
    self.showLootAirDrop = YES;
    self.showLootVehicle = YES;
    self.hideOpenedLootBodies = NO;
    self.showLootGradeWhite = YES;
    self.showLootGradeGreen = YES;
    self.showLootGradeBlue = YES;
    self.showLootGradePurple = YES;
    self.showLootGradeGold = YES;
    self.showLootGradeRed = YES;
    self.enableLootValueFilter = NO;
    self.lootMinValue = 10000;
    self.showLootList = YES;
    self.lootListX = 1.f;
    self.lootListY = .06f;
    self.lootListScale = 1.f;
    self.lootDrawScale = 1.f;
    self.showLootDistance = YES;
    self.showLootCategoryTag = NO;

    self.aimbot = NO;
    self.aimV2 = NO;
    self.gyroAim = NO;
    self.aimControlMode = 0;
    // iPhone 14 Pro Max / iOS 16.3 首局配置：430x932pt，FOV 210pt 约半屏宽。
    self.aimFov = 210.f;
    self.aimBone = 0;
    self.aimPriority = 0;
    self.aimIgnoreDowned = YES;
    self.aimIgnoreBot = NO;
    self.aimIgnoreTeam = YES;
    self.aimTargetLine = YES;
    self.aimAdaptive = NO;
    self.aimAdaptiveSoftLock = NO;
    self.aimSmooth = .35f;
    self.aimStrength = 45.f;
    self.aimPrediction = 1.f;
    self.aimRecoil = 30.f;
    self.aimCurveEnabled = NO;
    self.aimCurveMs = 450;
    self.aimCurveRandomStart = NO;
    self.gyroReverseX = NO;
    self.gyroReverseY = NO;
    self.touchAimReverseX = NO;
    self.touchAimReverseY = NO;
    self.gyroStrength = 50.f;
    self.gyroFov = 300.f;
    self.gyroFireTrigger = YES;
    self.gyroScopeTrigger = YES;
    self.gyroKeepLock = YES;
    self.aimLeakDetect = NO;

    self.triggerEnabled = NO;
    self.triggerScopeOnly = YES;
    self.triggerBone = 0;
    self.triggerPriority = 0;
    self.triggerFov = 100.f;
    self.triggerIgnoreDowned = YES;
    self.triggerIgnoreBot = NO;
    self.triggerX = .85f;
    self.triggerY = .75f;
    self.triggerLinkMode = 0;
    self.triggerTolerance = 12.f;
    self.triggerConfirmMs = 60;
    self.triggerFireMode = 0;
    self.triggerTapIntervalMs = 90;
    self.showTriggerBall = NO;
    self.triggerBallX = .60f;
    self.triggerBallY = .62f;
    self.triggerBallSize = 88.f;

    self.enableBulletTrack = NO;
    self.bulletTrackBone = 0;
    self.bulletTrackPriority = 0;
    self.bulletTrackProbability = 60;
    self.bulletTrackFov = 160.f;
    self.bulletTrack360 = NO;
    self.bulletTrackAutoTrigger = NO;
    self.bulletTrackIgnoreDowned = NO;
    self.bulletTrackIgnoreBot = NO;
    self.bulletTrackLeadScale = 1.2f;
    self.showBulletTrackBall = NO;
    self.bulletTrackBallX = .90f;
    self.bulletTrackBallY = .62f;
    self.bulletTrackBallSize = 104.f;
    self.bulletTrackTriggerX = .85f;
    self.bulletTrackTriggerY = .72f;

    self.realDrawEnabled = YES;
    self.autoFlash = NO;
    self.autoFlashDistance = 30.f;
    self.autoFlashX = .85f;
    self.autoFlashY = .65f;
    self.bunnyHop = NO;
    self.bunnyHopIntervalMs = 500;
    self.bunnyHopX = .90f;
    self.bunnyHopY = .80f;

    self.showMenu = YES;
    // 防录屏会把整屏内容喂进 secure 私有画布，日志里它一应用就 +52 MB，
    // 所以在游戏里默认保持关闭；菜单里可随时打开。
    self.preventCapture = NO;
    self.menuToggleMode = 0;
    self.showAimBall = YES;
    self.showAimFovCircle = YES;
    self.showTrackFovCircle = NO;
    self.aimBallX = .90f;
    self.aimBallY = .48f;
    self.aimBallSize = 104.f;
    self.interfaceScale = .9f;
    self.interfaceOpacity = .95f;
    self.playerDrawScale = 1.f;
    self.showDrawingPreview = NO;
    self.drawingPreviewX = .78f;
    self.drawingPreviewY = .50f;
    self.drawingPreviewScale = 1.f;

    self.adaptiveFrameRate = YES;
    self.targetFrameRate = 60;

    self.colorPlayer = 0xFFFFFFFF;
    self.colorBot = 0xFFFFC864;
    self.colorTeam = 0xFF64C8FF;
    self.colorBone = 0xFFFFFFFF;
    self.colorBox = 0xFFFFFFFF;
    self.colorRay = 0xFFFFFFFF;
    self.colorText = 0xFFFFFFFF;
    self.colorWarning = 0xFFABABAB;
}

+ (NSArray<NSString *> *)allKeys
{
    static NSMutableArray<NSString *> *keys = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSMutableArray array];
        unsigned int count = 0;
        objc_property_t *properties = class_copyPropertyList([PEConfig class], &count);
        for (unsigned int i = 0; i < count; ++i) {
            const char *attributes = property_getAttributes(properties[i]);
            // 只持久化数值/布尔/颜色，跳过对象属性。
            if (attributes && (attributes[1] == 'c' || attributes[1] == 'B' || attributes[1] == 'i' ||
                               attributes[1] == 'I' || attributes[1] == 'f' || attributes[1] == 'd'))
                [keys addObject:@(property_getName(properties[i]))];
        }
        free(properties);
    });
    return keys;
}

- (void)load
{
    NSString *path = PEPathInPreferences(@"config.plist");
    NSDictionary *dictionary = [NSDictionary dictionaryWithContentsOfFile:path];
    if (!dictionary.count) {
        path = PEPathInPreferences(@"config.json");
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (data) dictionary = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    }
    if (![dictionary isKindOfClass:[NSDictionary class]] || !dictionary.count) {
        PELog("[配置] 无历史配置，使用默认值");
        return;
    }
    int applied = 0;
    for (NSString *key in [PEConfig allKeys]) {
        id value = dictionary[key];
        if (!value || value == [NSNull null]) continue;
        @try {
            [self setValue:value forKey:key];
            ++applied;
        } @catch (NSException *exception) {
            PELog("[配置] 字段 %s 载入失败: %s", key.UTF8String, exception.reason.UTF8String);
        }
    }
    PELog("[配置] 已载入 %d 个字段", applied);
}

- (void)save
{
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
    for (NSString *key in [PEConfig allKeys]) {
        id value = [self valueForKey:key];
        if (value) dictionary[key] = value;
    }
    NSString *path = PEPathInPreferences(@"config.plist");
    const BOOL ok = [dictionary writeToFile:path atomically:YES];
    PELog("[配置] 保存%s: %s", ok ? "成功" : "失败", path.UTF8String);
}

@end
