// PEEngine.h - 和平精英内存读取引擎（iOS 版）。
// 与 jni/include/dfm_engine.h 读取路径一一对应：
//   GWorld -> GameInstance/NetDriver -> PlayerController -> CameraManager/AcknowledgedPawn
//   UWorld -> PersistentLevel + 流送关卡 -> Actors TArray -> STExtraBaseCharacter
// 差异只在驱动层：Android 走 process_vm_readv/LS，iOS 走 PEMRead（进程内 + vm_read）。
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <CoreGraphics/CoreGraphics.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PE_MAX_ACTORS 400
#define PE_BONE_COUNT 21
#define PE_SEGMENT_COUNT 20
#define PE_MAX_BONE_TRANSFORMS 256

typedef struct { float x, y, z; } PEVec3;
typedef struct { float x, y, z; } PERotator;
typedef struct { float x, y; bool valid; } PEVec2;

// 与 engine.h 的 StandardSkeleton 完全一致：21 个语义槽与 20 段连线。
static const int PE_BONE_SEGMENTS[PE_SEGMENT_COUNT][2] = {
    {0, 1}, {1, 2}, {2, 3}, {3, 4}, {4, 5}, {5, 6}, {2, 7}, {7, 8}, {8, 9}, {9, 10},
    {2, 11}, {11, 12}, {12, 13}, {13, 14}, {6, 15}, {15, 16}, {16, 17}, {6, 18}, {18, 19}, {19, 20},
};
static const char *const PE_BONE_NAMES[PE_BONE_COUNT] = {
    "head", "neck_01", "spine_03", "spine_02", "spine_01", "pelvis", "pelvis",
    "clavicle_l", "upperarm_l", "lowerarm_l", "hand_l",
    "clavicle_r", "upperarm_r", "lowerarm_r", "hand_r",
    "thigh_l", "calf_l", "foot_l", "thigh_r", "calf_r", "foot_r",
};

typedef struct {
    PEVec3 location;
    PERotator rotation;
    float fov;
    bool valid;
    float timestamp;
} PECamera;

enum { PE_CATEGORY_NONE = 0, PE_CATEGORY_PLAYER = 1, PE_CATEGORY_BOT = 3 };
enum { PE_POSE_NONE = 0, PE_POSE_STAND = 1, PE_POSE_CROUCH = 2, PE_POSE_PRONE = 3 };

typedef struct {
    uint64_t actor;
    uint64_t mesh;
    uint64_t rootComponent;
    uint64_t actorClass;
    uint32_t objectId;
    int category;              // 0 非人物 / 1 真人 / 3 人机
    int team;
    bool bot, dead, downed, friendly, firing, aiming;
    bool hasLocation, hasVelocity, capsuleValid;
    float health, maxHealth;
    float capsuleHalfHeight, capsuleRadius;
    int pose;
    PEVec3 location, velocity, capsuleLocation;
    char name[64];
    char className[64];
    bool bonesValid;
    PEVec3 bones[PE_BONE_COUNT];
    bool fullBonesValid;
    uint32_t fullBoneCount;
    PEVec3 fullBones[PE_MAX_BONE_TRANSFORMS];
} PEActor;

typedef struct {
    PECamera camera;
    bool matrixValid;
    float matrix[4][4];

    PEActor actors[PE_MAX_ACTORS];
    int actorCount;

    uint64_t uworld;
    uint64_t self;
    int myTeam;
    bool attached;
    char status[128];

    int alivePlayers, aliveTeams;
    bool populationValid;

    char mapName[64];
    PEVec3 worldOrigin;
    bool originValid;
    int peaceMode;             // 0 未知 1 经典 2 地铁

    uint32_t weaponItemId;
    char weaponName[64];
    bool firing, aiming;

    uint32_t frameId;
    uint64_t sampledMs;
    uint64_t sampleCostUs;
} PEFrame;

// 初始化：定位主映像并读取全局地址；成功返回 true。
bool PEAttach(void);
bool PEIsAttached(void);
// 当前主映像基址（等价 Android 的 sjz.libUE4）。
uint64_t PEEngineBase(void);

// 采样一帧。wantBones=true 读取 21 点骨骼；wantFullBones 额外读全部骨骼
// （骨架包络 / 骨骼调试）。actorBudget 控制单帧刷新的角色数，与 Android 的
// RefreshLocalCacheSlice 同思路，避免单帧读爆。
void PESampleFrame(PEFrame *out, bool wantBones, bool wantFullBones, int actorBudget);

// 相机与投影：优先用游戏渲染矩阵，矩阵校验失败退回 POV 投影。
PEVec2 PEWorldToScreen(const PEFrame *frame, PEVec3 world, CGSize screen);
PEVec2 PEWorldToScreenMatrix(PEVec3 world, const float matrix[4][4], CGSize screen);
float PEDistanceMeters(PEVec3 a, PEVec3 b);

// 物品/武器名称：内置常见表 + 配置目录 items.json 覆盖。
void PEItemTableLoad(void);
const char *PEWeaponName(uint32_t itemId, char *buffer, size_t capacity);
const char *PEItemName(uint32_t itemId, char *buffer, size_t capacity);
int PEItemGrade(uint32_t itemId);

// 自机武器/开火/开镜状态。
bool PEReadSelfWeapon(uint32_t *itemId, char *name, size_t capacity, bool *firing, bool *aiming);

const char *PEEngineDiagnostics(void);

#ifdef __cplusplus
}
#endif