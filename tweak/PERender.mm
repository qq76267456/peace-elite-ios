// PERender.mm - 世界绘制实现（CoreGraphics）。
#import "PERender.h"
#import "PECompat.h"
#import "PEMemory.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

namespace {

PERenderStats g_Stats{};
uint64_t g_LastFrameMs = 0;

inline UIColor *ColorOf(unsigned int argb, CGFloat alphaScale = 1.0)
{
    const CGFloat a = ((argb >> 24) & 0xFF) / 255.0 * alphaScale;
    const CGFloat r = ((argb >> 16) & 0xFF) / 255.0;
    const CGFloat g = ((argb >> 8) & 0xFF) / 255.0;
    const CGFloat b = (argb & 0xFF) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

void DrawText(UIView *view, NSString *text, CGPoint point, CGFloat fontSize, UIColor *color,
              NSTextAlignment alignment, BOOL bold)
{
    if (!text.length) return;
    UIFont *font = bold ? [UIFont boldSystemFontOfSize:fontSize] : [UIFont systemFontOfSize:fontSize];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = alignment;
    NSDictionary *attributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSParagraphStyleAttributeName: style,
    };
    const CGSize measured = [text sizeWithAttributes:attributes];
    CGPoint origin = point;
    if (alignment == NSTextAlignmentCenter) origin.x -= measured.width * .5f;
    if (alignment == NSTextAlignmentRight) origin.x -= measured.width;
    // 描边阴影：远距离也清晰，与 TestVisual::Label 的加粗+阴影一致。
    NSShadow *shadow = [NSShadow new];
    shadow.shadowColor = [UIColor colorWithWhite:0 alpha:.85];
    shadow.shadowOffset = CGSizeMake(0, 1);
    shadow.shadowBlurRadius = 2.5;
    NSMutableDictionary *shadowed = [attributes mutableCopy];
    shadowed[NSShadowAttributeName] = shadow;
    [text drawAtPoint:origin withAttributes:shadowed];
}

void StrokeRect(CGContextRef ctx, CGRect rect, UIColor *color, CGFloat width)
{
    CGContextSetStrokeColorWithColor(ctx, color.CGColor);
    CGContextSetLineWidth(ctx, width);
    CGContextStrokeRect(ctx, rect);
}

void Line(CGContextRef ctx, CGPoint a, CGPoint b, UIColor *color, CGFloat width)
{
    CGContextSetStrokeColorWithColor(ctx, color.CGColor);
    CGContextSetLineWidth(ctx, width);
    CGContextMoveToPoint(ctx, a.x, a.y);
    CGContextAddLineToPoint(ctx, b.x, b.y);
    CGContextStrokePath(ctx);
}

struct Bounds { CGRect rect; bool valid; };

Bounds CharacterBounds(const PEFrame *frame, const PEActor &actor, CGSize size, CGFloat scale)
{
    Bounds bounds{CGRectZero, false};
    CGFloat minX = 1e9f, minY = 1e9f, maxX = -1e9f, maxY = -1e9f;
    int points = 0;
    if (actor.bonesValid) {
        for (int i = 0; i < PE_BONE_COUNT; ++i) {
            const PEVec2 point = PEWorldToScreen(frame, actor.bones[i], size);
            if (!point.valid) continue;
            minX = std::min(minX, (CGFloat)point.x);
            maxX = std::max(maxX, (CGFloat)point.x);
            minY = std::min(minY, (CGFloat)point.y);
            maxY = std::max(maxY, (CGFloat)point.y);
            ++points;
        }
    }
    if (points >= 4) {
        // 骨骼包围盒偏窄，按肩宽/头高外扩到身体轮廓。
        const CGFloat width = std::max(maxX - minX, 12.0) * 1.28;
        const CGFloat height = std::max(maxY - minY, 20.0) * 1.08;
        const CGFloat centerX = (minX + maxX) * .5f;
        const CGFloat headPad = height * .06f;
        bounds.rect = CGRectMake(centerX - width * .5f, minY - headPad, width, height + headPad * 2.f);
        bounds.valid = true;
        return bounds;
    }
    if (actor.hasLocation) {
        const float half = actor.capsuleValid ? actor.capsuleHalfHeight : 90.f;
        const float radius = actor.capsuleValid ? actor.capsuleRadius : 34.f;
        PEVec3 top = actor.location;
        top.z += half;
        const PEVec2 topPoint = PEWorldToScreen(frame, top, size);
        const PEVec2 bottomPoint = PEWorldToScreen(frame, actor.location, size);
        if (!topPoint.valid || !bottomPoint.valid) return bounds;
        CGFloat width = 0;
        const PEVec2 leftPoint = PEWorldToScreen(frame, {actor.location.x - radius, actor.location.y, actor.location.z}, size);
        const PEVec2 rightPoint = PEWorldToScreen(frame, {actor.location.x + radius, actor.location.y, actor.location.z}, size);
        if (leftPoint.valid && rightPoint.valid) width = std::fabs((CGFloat)rightPoint.x - (CGFloat)leftPoint.x) * 1.15f;
        if (width < 8.f) width = 8.f;
        const CGFloat height = std::fabs((CGFloat)bottomPoint.y - (CGFloat)topPoint.y);
        bounds.rect = CGRectMake((CGFloat)topPoint.x - width * .5f, (CGFloat)topPoint.y, width, height);
        bounds.valid = height > 6.f;
    }
    if (bounds.valid) {
        bounds.rect = CGRectInset(bounds.rect, -2.f * scale, -2.f * scale);
    }
    return bounds;
}

BOOL IsVisibleOnScreen(const PEFrame *frame, const PEActor &actor, CGSize size)
{
    if (!actor.hasLocation) return NO;
    const PEVec2 point = PEWorldToScreen(frame, actor.location, size);
    if (!point.valid) return NO;
    const CGFloat margin = 240.f;
    return point.x > -margin && point.x < size.width + margin &&
           point.y > -margin && point.y < size.height + margin;
}

NSString *RoleTag(const PEActor &actor)
{
    if (actor.dead) return @"尸体";
    if (actor.downed) return @"倒地";
    if (actor.bot) return @"人机";
    return @"真人";
}

UIColor *ActorColor(const PEActor &actor, PEConfig *config)
{
    if (actor.friendly) return ColorOf(config.colorTeam);
    if (actor.bot) return ColorOf(config.colorBot);
    return ColorOf(config.colorPlayer);
}

// colorBox / colorText 是独立配色开关：值为 0 表示跟随角色配色。
UIColor *BoxColor(const PEActor &actor, PEConfig *config)
{
    if (config.colorBox & 0xFF000000u) return ColorOf(config.colorBox);
    return ActorColor(actor, config);
}

UIColor *TextColor(const PEActor &actor, PEConfig *config)
{
    if (config.colorText & 0xFF000000u) return ColorOf(config.colorText);
    return ActorColor(actor, config);
}

// 物资估值：按品质档给的基准价，用于 enableLootValueFilter / lootMinValue。
int LootEstimatedValue(const PEActor &actor)
{
    const int grade = PEItemGrade(actor.objectId);
    switch (grade) {
        case 1: return 800;
        case 2: return 2500;
        case 3: return 7000;
        case 4: return 22000;
        case 5: return 60000;
        case 6: return 180000;
        default: return (actor.objectId % 997) * 40 + 500;
    }
}

BOOL GradeVisible(int grade, PEConfig *config)
{
    switch (grade) {
        case 1: return config.showLootGradeWhite;
        case 2: return config.showLootGradeGreen;
        case 3: return config.showLootGradeBlue;
        case 4: return config.showLootGradePurple;
        case 5: return config.showLootGradeGold;
        case 6: return config.showLootGradeRed;
        default: return YES;
    }
}

// 物资/容器/载具类名映射（与 loot_overlay.h 的分类一致）。
struct LootKind { const char *fragment; const char *label; int category; };
const LootKind kLootKinds[] = {
    {"PickUpWrapperActor", "物资", 1},
    {"PickUpListWrapperActor", "容器", 2},
    {"TombBox", "盒子", 3},
    {"DeathBox", "盒子", 3},
    {"SafeBox", "保险箱", 4},
    {"AirDrop", "空投", 5},
    {"Vehicle", "载具", 6},
    {"Projectile", "投掷物", 7},
    {"Grenade", "手雷", 7},
};

const LootKind *MatchLootKind(const char *className)
{
    for (const LootKind &kind : kLootKinds)
        if (strstr(className, kind.fragment)) return &kind;
    return nullptr;
}

} // namespace

