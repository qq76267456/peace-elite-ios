// PEOffsets.h - 结构/全局偏移表。
// 与 jni/include/dfm_engine.h 中的 Offset_* 一一对应，改名去掉下划线前缀。
// Android 版把常量写死为和平精英 libUE4.so 的偏移；iOS 的可执行文件布局不同，
// 因此这里做成可持久化表：默认沿用源码数值作为起点，运行时由探测页校准，
// 校准结果写入 ios-offsets.json，下次启动直接使用。
#pragma once

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PEOffsets {
    // ---- 全局（相对主映像 __TEXT 基址）----
    uint64_t gworld;
    uint64_t gnames;
    uint64_t gobjects;
    uint64_t objObjects;
    uint64_t matrixBase;

    // ---- UObject ----
    uint64_t uObjectClass;
    uint64_t uObjectOuter;
    uint64_t uObjectName;
    uint64_t uObjectIndex;
    uint64_t uStructSuper;

    // ---- UWorld / ULevel ----
    uint64_t netDriver;
    uint64_t levels;
    uint64_t persistentLevel;
    uint64_t gameState;
    uint64_t owningGameInstance;
    uint64_t worldOriginLocation;
    uint64_t worldTimeSeconds;
    uint64_t myHud;
    uint64_t aactors;
    uint64_t actorCount;

    // ---- UGameInstance / UPlayer ----
    uint64_t localPlayers;
    uint64_t uPlayerController;
    uint64_t serverConnection;

    // ---- APlayerController ----
    uint64_t acknowledgedPawn;
    uint64_t playerCameraManager;
    uint64_t controlRotation;

    // ---- APlayerCameraManager / FCameraCacheEntry ----
    uint64_t cameraCachePrivate;
    uint64_t cameraPovOffset;   // POV 在 FCameraCacheEntry 内偏移（源码为 0x10）
    uint64_t cameraPovRotation; // Rotation 相对 POV 起点（源码 0x18）
    uint64_t cameraPovFov;      // FOV 相对 POV 起点（源码 0x30）

    // ---- AActor ----
    uint64_t rootComponent;
    uint64_t mesh;
    uint64_t capsuleComponent;
    uint64_t capsuleHalfHeight;
    uint64_t capsuleRadius;

    // ---- USceneComponent ----
    uint64_t relativeLocation;
    uint64_t relativeRotation;
    uint64_t componentToWorld;
    uint64_t translation;

    // ---- USkeletalMeshComponent / USkeletalMesh ----
    uint64_t meshBoneArray;        // CachedComponentSpaceTransforms
    uint64_t meshBoneArrayFallback;
    uint64_t meshBoneStride;       // FTransform 0x30
    uint64_t peaceSkeletalMesh;
    uint64_t refBoneInfo;
    uint64_t refBonePose;
    uint64_t refBoneInfoStride;

    // ---- 和平角色字段 ----
    uint64_t peacePlayerName;
    uint64_t peaceTeamId;
    uint64_t peaceIsAi;
    uint64_t peaceHealth;
    uint64_t peaceHealthMax;
    uint64_t peaceDead;
    uint64_t peaceDying;
    uint64_t peaceAds;
    uint64_t peaceFiring;
    uint64_t peacePose;
    uint64_t peaceRescued;
    uint64_t peaceVelocity;
    uint64_t peacePlayerState;
    uint64_t peaceController;
    uint64_t peaceControlRotation;
    uint64_t peaceActorObjectId;   // UObject::InternalIndex（源码 0xC）

    // ---- 武器 ----
    uint64_t cacheCurWeapon;
    uint64_t weaponId;
    uint64_t currentUsingWeapon;
    uint64_t weaponManager;
    uint64_t shootComponent;
    uint64_t shootEntity;
    uint64_t bulletTrackComponent;
    uint64_t shootEntityBulletSpeed;
    uint64_t weaponFireSpeedModifier;
    uint64_t shootEntityGravityModifier;
    uint64_t bulletTrackRecoil;

    // ---- GameState 计数 ----
    uint64_t gameStateAlivePlayers;
    uint64_t gameStateAliveTeams;

    // ---- 渲染矩阵链 ----
    uint64_t matrixOne;
    uint64_t matrixTwo;

    // ---- 校准标记 ----
    uint32_t calibrated;    // 1 = 已由探测页/JSON 校准
    uint32_t reserved;
} PEOffsets;

extern PEOffsets g_Off;

// 载入 / 保存 ios-offsets.json（位于配置目录）。
void PEOffsetsLoad(void);
bool PEOffsetsSave(void);
void PEOffsetsResetToSourceDefaults(void);

// 探测候选：返回写入 out 的候选数量，report 里是人与可读的诊断行。
typedef struct {
    uint64_t address;      // 候选全局地址（绝对）
    uint64_t value;        // 候选值（解 tag 后）
    int score;             // 校验通过项计数
    char note[96];
} PEOffsetCandidate;

int PEOffsetsProbeGlobals(PEOffsetCandidate *out, int capacity);
// 用候选表校准 GWorld / GNames，成功返回 true 并保存。
bool PEOffsetsApplyCandidate(const PEOffsetCandidate *candidate);
// 校验当前 g_Off 是否能走通 UWorld -> Level -> Actors。
bool PEOffsetsValidateWorld(uint64_t world);
// 校验当前 g_Off 的 GNames 是否可用（索引 0 必须解析为 "None"）。
bool PEOffsetsValidateNames(uint64_t tableAddress);

// 供菜单显示的最近一次探测诊断文本。
const char *PEOffsetsDiagnostics(void);

#ifdef __cplusplus
}
#endif