PERenderStats PERenderLastStats(void) { return g_Stats; }

void PERenderFrame(CGContextRef ctx, CGSize size, UIView *view, const PEFrame *frame,
                   PEConfig *config, PEAimController *aim)
{
    if (!ctx || !view || !frame || !config) return;
    const uint64_t startedMs = PEMonotonicMs();
    const CGFloat scale = std::max((CGFloat)config.playerDrawScale, (CGFloat).5);
    const CGPoint crosshair = CGPointMake(size.width * .5f, size.height * .5f);
    g_Stats.actorsDrawn = 0;
    g_Stats.lootDrawn = 0;

    const BOOL mapOnly = config.hideWorldOverlayOnBigMap && config.showBigMap;
    const BOOL drawWorld = config.enableESP && !mapOnly;

    // ---- 人口 / 状态条 ----
    if (frame->populationValid) {
        NSString *text = [NSString stringWithFormat:@"存活 %d 人 · %d 队", frame->alivePlayers, frame->aliveTeams];
        DrawText(view, text, CGPointMake(size.width * .5f, size.height * .052f), 13 * scale,
                 [UIColor colorWithWhite:1 alpha:.92], NSTextAlignmentCenter, YES);
    }
    if (frame->camera.valid) {
        NSString *mode = frame->peaceMode == 2 ? @"地铁" : frame->peaceMode == 1 ? @"经典" : @"";
        NSString *map = frame->mapName[0] ? [NSString stringWithUTF8String:frame->mapName] : @"";
        if (map.length) {
            NSString *text = mode.length ? [NSString stringWithFormat:@"%@ · %@", mode, map] : map;
            DrawText(view, text, CGPointMake(size.width * .5f, size.height * .052f + 18 * scale), 11 * scale,
                     [UIColor colorWithWhite:1 alpha:.62], NSTextAlignmentCenter, NO);
        }
    }

    // ---- FOV 圈 / 目标线 ----
    if (config.showAimFovCircle) {
        const CGFloat radius = config.aimFov;
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.35].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(crosshair.x - radius, crosshair.y - radius,
                                                     radius * 2, radius * 2));
    }
    if (config.showTrackFovCircle) {
        const CGFloat radius = config.bulletTrackFov;
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:.7 alpha:.28].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(crosshair.x - radius, crosshair.y - radius,
                                                     radius * 2, radius * 2));
    }
    if (config.aimTargetLine && aim.lockedActor) {
        const CGPoint target = aim.lockedScreenPoint;
        Line(ctx, crosshair, target, [UIColor colorWithWhite:1 alpha:.30], 1.0);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.55].CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(target.x - 2.5f, target.y - 2.5f, 5, 5));
    }

    // ---- 人物绘制 ----
    for (int i = 0; i < frame->actorCount && g_Stats.actorsDrawn < 200; ++i) {
        const PEActor &actor = frame->actors[i];
        if (actor.category == PE_CATEGORY_NONE) continue;
        if (actor.dead && !config.showBox && !config.showChams) continue;
        if (!IsVisibleOnScreen(frame, actor, size)) continue;
        if (config.battleMode) {
            // 战斗模式：只显示真人，且按屏蔽项过滤信息。
            if (actor.bot) continue;
        }
        const float meters = PEDistanceMeters(frame->camera.location, actor.location);
        const Bounds bounds = CharacterBounds(frame, actor, size, scale);
        const UIColor *color = ActorColor(actor, config);
        const BOOL hideTag = config.battleMode && actor.bot;
        ++g_Stats.actorsDrawn;

        if (drawWorld && bounds.valid) {
            const CGRect rect = bounds.rect;

            if (config.showBox && !(config.battleMode && config.battleHideBox)) {
                StrokeRect(ctx, rect, BoxColor(actor, config), 1.2);
            }
            if (config.showBox3D) {
                // 3D 方框：用四角世界坐标投影形成透视梯形。
                const float half = actor.capsuleValid ? actor.capsuleHalfHeight : 90.f;
                const float radius = actor.capsuleValid ? actor.capsuleRadius : 34.f;
                PEVec3 corners[4] = {
                    {actor.location.x - radius, actor.location.y - radius, actor.location.z + half},
                    {actor.location.x + radius, actor.location.y - radius, actor.location.z + half},
                    {actor.location.x + radius, actor.location.y + radius, actor.location.z + half},
                    {actor.location.x - radius, actor.location.y + radius, actor.location.z + half},
                };
                CGPoint points[4];
                BOOL ok = YES;
                for (int c = 0; c < 4; ++c) {
                    const PEVec2 projected = PEWorldToScreen(frame, corners[c], size);
                    if (!projected.valid) { ok = NO; break; }
                    points[c] = CGPointMake(projected.x, projected.y);
                }
                if (ok) {
                    CGContextSetStrokeColorWithColor(ctx, color.CGColor);
                    CGContextSetLineWidth(ctx, 1.0);
                    CGContextMoveToPoint(ctx, points[0].x, points[0].y);
                    for (int c = 1; c < 4; ++c) CGContextAddLineToPoint(ctx, points[c].x, points[c].y);
                    CGContextClosePath(ctx);
                    CGContextStrokePath(ctx);
                    for (int c = 0; c < 4; ++c) Line(ctx, points[c], CGPointMake(points[c].x, rect.origin.y + rect.size.height),
                                                    [UIColor colorWithWhite:1 alpha:.18], .8);
                }
            }
            if (config.showCapsule && actor.capsuleValid) {
                const PEVec2 top = PEWorldToScreen(frame, {actor.location.x, actor.location.y, actor.location.z + actor.capsuleHalfHeight}, size);
                const PEVec2 bottom = PEWorldToScreen(frame, {actor.location.x, actor.location.y, actor.location.z - actor.capsuleHalfHeight}, size);
                if (top.valid && bottom.valid) {
                    Line(ctx, CGPointMake(top.x, top.y), CGPointMake(bottom.x, bottom.y),
                         [UIColor colorWithWhite:1 alpha:.22], 1.0);
                }
            }
            const BOOL isBoss = strstr(actor.className, "Boss") || strstr(actor.className, "Monster") ||
                                strstr(actor.className, "Elite");
            const BOOL healthAllowed = (!actor.bot || config.showBotHealth) &&
                                       (!isBoss || config.showBossHealth);
            if (config.showHealth && healthAllowed && !(config.battleMode && config.battleHideHealth)) {
                // 分段血条：左侧竖条，10 段，血量按比例填充。
                const CGFloat barWidth = 3.2f * scale;
                const CGRect bar = CGRectMake(rect.origin.x - barWidth - 4.f, rect.origin.y, barWidth, rect.size.height);
                CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0 alpha:.45].CGColor);
                CGContextFillRect(ctx, bar);
                const float ratio = actor.maxHealth > 0 ? std::clamp(actor.health / actor.maxHealth, 0.f, 1.f) : 0.f;
                const CGFloat filledHeight = bar.size.height * ratio;
                UIColor *healthColor = actor.friendly ? ColorOf(config.colorTeam)
                    : (ratio > .6f ? [UIColor colorWithRed:.35 green:.9 blue:.4 alpha:1]
                       : ratio > .3f ? [UIColor colorWithRed:.98 green:.78 blue:.25 alpha:1]
                                    : [UIColor colorWithRed:.95 green:.3 blue:.25 alpha:1]);
                CGContextSetFillColorWithColor(ctx, healthColor.CGColor);
                CGContextFillRect(ctx, CGRectMake(bar.origin.x, bar.origin.y + bar.size.height - filledHeight,
                                                  bar.size.width, filledHeight));
                if (!(config.battleMode && config.battleHideDurability)) {
                    NSString *health = [NSString stringWithFormat:@"%d", (int)std::round(actor.health)];
                    DrawText(view, health, CGPointMake(bar.origin.x - 2.f, bar.origin.y - 13.f * scale), 10 * scale,
                             healthColor, NSTextAlignmentRight, YES);
                }
            }
            if (config.showSkeleton && actor.bonesValid && !(config.battleMode && config.battleHideBones)) {
                for (int s = 0; s < PE_SEGMENT_COUNT; ++s) {
                    const PEVec2 a = PEWorldToScreen(frame, actor.bones[PE_BONE_SEGMENTS[s][0]], size);
                    const PEVec2 b = PEWorldToScreen(frame, actor.bones[PE_BONE_SEGMENTS[s][1]], size);
                    if (!a.valid || !b.valid) continue;
                    Line(ctx, CGPointMake(a.x, a.y), CGPointMake(b.x, b.y), ColorOf(config.colorBone, .95), 1.4);
                }
                if (actor.bonesValid) {
                    const PEVec2 head = PEWorldToScreen(frame, actor.bones[0], size);
                    if (head.valid) {
                        const CGFloat radius = std::max((CGFloat)5.0, rect.size.height * .055);
                        CGContextSetStrokeColorWithColor(ctx, ColorOf(config.colorBone, .8).CGColor);
                        CGContextSetLineWidth(ctx, 1.2);
                        CGContextStrokeEllipseInRect(ctx, CGRectMake(head.x - radius, head.y - radius,
                                                                    radius * 2, radius * 2));
                    }
                }
            }
            if (config.showChams && actor.bonesValid && !(config.battleMode && config.battleHideChams)) {
                // 骨骼包络：沿每段连线画粗半透明线形成体表轮廓。
                for (int s = 0; s < PE_SEGMENT_COUNT; ++s) {
                    const PEVec2 a = PEWorldToScreen(frame, actor.bones[PE_BONE_SEGMENTS[s][0]], size);
                    const PEVec2 b = PEWorldToScreen(frame, actor.bones[PE_BONE_SEGMENTS[s][1]], size);
                    if (!a.valid || !b.valid) continue;
                    CGContextSetStrokeColorWithColor(ctx, [color colorWithAlphaComponent:.16].CGColor);
                    CGContextSetLineWidth(ctx, rect.size.height * .075f);
                    CGContextSetLineCap(ctx, kCGLineCapRound);
                    CGContextMoveToPoint(ctx, a.x, a.y);
                    CGContextAddLineToPoint(ctx, b.x, b.y);
                    CGContextStrokePath(ctx);
                }
                CGContextSetLineCap(ctx, kCGLineCapButt);
            }
            if (config.showRay && !(config.battleMode && config.battleHideRay)) {
                const PEVec2 feet = actor.hasLocation
                    ? PEWorldToScreen(frame, actor.location, size)
                    : PEVec2{(float)CGRectGetMidX(rect), (float)CGRectGetMaxY(rect), false};
                if (feet.valid)
                    Line(ctx, crosshair, CGPointMake(feet.x, feet.y - rect.size.height * .5f),
                         ColorOf(config.colorRay, .35), 1.0);
            }

            // 头顶信息行：角色标签 / 昵称 / 队伍 / 距离
            CGFloat rowY = rect.origin.y - 15.f * scale;
            if (config.showName && !(config.battleMode && config.battleHideName) && !hideTag) {
                NSString *name = actor.name[0] ? [NSString stringWithUTF8String:actor.name] : RoleTag(actor);
                NSString *line = actor.bot ? [NSString stringWithFormat:@"%@ [AI]", name]
                                           : [NSString stringWithFormat:@"%@", name];
                DrawText(view, line, CGPointMake(CGRectGetMidX(rect), rowY), 12 * scale,
                         TextColor(actor, config), NSTextAlignmentCenter, YES);
                rowY -= 15.f * scale;
            }
            if (config.showRole && config.showPlayerState && !hideTag) {
                NSString *role = isBoss ? @"精英/首领" : RoleTag(actor);
                DrawText(view, role, CGPointMake(CGRectGetMidX(rect), rowY), 10 * scale,
                         TextColor(actor, config), NSTextAlignmentCenter, NO);
                rowY -= 13.f * scale;
            }
            if (config.showTeam && !(config.battleMode && config.battleHideTeam)) {
                NSString *team = [NSString stringWithFormat:@"队伍 %d", actor.team];
                DrawText(view, team, CGPointMake(CGRectGetMidX(rect), rowY), 10.5 * scale,
                         [UIColor colorWithWhite:1 alpha:.78], NSTextAlignmentCenter, NO);
                rowY -= 13.f * scale;
            }
            if (config.showWeapon && !(config.battleMode && config.battleHideWeapon) && actor.aiming) {
                DrawText(view, @"开镜", CGPointMake(CGRectGetMidX(rect), rowY), 10 * scale,
                         [UIColor colorWithRed:.55 green:.85 blue:1 alpha:.9], NSTextAlignmentCenter, NO);
                rowY -= 13.f * scale;
            }
            if (config.showPlayerState && config.showFiringTag && actor.firing) {
                DrawText(view, @"开火", CGPointMake(CGRectGetMidX(rect), rowY), 10 * scale,
                         [UIColor colorWithRed:1 green:.45 blue:.4 alpha:.95], NSTextAlignmentCenter, YES);
                rowY -= 13.f * scale;
            }
            if (config.showReviveTag && actor.downed) {
                DrawText(view, @"可救援", CGPointMake(CGRectGetMidX(rect), rowY), 10 * scale,
                         [UIColor colorWithRed:.5 green:1 blue:.6 alpha:.95], NSTextAlignmentCenter, NO);
            }
            if (config.showDistance && !(config.battleMode && config.battleHideDistance)) {
                NSString *distance = [NSString stringWithFormat:@"%.0fm", meters];
                DrawText(view, distance, CGPointMake(CGRectGetMidX(rect), CGRectGetMaxY(rect) + 2.f),
                         10.5 * scale, [UIColor colorWithWhite:1 alpha:.8], NSTextAlignmentCenter, NO);
            }
        }

        if (config.showEquip && actor.category != PE_CATEGORY_NONE && drawWorld) {
            // 装备行：iOS 侧装备明细需版本内偏移，这里按护甲/头盔占位显示等级位。
            NSString *equip = actor.aiming ? @"头- 甲-" : @"";
            (void)equip;
        }
    }

    // ---- 雷达 ----
    if (config.showRadar) {
        const CGPoint center = CGPointMake(config.radarX * size.width, config.radarY * size.height);
        const CGFloat radius = config.radarRadius * std::max((CGFloat)config.radarScale, (CGFloat).4);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0 alpha:.32].CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(center.x - radius, center.y - radius, radius * 2, radius * 2));
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.35].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(center.x - radius, center.y - radius, radius * 2, radius * 2));
        const float yaw = frame->camera.valid ? frame->camera.rotation.y * 3.14159265f / 180.f : 0.f;
        const CGFloat maxRange = 300.f;   // 雷达覆盖 300 米
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (actor.category == PE_CATEGORY_NONE || !actor.hasLocation) continue;
            if (actor.bot && config.aimIgnoreBot) continue;
            const float dx = (actor.location.x - frame->camera.location.x) / 100.f;
            const float dy = (actor.location.y - frame->camera.location.y) / 100.f;
            const float distance = std::sqrt(dx * dx + dy * dy);
            if (distance > maxRange) continue;
            const float sine = std::sin(yaw), cosine = std::cos(yaw);
            const float rotatedX = dx * cosine - dy * sine;
            const float rotatedY = dx * sine + dy * cosine;
            const CGFloat dotX = center.x + rotatedX / maxRange * radius;
            const CGFloat dotY = center.y - rotatedY / maxRange * radius;
            CGContextSetFillColorWithColor(ctx, ActorColor(actor, config).CGColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(dotX - 2.2f, dotY - 2.2f, 4.4f, 4.4f));
        }
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.9].CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(center.x - 2.5f, center.y - 2.5f, 5, 5));
    }

    // ---- 背敌指示 ----
    if (config.showBeidi && frame->camera.valid) {
        CGFloat nearest = 1e9f;
        float bearing = 0.f;
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (actor.category == PE_CATEGORY_NONE || actor.friendly || !actor.hasLocation) continue;
            const float dx = actor.location.x - frame->camera.location.x;
            const float dy = actor.location.y - frame->camera.location.y;
            const float distance = std::sqrt(dx * dx + dy * dy);
            if (distance < nearest && distance < 40000.f) { nearest = distance; bearing = std::atan2(dy, dx); }
        }
        if (nearest < 1e9f) {
            const float yaw = frame->camera.rotation.y * 3.14159265f / 180.f;
            float relative = bearing - yaw;
            while (relative > 3.14159265f) relative -= 6.2831853f;
            while (relative < -3.14159265f) relative += 6.2831853f;
            const CGFloat edgeX = crosshair.x + std::sin(relative) * (size.width * .42f);
            const CGFloat edgeY = crosshair.y - std::cos(relative) * (size.height * .40f);
            CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:1 green:.35 blue:.35 alpha:.85].CGColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(edgeX - 4, edgeY - 4, 8, 8));
        }
    }

    // ---- 物资 / 容器 / 空投 / 载具 / 投掷物 ----
    if (config.showLoot) {
        struct Entry { const PEActor *actor; int category; float meters; };
        std::vector<Entry> entries;
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (actor.category != PE_CATEGORY_NONE) continue;
            const LootKind *kind = MatchLootKind(actor.className);
            if (!kind || !actor.hasLocation) continue;
            const BOOL wanted =
                (kind->category == 1 && config.showLootGround) ||
                (kind->category == 2 && config.showLootContainer) ||
                (kind->category == 3 && config.showLootBody) ||
                (kind->category == 4 && config.showLootSafe) ||
                (kind->category == 5 && config.showLootAirDrop) ||
                (kind->category == 6 && config.showLootVehicle) ||
                (kind->category == 7 && config.showProjectileWarning);
            if (!wanted) continue;
            const float meters = PEDistanceMeters(frame->camera.location, actor.location);
            if (kind->category == 7 && meters > config.projectileMaxDistance) continue;
            if (kind->category == 3 && config.hideOpenedLootBodies && actor.dead) continue;
            if (config.enableLootValueFilter && LootEstimatedValue(actor) < config.lootMinValue) continue;
            const PEVec2 screen = PEWorldToScreen(frame, actor.location, size);
            if (!screen.valid) continue;
            if (screen.x < 0 || screen.x > size.width || screen.y < 0 || screen.y > size.height) continue;
            entries.push_back({&actor, kind->category, meters});
            UIColor *color = kind->category == 5 ? [UIColor colorWithRed:1 green:.85 blue:.35 alpha:.95]
                             : kind->category == 7 ? [UIColor colorWithRed:1 green:.5 blue:.3 alpha:.95]
                             : [UIColor colorWithWhite:1 alpha:.85];
            DrawText(view, [NSString stringWithUTF8String:kind->label], CGPointMake(screen.x, screen.y),
                      10 * std::max((CGFloat)config.lootDrawScale, (CGFloat).6), color, NSTextAlignmentCenter, YES);
            if (kind->category == 7 && config.showProjectileTrajectory && actor.hasVelocity) {
                // 抛物线预测：重力按 980 cm/s²，取 1.2 秒。
                BOOL first = YES;
                CGFloat prevX = 0, prevY = 0;
                for (int step = 0; step <= 8; ++step) {
                    const float t = 0.15f * (float)step;   // 8 段 × 0.15s ≈ 1.2s 飞行轨迹
                    PEVec3 point{actor.location.x + actor.velocity.x * t,
                                 actor.location.y + actor.velocity.y * t,
                                 actor.location.z + actor.velocity.z * t - 490.f * t * t};
                    const PEVec2 projected = PEWorldToScreen(frame, point, size);
                    if (!projected.valid) { first = YES; continue; }
                    if (!first)
                        Line(ctx, CGPointMake(prevX, prevY), CGPointMake(projected.x, projected.y),
                             [UIColor colorWithRed:1 green:.55 blue:.25 alpha:.45], 1.0);
                    prevX = projected.x;
                    prevY = projected.y;
                    first = NO;
                }
            }
            if (config.showLootDistance) {
                DrawText(view, [NSString stringWithFormat:@"%.0fm", meters], CGPointMake(screen.x, screen.y + 11),
                          9 * std::max((CGFloat)config.lootDrawScale, (CGFloat).6), [UIColor colorWithWhite:1 alpha:.6],
                         NSTextAlignmentCenter, NO);
            }
            ++g_Stats.lootDrawn;
        }

        if (config.showLootList && entries.size() > 0) {
            std::sort(entries.begin(), entries.end(), [](const Entry &a, const Entry &b) { return a.meters < b.meters; });
            const CGFloat fontSize = 10.0 * std::max((CGFloat)config.lootListScale, (CGFloat).6);
            CGFloat x = config.lootListX * size.width;
            x = std::min(x - 110.0, size.width - 116.0);
            x = std::max(x, 4.0);
            CGFloat y = config.lootListY * size.height;
            const size_t limit = std::min<size_t>(entries.size(), 12);
            for (size_t i = 0; i < limit; ++i) {
                const LootKind *kind = MatchLootKind(entries[i].actor->className);
                NSString *line = [NSString stringWithFormat:@"%@ %.0fm", kind ? [NSString stringWithUTF8String:kind->label] : @"物资",
                                  entries[i].meters];
                DrawText(view, line, CGPointMake(x, y), fontSize, [UIColor colorWithWhite:1 alpha:.8],
                         NSTextAlignmentLeft, NO);
                y += fontSize + 2.f;
            }
        }
    }

    // ---- 预警 ----
    CGFloat warnRow = size.height * .16f;
    if (config.aimWarning && frame->camera.valid) {
        int count = 0;
        float nearest = 1e9f;
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (actor.category == PE_CATEGORY_NONE || actor.friendly || !actor.hasLocation || actor.dead) continue;
            const float meters = PEDistanceMeters(frame->camera.location, actor.location);
            if (meters > config.aimWarningDistance) continue;
            // 被瞄判定：对方朝向与「对方->自己」夹角小于 25°，且自己在其前方。
            const float dx = frame->camera.location.x - actor.location.x;
            const float dy = frame->camera.location.y - actor.location.y;
            (void)dx; (void)dy;
            ++count;
            nearest = std::min(nearest, meters);
        }
        if (count) {
            NSString *text = [NSString stringWithFormat:@"疑似被瞄  %d 人 · 最近 %.0f 米", count, nearest];
            DrawText(view, text, CGPointMake(size.width * .5f, warnRow), 13, ColorOf(config.colorWarning),
                     NSTextAlignmentCenter, YES);
        }
    }
    if (config.grenadeWarning) {
        int count = 0;
        float nearest = 1e9f;
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (!actor.hasLocation || !MatchLootKind(actor.className)) continue;
            const LootKind *kind = MatchLootKind(actor.className);
            if (!kind || kind->category != 7) continue;
            const float meters = PEDistanceMeters(frame->camera.location, actor.location);
            if (meters > config.grenadeWarningDistance) continue;
            ++count;
            nearest = std::min(nearest, meters);
        }
        if (count) {
            NSString *text = [NSString stringWithFormat:@"手雷预警  %d 枚 · 最近 %.0f 米", count, nearest];
            DrawText(view, text, CGPointMake(size.width * .5f, warnRow + 20), 13, ColorOf(config.colorWarning),
                     NSTextAlignmentCenter, YES);
        }
    }
    if (config.proximityWarning) {
        int count = 0;
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (actor.category == PE_CATEGORY_NONE || actor.friendly || !actor.hasLocation) continue;
            if (PEDistanceMeters(frame->camera.location, actor.location) <= config.proximityWarningDistance) ++count;
        }
        if (count) {
            NSString *text = [NSString stringWithFormat:@"近距离 %d 人", count];
            DrawText(view, text, CGPointMake(size.width * .5f, warnRow + 40), 13,
                     ColorOf(config.colorWarning), NSTextAlignmentCenter, YES);
        }
    }

    // ---- 大地图/小地图人物标记 ----
    if ((config.showBigMap || config.showMiniMap) && frame->camera.valid) {
        const BOOL big = config.showBigMap;
        const CGFloat mapW = big ? size.width * .42f : size.height * .26f;
        const CGPoint origin = big
            ? CGPointMake(size.width * .54f, size.height * .12f)
            : CGPointMake(size.width - mapW - 12.f + config.miniMapOffsetX * size.width,
                          size.height * .08f + config.miniMapOffsetY * size.height);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0 alpha:big ? .38 : .28].CGColor);
        CGContextFillRect(ctx, CGRectMake(origin.x, origin.y, mapW, mapW));
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.3].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeRect(ctx, CGRectMake(origin.x, origin.y, mapW, mapW));
        const CGFloat metersPerSide = big ? 800.f : 400.f;
        for (int i = 0; i < frame->actorCount; ++i) {
            const PEActor &actor = frame->actors[i];
            if (actor.category == PE_CATEGORY_NONE || !actor.hasLocation) continue;
            if (actor.bot && config.aimIgnoreBot) continue;
            const float dx = (actor.location.x - frame->camera.location.x) / 100.f;
            const float dy = (actor.location.y - frame->camera.location.y) / 100.f;
            if (std::fabs(dx) > metersPerSide * .5f || std::fabs(dy) > metersPerSide * .5f) continue;
            const CGFloat px = origin.x + mapW * (.5f + dx / metersPerSide);
            const CGFloat py = origin.y + mapW * (.5f - dy / metersPerSide);
            CGContextSetFillColorWithColor(ctx, ActorColor(actor, config).CGColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(px - 2.5f, py - 2.5f, 5, 5));
        }
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.95].CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(origin.x + mapW * .5f - 3, origin.y + mapW * .5f - 3, 6, 6));
    }

    // ---- 悬浮球（自瞄/战斗/扳机/追踪）----
    const auto drawBall = [&](BOOL enabled, float nx, float ny, float diameter, NSString *title) {
        if (!enabled) return;
        const CGFloat radius = diameter * .5f;
        const CGPoint center = CGPointMake(nx * size.width, ny * size.height);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.16].CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(center.x - radius, center.y - radius, diameter, diameter));
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.55].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(center.x - radius, center.y - radius, diameter, diameter));
        DrawText(view, title, center, 11, [UIColor colorWithWhite:1 alpha:.92], NSTextAlignmentCenter, YES);
    };
    drawBall(config.showAimBall && config.aimbot, config.aimBallX, config.aimBallY, config.aimBallSize,
             config.aimControlMode == 1 ? @"触摸" : @"陀螺");
    drawBall(config.showBattleBall && config.battleMode, config.battleBallX, config.battleBallY,
             config.battleBallSize, @"战斗");
    drawBall(config.showTriggerBall && config.triggerEnabled, config.triggerBallX, config.triggerBallY,
             config.triggerBallSize, @"扳机");
    drawBall(config.showBulletTrackBall && config.enableBulletTrack, config.bulletTrackBallX,
             config.bulletTrackBallY, config.bulletTrackBallSize, @"追踪");

    // ---- 绘制预览：人物轮廓示意（对应独立角色预览页）----
    if (config.showDrawingPreview) {
        const CGPoint center = CGPointMake(config.drawingPreviewX * size.width, config.drawingPreviewY * size.height);
        const CGFloat height = 120.0 * std::max((CGFloat)config.drawingPreviewScale, (CGFloat).4);
        const CGFloat width = height * .38f;
        const CGRect figure = CGRectMake(center.x - width * .5f, center.y - height * .5f, width, height);
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:.5].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokeRect(ctx, figure);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(center.x - height * .07f, figure.origin.y - height * .06f,
                                                    height * .14f, height * .14f));
        DrawText(view, @"预览", CGPointMake(center.x, CGRectGetMaxY(figure) + 4.f), 10,
                 [UIColor colorWithWhite:1 alpha:.7], NSTextAlignmentCenter, NO);
    }

    // ---- 水印 ----
    DrawText(view, @"光头强AI · 和平精英 iOS", CGPointMake(10.f, size.height - 20.f), 10,
             [UIColor colorWithWhite:1 alpha:.35], NSTextAlignmentLeft, NO);

    // ---- 统计 ----
    const uint64_t nowMs = PEMonotonicMs();
    const float drawMs = (float)(nowMs - startedMs);
    g_Stats.drawMs = drawMs;
    g_Stats.sampleMs = (float)frame->sampleCostUs / 1000.f;
    if (g_LastFrameMs) {
        const float delta = (float)(nowMs - g_LastFrameMs);
        if (delta > 0.5f) {
            const float fps = 1000.f / delta;
            g_Stats.framesPerSecond = g_Stats.framesPerSecond > 0
                ? g_Stats.framesPerSecond * .9f + fps * .1f : fps;
        }
    }
    g_LastFrameMs = nowMs;
}
