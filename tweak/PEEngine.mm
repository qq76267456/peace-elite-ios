// PEEngine.mm - iOS 版和平精英内存引擎实现。
#import "PEEngine.h"
#import "PEMemory.h"
#import "PEOffsets.h"
#import "PECompat.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

PEImage g_Image{};
uint64_t g_UE4Base = 0;
std::string g_Diagnostics = "未连接";

struct ActorSlot {
    PEActor actor{};
    uint64_t refreshedAtMs = 0;
};

std::mutex g_CacheMutex;
std::vector<ActorSlot> g_Slots;
uint64_t g_CacheWorld = 0;
uint64_t g_LastFullScanMs = 0;
size_t g_RefreshCursor = 0;

struct BoneMapCache {
    std::array<int, PE_BONE_COUNT> slots{};
    bool complete = false;
    uint64_t infoData = 0, poseData = 0;
};
std::mutex g_BoneMapMutex;
std::unordered_map<uint64_t, BoneMapCache> g_BoneMaps;

std::mutex g_NameMutex;
std::unordered_map<uint64_t, std::string> g_ClassNames;
std::unordered_map<uint32_t, std::string> g_NameIndex;

struct ArrayHeader { uint64_t data = 0; int32_t num = 0; int32_t max = 0; };
struct Matrix4 { float m[4][4]; };
struct Transform {
    float rotation[4];
    float translation[3];
    float pad0;
    float scale[3];
    float pad1;
};

constexpr uint32_t kNameIndexLimit = 16384u * 8192u;

bool Finite(float value) { return std::isfinite(value); }
bool Finite(const PEVec3 &value) { return Finite(value.x) && Finite(value.y) && Finite(value.z); }

std::string ResolveFName(uint32_t index)
{
    if (!g_UE4Base || index >= kNameIndexLimit) return {};
    {
        std::lock_guard<std::mutex> lock(g_NameMutex);
        auto cached = g_NameIndex.find(index);
        if (cached != g_NameIndex.end()) return cached->second;
    }
    const uint64_t table = PEMReadPointer(g_UE4Base + g_Off.gnames);
    if (!table) return {};
    const uint64_t chunk = PEMReadPointer(table + (uint64_t)(index / 16384u) * 8);
    if (!chunk) return {};
    const uint64_t entry = PEMReadPointer(chunk + (uint64_t)(index % 16384u) * 8);
    if (!entry) return {};

    uint16_t header = 0;
    if (PEMRead(entry, &header, sizeof(header)) != (int)sizeof(header)) return {};
    const bool wide = (header & 1u) == 0;
    std::string result;
    if (wide) {
        for (int i = 0; i < 120; ++i) {
            uint16_t code = 0;
            if (PEMRead(entry + 0xC + (uint64_t)i * 2, &code, sizeof(code)) != (int)sizeof(code)) break;
            if (!code) break;
            if (code < 0x80) result.push_back((char)code);
            else if (code < 0x800) {
                result.push_back((char)(0xC0 | (code >> 6)));
                result.push_back((char)(0x80 | (code & 0x3F)));
            } else {
                result.push_back((char)(0xE0 | (code >> 12)));
                result.push_back((char)(0x80 | ((code >> 6) & 0x3F)));
                result.push_back((char)(0x80 | (code & 0x3F)));
            }
        }
    } else {
        char narrow[128]{};
        if (PEMRead(entry + 0xC, narrow, sizeof(narrow)) != (int)sizeof(narrow)) return {};
        narrow[sizeof(narrow) - 1] = 0;
        result = narrow;
    }
    if (!result.empty()) {
        std::lock_guard<std::mutex> lock(g_NameMutex);
        if (g_NameIndex.size() > 32768) g_NameIndex.clear();
        g_NameIndex[index] = result;
    }
    return result;
}

std::string ClassName(uint64_t actorClass)
{
    if (!PEMValidPointer(actorClass)) return {};
    {
        std::lock_guard<std::mutex> lock(g_NameMutex);
        auto cached = g_ClassNames.find(actorClass);
        if (cached != g_ClassNames.end()) return cached->second;
    }
    const uint32_t nameIndex = PEMReadU32(actorClass + g_Off.uObjectName);
    const std::string name = ResolveFName(nameIndex);
    if (!name.empty()) {
        std::lock_guard<std::mutex> lock(g_NameMutex);
        if (g_ClassNames.size() > 8192) g_ClassNames.clear();
        g_ClassNames[actorClass] = name;
    }
    return name;
}

bool ObjectIs(uint64_t object, const char *fragment)
{
    if (!PEMValidPointer(object)) return false;
    const std::string name = ClassName(PEMReadPointer(object + g_Off.uObjectClass));
    return name.find(fragment) != std::string::npos;
}

bool ReadTransform(uint64_t address, Transform &out)
{
    if (PEMRead(address, &out, sizeof(out)) != (int)sizeof(out)) return false;
    for (float value : out.rotation) if (!Finite(value)) return false;
    for (float value : out.translation) if (!Finite(value)) return false;
    for (float value : out.scale) if (!Finite(value)) return false;
    for (float value : out.scale) if (std::fabs(value) < .0001f || std::fabs(value) > 10000.f) return false;
    return true;
}

void TransformMatrix(const Transform &transform, Matrix4 &out)
{
    const float x = transform.rotation[0], y = transform.rotation[1];
    const float z = transform.rotation[2], w = transform.rotation[3];
    const float sx = transform.scale[0], sy = transform.scale[1], sz = transform.scale[2];
    const float xx = x * x, yy = y * y, zz = z * z;
    const float xy = x * y, xz = x * z, yz = y * z;
    const float wx = w * x, wy = w * y, wz = w * z;
    out.m[0][0] = (1.f - 2.f * (yy + zz)) * sx;
    out.m[0][1] = (2.f * (xy - wz)) * sx;
    out.m[0][2] = (2.f * (xz + wy)) * sx;
    out.m[0][3] = 0.f;
    out.m[1][0] = (2.f * (xy + wz)) * sy;
    out.m[1][1] = (1.f - 2.f * (xx + zz)) * sy;
    out.m[1][2] = (2.f * (yz - wx)) * sy;
    out.m[1][3] = 0.f;
    out.m[2][0] = (2.f * (xz - wy)) * sz;
    out.m[2][1] = (2.f * (yz + wx)) * sz;
    out.m[2][2] = (1.f - 2.f * (xx + yy)) * sz;
    out.m[2][3] = 0.f;
    out.m[3][0] = transform.translation[0];
    out.m[3][1] = transform.translation[1];
    out.m[3][2] = transform.translation[2];
    out.m[3][3] = 1.f;
}

PEVec3 ApplyMatrix(const Matrix4 &matrix, const PEVec3 &v)
{
    return {
        matrix.m[3][0] + v.x * matrix.m[0][0] + v.y * matrix.m[1][0] + v.z * matrix.m[2][0],
        matrix.m[3][1] + v.x * matrix.m[0][1] + v.y * matrix.m[1][1] + v.z * matrix.m[2][1],
        matrix.m[3][2] + v.x * matrix.m[0][2] + v.y * matrix.m[1][2] + v.z * matrix.m[2][2],
    };
}

bool ReadArrayHeader(uint64_t base, uint64_t fieldOffset, ArrayHeader &header)
{
    if (PEMRead(base + fieldOffset, &header, sizeof(header)) != (int)sizeof(header)) return false;
    header.data = PEMUntag(header.data);
    if (!PEMValidPointer(header.data) || header.num <= 0 || header.num > 4096 ||
        header.max < header.num || header.max > 65536) return false;
    return true;
}

// 参考骨架名称 -> 21 个语义槽。与 dfm_engine.h GetReferenceSkeleton 同逻辑。
bool BuildBoneMap(uint64_t mesh, BoneMapCache &out)
{
    const uint64_t asset = PEMReadPointer(mesh + g_Off.peaceSkeletalMesh);
    if (!asset) return false;
    ArrayHeader info{}, pose{};
    if (!ReadArrayHeader(asset, g_Off.refBoneInfo, info)) return false;
    if (!ReadArrayHeader(asset, g_Off.refBonePose, pose)) return false;
    if (pose.num != info.num || info.num > 1024) return false;

    const size_t count = (size_t)info.num;
    const size_t stride = (size_t)std::max<uint64_t>(g_Off.refBoneInfoStride, 8);
    std::vector<uint8_t> raw(count * stride);
    if (PEMRead(info.data, raw.data(), raw.size()) != (int)raw.size()) return false;

    out.slots.fill(-1);
    for (size_t i = 0; i < count; ++i) {
        uint32_t nameIndex = 0;
        memcpy(&nameIndex, raw.data() + i * stride, sizeof(nameIndex));
        const std::string name = ResolveFName(nameIndex);
        if (name.empty()) return false;
        for (int slot = 0; slot < PE_BONE_COUNT; ++slot)
            if (out.slots[slot] < 0 && name == PE_BONE_NAMES[slot]) out.slots[slot] = (int)i;
    }
    out.infoData = info.data;
    out.poseData = pose.data;
    out.complete = std::all_of(out.slots.begin(), out.slots.end(), [](int slot) { return slot >= 0; });
    return out.complete;
}

bool ReadStandardBones(uint64_t mesh, PEActor &actor)
{
    BoneMapCache map{};
    {
        std::lock_guard<std::mutex> lock(g_BoneMapMutex);
        auto found = g_BoneMaps.find(mesh);
        if (found != g_BoneMaps.end() && found->second.complete) map = found->second;
    }
    if (!map.complete) {
        if (!BuildBoneMap(mesh, map)) return false;
        std::lock_guard<std::mutex> lock(g_BoneMapMutex);
        if (g_BoneMaps.size() >= 256) g_BoneMaps.clear();
        g_BoneMaps[mesh] = map;
    }
    ArrayHeader header{};
    if (!ReadArrayHeader(mesh, g_Off.meshBoneArray, header)) {
        if (!ReadArrayHeader(mesh, g_Off.meshBoneArrayFallback, header)) return false;
    }
    const int highest = *std::max_element(map.slots.begin(), map.slots.end());
    if (highest >= header.num) return false;

    const size_t stride = (size_t)std::max<uint64_t>(g_Off.meshBoneStride, 0x30);
    std::vector<uint8_t> raw((size_t)(highest + 1) * stride);
    if (PEMRead(header.data, raw.data(), raw.size()) != (int)raw.size()) return false;

    Transform placement{};
    if (!ReadTransform(mesh + g_Off.componentToWorld, placement)) return false;
    Matrix4 matrix{};
    TransformMatrix(placement, matrix);
    for (int slot = 0; slot < PE_BONE_COUNT; ++slot) {
        Transform bone{};
        memcpy(&bone, raw.data() + (size_t)map.slots[slot] * stride, sizeof(Transform));
        if (!Finite(bone.translation[0]) || !Finite(bone.translation[1]) || !Finite(bone.translation[2])) return false;
        actor.bones[slot] = ApplyMatrix(matrix, {bone.translation[0], bone.translation[1], bone.translation[2]});
    }
    actor.bonesValid = true;
    return true;
}

bool ReadFullBones(uint64_t mesh, PEActor &actor)
{
    ArrayHeader header{};
    if (!ReadArrayHeader(mesh, g_Off.meshBoneArray, header)) return false;
    const size_t count = std::min<size_t>((size_t)header.num, PE_MAX_BONE_TRANSFORMS);
    const size_t stride = (size_t)std::max<uint64_t>(g_Off.meshBoneStride, 0x30);
    std::vector<uint8_t> raw(count * stride);
    if (PEMRead(header.data, raw.data(), raw.size()) != (int)raw.size()) return false;
    Transform placement{};
    if (!ReadTransform(mesh + g_Off.componentToWorld, placement)) return false;
    Matrix4 matrix{};
    TransformMatrix(placement, matrix);
    actor.fullBoneCount = (uint32_t)count;
    for (size_t i = 0; i < count; ++i) {
        Transform bone{};
        memcpy(&bone, raw.data() + i * stride, sizeof(Transform));
        if (!Finite(bone.translation[0])) return false;
        actor.fullBones[i] = ApplyMatrix(matrix, {bone.translation[0], bone.translation[1], bone.translation[2]});
    }
    actor.fullBonesValid = count > 0;
    return actor.fullBonesValid;
}

bool ReadCharacterState(uint64_t actorAddress, PEActor &out, uint64_t rootComponent)
{
    int32_t team = 0;
    uint8_t ai = 0, dead = 0, dying = 0, ads = 0, firing = 0, pose = 10, rescued = 0;
    float health = 0.f, maximum = 0.f;
    if (PEMRead(actorAddress + g_Off.peaceTeamId, &team, 4) != 4) return false;
    if (PEMRead(actorAddress + g_Off.peaceIsAi, &ai, 1) != 1) return false;
    if (PEMRead(actorAddress + g_Off.peaceHealth, &health, 4) != 4) return false;
    if (PEMRead(actorAddress + g_Off.peaceHealthMax, &maximum, 4) != 4) return false;
    if (PEMRead(actorAddress + g_Off.peaceDead, &dead, 1) != 1) return false;
    if (PEMRead(actorAddress + g_Off.peaceDying, &dying, 1) != 1) return false;
    if (PEMRead(actorAddress + g_Off.peaceAds, &ads, 1) != 1) return false;
    if (PEMRead(actorAddress + g_Off.peaceFiring, &firing, 1) != 1) return false;
    if (ai > 1 || ads > 1 || firing > 1 || !Finite(health) || !Finite(maximum) ||
        maximum <= 0.f || maximum > 100000.f || health < 0.f || health > maximum + .01f) return false;

    out.team = team;
    out.bot = ai != 0;
    out.category = out.bot ? PE_CATEGORY_BOT : PE_CATEGORY_PLAYER;
    out.dead = (dead & 1u) != 0;
    out.downed = !out.dead && (dying & 1u) != 0;
    out.health = health;
    out.maxHealth = maximum;
    out.firing = firing != 0;
    out.aiming = ads != 0;
    out.pose = PE_POSE_NONE;

    if (PEMRead(actorAddress + g_Off.peacePose, &pose, 1) == 1) {
        switch (pose) {
            case 0: case 3: out.pose = PE_POSE_STAND; break;
            case 1: case 4: out.pose = PE_POSE_CROUCH; break;
            case 2: case 5: out.pose = PE_POSE_PRONE; break;
            default: break;
        }
    }
    if (PEMRead(actorAddress + g_Off.peaceRescued, &rescued, 1) == 1 && rescued == 1) out.downed = true;

    if (rootComponent) {
        PEVec3 location{};
        if (PEMRead(rootComponent + g_Off.translation, &location, sizeof(location)) == (int)sizeof(location) &&
            Finite(location)) {
            out.location = location;
            out.capsuleLocation = location;
            out.hasLocation = true;
        }
        PEVec3 velocity{};
        if (PEMRead(rootComponent + g_Off.peaceVelocity, &velocity, sizeof(velocity)) == (int)sizeof(velocity) &&
            Finite(velocity)) {
            out.velocity = velocity;
            out.hasVelocity = true;
        }
    }
    return true;
}

void RefreshActor(PEFrame &frame, uint64_t actorAddress)
{
    PEActor &actor = frame.actors[frame.actorCount];
    actor = PEActor{};
    actor.actor = actorAddress;
    actor.actorClass = PEMReadPointer(actorAddress + g_Off.uObjectClass);
    const std::string className = ClassName(actor.actorClass);
    snprintf(actor.className, sizeof(actor.className), "%s", className.c_str());
    actor.objectId = PEMReadU32(actorAddress + g_Off.peaceActorObjectId);
    actor.rootComponent = PEMReadPointer(actorAddress + g_Off.rootComponent);

    if (className.find("STExtraBaseCharacter") == std::string::npos) {
        actor.category = PE_CATEGORY_NONE;
        if (actor.rootComponent) {
            PEVec3 location{};
            if (PEMRead(actor.rootComponent + g_Off.translation, &location, sizeof(location)) == (int)sizeof(location) &&
                Finite(location)) {
                actor.location = location;
                actor.hasLocation = true;
            }
        }
        ++frame.actorCount;
        return;
    }

    actor.mesh = PEMReadPointer(actorAddress + g_Off.mesh);
    if (!ReadCharacterState(actorAddress, actor, actor.rootComponent)) {
        actor.category = PE_CATEGORY_NONE;
        actor.dead = true;
        ++frame.actorCount;
        return;
    }
    PEMReadFString(actorAddress + g_Off.peacePlayerName, actor.name, sizeof(actor.name));
    if (actor.rootComponent) {
        const uint64_t capsule = PEMReadPointer(actorAddress + g_Off.capsuleComponent);
        float dimensions[2]{};
        if (capsule &&
            PEMRead(capsule + g_Off.capsuleHalfHeight, dimensions, sizeof(dimensions)) == (int)sizeof(dimensions) &&
            Finite(dimensions[0]) && Finite(dimensions[1]) &&
            dimensions[0] >= 20.f && dimensions[0] <= 150.f &&
            dimensions[1] > 5.f && dimensions[1] <= dimensions[0]) {
            actor.capsuleHalfHeight = dimensions[0];
            actor.capsuleRadius = dimensions[1];
            actor.capsuleValid = true;
        }
    }
    ++frame.actorCount;
}

bool EnumerateWorldActors(uint64_t world, std::vector<uint64_t> &actors)
{
    actors.clear();
    const uint64_t level = PEMReadPointer(world + g_Off.persistentLevel);
    if (!level) return false;

    const auto appendLevel = [&](uint64_t levelAddress) {
        ArrayHeader header{};
        if (PEMRead(levelAddress + g_Off.aactors, &header, sizeof(header)) != (int)sizeof(header)) return;
        header.data = PEMUntag(header.data);
        if (!PEMValidPointer(header.data) || header.num <= 0 || header.num > 200000 ||
            header.max < header.num || header.max > 400000) return;
        std::vector<uint64_t> raw((size_t)header.num);
        if (PEMRead(header.data, raw.data(), raw.size() * 8) != (int)(raw.size() * 8)) return;
        for (uint64_t value : raw) {
            const uint64_t actor = PEMUntag(value);
            if (PEMValidPointer(actor) && actors.size() < 65536) actors.push_back(actor);
        }
    };
    appendLevel(level);

    // 流送关卡：容器/物资挂在 Levels 数组里，只枚举 PersistentLevel 会漏。
    ArrayHeader levels{};
    if (PEMRead(world + g_Off.levels, &levels, sizeof(levels)) == (int)sizeof(levels)) {
        levels.data = PEMUntag(levels.data);
        if (PEMValidPointer(levels.data) && levels.num > 0 && levels.num <= 2048 && levels.max >= levels.num) {
            std::vector<uint64_t> list((size_t)levels.num);
            if (PEMRead(levels.data, list.data(), list.size() * 8) == (int)(list.size() * 8)) {
                std::vector<uint64_t> seen(actors.begin(), actors.end());
                for (uint64_t entry : list) {
                    const uint64_t streaming = PEMUntag(entry);
                    if (!PEMValidPointer(streaming) || streaming == level) continue;
                    if (std::find(seen.begin(), seen.end(), streaming) != seen.end()) continue;
                    seen.push_back(streaming);
                    appendLevel(streaming);
                }
            }
        }
    }
    std::sort(actors.begin(), actors.end());
    actors.erase(std::unique(actors.begin(), actors.end()), actors.end());
    return !actors.empty();
}

bool ReadCamera(uint64_t controller, PECamera &camera)
{
    camera = PECamera{};
    if (!controller) return false;
    const uint64_t manager = PEMReadPointer(controller + g_Off.playerCameraManager);
    if (!manager) return false;
    if (PEMReadPointer(manager + 0x5D0) != controller) return false;

    // FCameraCacheEntry：+0 时间戳，POV 起点 +0x10，POV 内 Rotation +0x18、FOV +0x30。
    std::array<uint8_t, 0x54> bytes{};
    if (PEMRead(manager + g_Off.cameraCachePrivate, bytes.data(), bytes.size()) != (int)bytes.size()) return false;
    float stamp = 0.f, stampAfter = 0.f;
    memcpy(&stamp, bytes.data(), sizeof(stamp));
    if (!Finite(stamp) || stamp <= 0.f) return false;
    if (PEMRead(manager + g_Off.cameraCachePrivate, &stampAfter, sizeof(stampAfter)) != (int)sizeof(stampAfter) ||
        stampAfter != stamp) return false;

    const size_t pov = (size_t)g_Off.cameraPovOffset;
    PEVec3 location{};
    PERotator rotation{};
    float fov = 0.f;
    if (pov + 0x40 > bytes.size()) return false;
    memcpy(&location, bytes.data() + pov, sizeof(location));
    memcpy(&rotation, bytes.data() + pov + (size_t)g_Off.cameraPovRotation, sizeof(rotation));
    memcpy(&fov, bytes.data() + pov + (size_t)g_Off.cameraPovFov, sizeof(fov));
    if (!Finite(location) || !Finite(rotation.x) || !Finite(rotation.y) || !Finite(rotation.z) ||
        !Finite(fov) || fov < 1.f || fov > 179.f) return false;
    camera.location = location;
    camera.rotation = rotation;
    camera.fov = fov;
    camera.timestamp = stamp;
    camera.valid = true;
    return true;
}

bool ReadViewProjection(const PECamera &camera, Matrix4 &out)
{
    if (!g_UE4Base) return false;
    const uint64_t root = PEMReadPointer(g_UE4Base + g_Off.matrixBase);
    if (!root) return false;
    const uint64_t middle = PEMReadPointer(root + g_Off.matrixOne);
    if (!middle) return false;
    Matrix4 value{};
    if (PEMRead(middle + g_Off.matrixTwo, &value, sizeof(value)) != (int)sizeof(value)) return false;
    for (int row = 0; row < 4; ++row)
        for (int column = 0; column < 4; ++column)
            if (!Finite(value.m[row][column])) return false;

    const PEVec3 x{value.m[0][0], value.m[1][0], value.m[2][0]};
    const PEVec3 y{value.m[0][1], value.m[1][1], value.m[2][1]};
    const PEVec3 w{value.m[0][3], value.m[1][3], value.m[2][3]};
    const auto dot = [](PEVec3 a, PEVec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; };
    const float xx = dot(x, x), yy = dot(y, y), ww = dot(w, w);
    if (xx < .0001f || xx > 10000.f || yy < .0001f || yy > 10000.f || ww < .8f || ww > 1.2f) return false;
    if (std::fabs(dot(x, w)) > .05f * std::sqrt(xx * ww)) return false;
    if (std::fabs(dot(y, w)) > .05f * std::sqrt(yy * ww)) return false;
    if (std::fabs(dot(x, y)) > .05f * std::sqrt(xx * yy)) return false;

    const float radians = .017453292519943295f;
    const float pitch = camera.rotation.x * radians, yaw = camera.rotation.y * radians;
    const PEVec3 forward{std::cos(pitch) * std::cos(yaw), std::cos(pitch) * std::sin(yaw), std::sin(pitch)};
    if (dot(forward, w) / std::sqrt(ww) < .9f) return false;
    const float expected = 1.f / std::tan(camera.fov * radians * .5f);
    if (std::sqrt(xx) < expected * .6f || std::sqrt(xx) > expected * 1.5f) return false;
    out = value;
    return true;
}

uint64_t FindPlayerController(uint64_t world)
{
    const uint64_t netDriver = PEMReadPointer(world + g_Off.netDriver);
    if (netDriver) {
        const uint64_t connection = PEMReadPointer(netDriver + g_Off.serverConnection);
        if (connection) {
            const uint64_t controller = PEMReadPointer(connection + g_Off.uPlayerController);
            if (controller) return controller;
        }
    }
    const uint64_t gameInstance = PEMReadPointer(world + g_Off.owningGameInstance);
    if (!gameInstance) return 0;
    ArrayHeader players{};
    if (PEMRead(gameInstance + g_Off.localPlayers, &players, sizeof(players)) != (int)sizeof(players)) return 0;
    players.data = PEMUntag(players.data);
    if (!PEMValidPointer(players.data) || players.num < 1 || players.num > 8) return 0;
    const uint64_t localPlayer = PEMReadPointer(players.data);
    if (!localPlayer) return 0;
    return PEMReadPointer(localPlayer + g_Off.uPlayerController);
}

// ---------------- 物品/武器名称表 ----------------
struct ItemInfo { const char *name; int grade; };
std::mutex g_ItemMutex;
std::map<uint32_t, ItemInfo> g_Items;
bool g_ItemsLoaded = false;

const char *GradeName(int grade)
{
    switch (grade) {
        case 1: return "白";
        case 2: return "绿";
        case 3: return "蓝";
        case 4: return "紫";
        case 5: return "金";
        case 6: return "红";
        default: return "?";
    }
}

} // namespace

uint64_t PEEngineBase(void) { return g_UE4Base; }
const char *PEEngineDiagnostics(void) { return g_Diagnostics.c_str(); }

void PEItemTableLoad(void)
{
    std::lock_guard<std::mutex> lock(g_ItemMutex);
    if (g_ItemsLoaded) return;
    g_ItemsLoaded = true;
    // 内置常见枪械/物资 ID（和平精英物品 ID 会随版本变化，可在 items.json 覆盖）。
    const struct { uint32_t id; const char *name; int grade; } builtin[] = {
        {101001, "AKM", 4}, {101002, "M16A4", 3}, {101003, "SCAR-L", 4}, {101004, "M416", 4},
        {101005, "GROZA", 5}, {101006, "AUG", 5}, {101007, "QBZ", 4}, {101008, "M762", 4},
        {101009, "G36C", 4}, {101010, "Honey Badger", 5}, {102001, "UZI", 2}, {102002, "UMP45", 3},
        {102003, "Vector", 4}, {102004, "Thompson", 2}, {103001, "Kar98K", 4}, {103002, "M24", 5},
        {103003, "AWM", 6}, {103004, "SKS", 3}, {103005, "Mini14", 3}, {103006, "Mk14", 5},
        {104001, "S686", 2}, {104002, "S1897", 2}, {104003, "S12K", 3}, {105001, "M249", 6},
        {105002, "DP-28", 3}, {201001, "手枪", 1}, {301001, "头盔", 2}, {301002, "防弹衣", 2},
        {401001, "急救包", 3}, {401002, "医疗箱", 4}, {401003, "能量饮料", 2}, {401004, "止痛药", 3},
        {501001, "手雷", 3}, {501002, "烟雾弹", 2}, {501003, "燃烧瓶", 2}, {501004, "震爆弹", 2},
        {601001, "6倍镜", 4}, {601002, "4倍镜", 3}, {601003, "8倍镜", 5},
    };
    for (const auto &entry : builtin) g_Items[entry.id] = {entry.name, entry.grade};

    // items.json 覆盖表：{"1001001": {"name": "AKM", "grade": 4}, ...}
    NSString *path = PEPathInPreferences(@"items.json");
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data) {
        NSDictionary *dictionary = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([dictionary isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in dictionary) {
                const uint32_t itemId = (uint32_t)key.longLongValue;
                NSDictionary *value = dictionary[key];
                if (!itemId || ![value isKindOfClass:[NSDictionary class]]) continue;
                NSString *name = value[@"name"];
                NSNumber *grade = value[@"grade"];
                if (name.length) {
                    static std::vector<std::string> storage;
                    storage.push_back(name.UTF8String);
                    g_Items[itemId] = {storage.back().c_str(), grade ? grade.intValue : 0};
                }
            }
            PELog("[物品] items.json 覆盖 %lu 项", (unsigned long)dictionary.count);
        }
    }
}

const char *PEItemName(uint32_t itemId, char *buffer, size_t capacity)
{
    if (!buffer || capacity < 2) return "";
    PEItemTableLoad();
    {
        std::lock_guard<std::mutex> lock(g_ItemMutex);
        auto found = g_Items.find(itemId);
        if (found != g_Items.end()) {
            snprintf(buffer, capacity, "%s", found->second.name);
            return buffer;
        }
    }
    snprintf(buffer, capacity, "物品#%u", itemId);
    return buffer;
}

const char *PEWeaponName(uint32_t itemId, char *buffer, size_t capacity)
{
    const char *name = PEItemName(itemId, buffer, capacity);
    if (strncmp(name, "物品#", strlen("物品#")) == 0) {
        // 未收录时用十六进制 ID，方便对照版本物品表补录。
        snprintf(buffer, capacity, "武器#%X", itemId);
    }
    return buffer;
}

int PEItemGrade(uint32_t itemId)
{
    PEItemTableLoad();
    std::lock_guard<std::mutex> lock(g_ItemMutex);
    auto found = g_Items.find(itemId);
    return found == g_Items.end() ? 0 : found->second.grade;
}

bool PEAttach(void)
{
    if (!PEImageMain(&g_Image)) {
        g_Diagnostics = "主映像定位失败";
        return false;
    }
    g_UE4Base = g_Image.base;
    {
        std::lock_guard<std::mutex> lock(g_NameMutex);
        g_ClassNames.clear();
        g_NameIndex.clear();
    }
    {
        std::lock_guard<std::mutex> lock(g_BoneMapMutex);
        g_BoneMaps.clear();
    }
    PEOffsetsLoad();
    const uint64_t world = PEMUntag(PEMReadU64(g_UE4Base + g_Off.gworld));
    if (!PEMValidPointer(world)) {
        char text[192];
        snprintf(text, sizeof(text), "GWorld 无效（读到 0x%llX，请在偏移页校准）", (unsigned long long)world);
        g_Diagnostics = text;
        PELog("[引擎] %s", text);
        return false;
    }
    if (!PEOffsetsValidateWorld(world)) {
        g_Diagnostics = "UWorld 校验失败（Level/Actors 不自洽，请在偏移页校准）";
        PELog("[引擎] %s UWorld=0x%llX", g_Diagnostics.c_str(), (unsigned long long)world);
        return false;
    }
    char text[176];
    snprintf(text, sizeof(text), "已连接 UWorld=0x%llX 基址=0x%llX",
             (unsigned long long)world, (unsigned long long)g_UE4Base);
    g_Diagnostics = text;
    PELog("[引擎] %s", text);
    return true;
}

bool PEIsAttached(void)
{
    if (!g_UE4Base) return false;
    return PEOffsetsValidateWorld(PEMUntag(PEMReadU64(g_UE4Base + g_Off.gworld)));
}

void PESampleFrame(PEFrame *out, bool wantBones, bool wantFullBones, int actorBudget)
{
    if (!out) return;
    const uint64_t started = PEMonotonicMs();
    *out = PEFrame{};
    out->sampledMs = started;
    out->frameId = (uint32_t)(started & 0xFFFFFFFFu);

    if (!g_UE4Base && !PEAttach()) {
        snprintf(out->status, sizeof(out->status), "%s", g_Diagnostics.c_str());
        return;
    }
    const uint64_t world = PEMUntag(PEMReadU64(g_UE4Base + g_Off.gworld));
    if (!PEMValidPointer(world)) {
        snprintf(out->status, sizeof(out->status), "未找到 UWorld，请到偏移页校准 GWorld");
        return;
    }
    out->uworld = world;

    const uint64_t controller = FindPlayerController(world);
    out->self = controller ? PEMReadPointer(controller + g_Off.acknowledgedPawn) : 0;
    ReadCamera(controller, out->camera);
    if (out->camera.valid) {
        Matrix4 matrix{};
        if (ReadViewProjection(out->camera, matrix)) {
            memcpy(out->matrix, &matrix, sizeof(out->matrix));
            out->matrixValid = true;
        }
    }

    const uint32_t worldNameIndex = PEMReadU32(world + g_Off.uObjectName);
    snprintf(out->mapName, sizeof(out->mapName), "%s", ResolveFName(worldNameIndex).c_str());
    int32_t origin[3]{};
    if (PEMRead(world + g_Off.worldOriginLocation, origin, sizeof(origin)) == (int)sizeof(origin)) {
        out->worldOrigin = {(float)origin[0], (float)origin[1], (float)origin[2]};
        out->originValid = true;
    }
    const uint64_t gameState = PEMReadPointer(world + g_Off.gameState);
    if (gameState) {
        if (ObjectIs(gameState, "EscapeGameState")) out->peaceMode = 2;
        else if (out->peaceMode == 0) out->peaceMode = 1;
        int32_t alive = -1, teams = -1;
        if (PEMRead(gameState + g_Off.gameStateAlivePlayers, &alive, 4) == 4 &&
            PEMRead(gameState + g_Off.gameStateAliveTeams, &teams, 4) == 4 &&
            alive >= 0 && alive <= 65535 && teams >= 0 && teams <= alive) {
            out->alivePlayers = alive;
            out->aliveTeams = teams;
            out->populationValid = true;
        }
    }

    std::vector<uint64_t> actorList;
    const bool rescan = world != g_CacheWorld || started - g_LastFullScanMs > 500;
    if (rescan) {
        if (!EnumerateWorldActors(world, actorList)) {
            snprintf(out->status, sizeof(out->status), "角色枚举失败：请校准 PersistentLevel / Actors 偏移");
            return;
        }
        std::lock_guard<std::mutex> lock(g_CacheMutex);
        g_CacheWorld = world;
        g_LastFullScanMs = started;
        g_Slots.assign(actorList.size(), ActorSlot{});
        for (size_t i = 0; i < actorList.size(); ++i) g_Slots[i].actor.actor = actorList[i];
        g_RefreshCursor = 0;
    }

    {
        std::lock_guard<std::mutex> lock(g_CacheMutex);
        const int budget = std::max(8, actorBudget);
        for (int step = 0; step < budget && !g_Slots.empty(); ++step) {
            if (g_RefreshCursor >= g_Slots.size()) g_RefreshCursor = 0;
            ActorSlot &slot = g_Slots[g_RefreshCursor++];
            if (!slot.actor.actor || started - slot.refreshedAtMs < 100) continue;
            PEFrame scratch{};
            RefreshActor(scratch, slot.actor.actor);
            if (scratch.actorCount == 1) {
                slot.actor = scratch.actors[0];
                slot.refreshedAtMs = started;
            }
        }
    }

    int myTeam = 0;
    {
        std::lock_guard<std::mutex> lock(g_CacheMutex);
        for (const ActorSlot &slot : g_Slots)
            if (slot.actor.actor == out->self) myTeam = slot.actor.team;
        out->myTeam = myTeam;
        for (const ActorSlot &slot : g_Slots) {
            if (!slot.actor.actor || out->actorCount >= PE_MAX_ACTORS) continue;
            if (slot.actor.category == PE_CATEGORY_NONE && slot.actor.className[0] == 0 && !slot.actor.hasLocation)
                continue;
            PEActor actor = slot.actor;
            if (actor.category != PE_CATEGORY_NONE) {
                actor.friendly = myTeam > 0 && actor.team == myTeam;
                if (wantBones && !actor.dead && actor.hasLocation && actor.mesh) {
                    if (!ReadStandardBones(actor.mesh, actor)) actor.bonesValid = false;
                    if (wantFullBones) ReadFullBones(actor.mesh, actor);
                } else {
                    actor.bonesValid = false;
                    actor.fullBonesValid = false;
                }
            } else {
                actor.bonesValid = false;
                actor.fullBonesValid = false;
            }
            out->actors[out->actorCount++] = actor;
        }
    }

    out->attached = out->camera.valid || out->actorCount > 0;
    for (int i = 0; i < out->actorCount; ++i) {
        if (out->actors[i].actor == out->self) {
            out->firing = out->actors[i].firing;
            out->aiming = out->actors[i].aiming;
            break;
        }
    }
    snprintf(out->status, sizeof(out->status), "%s | 角色 %d | %s | %s",
             out->attached ? "已连接" : "未连接", out->actorCount,
             out->camera.valid ? "POV 正常" : "POV 无效",
             out->matrixValid ? "矩阵投影" : "视角投影");
    out->sampleCostUs = (PEMonotonicMs() - started) * 1000;
    if (out->sampleCostUs > 5000) PELog("[引擎] 采样耗时 %lluus", (unsigned long long)out->sampleCostUs);
}

PEVec2 PEWorldToScreenMatrix(PEVec3 world, const float matrix[4][4], CGSize screen)
{
    const float x = matrix[0][0] * world.x + matrix[1][0] * world.y + matrix[2][0] * world.z + matrix[3][0];
    const float y = matrix[0][1] * world.x + matrix[1][1] * world.y + matrix[2][1] * world.z + matrix[3][1];
    const float w = matrix[0][3] * world.x + matrix[1][3] * world.y + matrix[2][3] * world.z + matrix[3][3];
    if (!Finite(w) || w < 0.001f) return {-9999.f, -9999.f, false};
    const float inverse = 1.f / w;
    const float halfWidth = (float)screen.width * .5f;
    const float halfHeight = (float)screen.height * .5f;
    return {halfWidth + x * inverse * halfWidth, halfHeight - y * inverse * halfHeight, true};
}

PEVec2 PEWorldToScreen(const PEFrame *frame, PEVec3 world, CGSize screen)
{
    if (!frame) return {-9999.f, -9999.f, false};
    if (frame->matrixValid) return PEWorldToScreenMatrix(world, frame->matrix, screen);
    const PECamera &camera = frame->camera;
    if (!camera.valid || camera.fov <= 1.f) return {-9999.f, -9999.f, false};
    constexpr float pi = 3.14159265358979323846f;
    const float pitch = camera.rotation.x * pi / 180.f;
    const float yaw = camera.rotation.y * pi / 180.f;
    const float roll = camera.rotation.z * pi / 180.f;
    const float sp = std::sin(pitch), cp = std::cos(pitch);
    const float sy = std::sin(yaw), cy = std::cos(yaw);
    const float sr = std::sin(roll), cr = std::cos(roll);
    const PEVec3 axisX{cp * cy, cp * sy, sp};
    const PEVec3 axisY{sr * sp * cy - cr * sy, sr * sp * sy + cr * cy, -sr * cp};
    const PEVec3 axisZ{-(cr * sp * cy + sr * sy), cy * sr - cr * sp * sy, cr * cp};
    const PEVec3 delta{world.x - camera.location.x, world.y - camera.location.y, world.z - camera.location.z};
    const PEVec3 transformed{
        delta.x * axisY.x + delta.y * axisY.y + delta.z * axisY.z,
        delta.x * axisZ.x + delta.y * axisZ.y + delta.z * axisZ.z,
        delta.x * axisX.x + delta.y * axisX.y + delta.z * axisX.z,
    };
    if (transformed.z < 1.f) return {-9999.f, -9999.f, false};
    const float centerX = (float)screen.width * .5f;
    const float centerY = (float)screen.height * .5f;
    const float scale = centerX / std::tan(camera.fov * .5f * pi / 180.f);
    return {centerX + transformed.x * scale / transformed.z,
            centerY - transformed.y * scale / transformed.z, true};
}

float PEDistanceMeters(PEVec3 a, PEVec3 b)
{
    const float dx = a.x - b.x, dy = a.y - b.y, dz = a.z - b.z;
    return std::sqrt(dx * dx + dy * dy + dz * dz) / 100.f;
}

bool PEReadSelfWeapon(uint32_t *itemId, char *name, size_t capacity, bool *firing, bool *aiming)
{
    if (itemId) *itemId = 0;
    if (name && capacity) name[0] = 0;
    if (firing) *firing = false;
    if (aiming) *aiming = false;
    if (!g_UE4Base) return false;
    const uint64_t world = PEMUntag(PEMReadU64(g_UE4Base + g_Off.gworld));
    if (!PEMValidPointer(world)) return false;
    const uint64_t controller = FindPlayerController(world);
    const uint64_t self = controller ? PEMReadPointer(controller + g_Off.acknowledgedPawn) : 0;
    if (!self) return false;

    uint8_t flag = 0;
    if (PEMRead(self + g_Off.peaceFiring, &flag, 1) == 1 && flag <= 1 && firing) *firing = flag == 1;
    flag = 0;
    if (PEMRead(self + g_Off.peaceAds, &flag, 1) == 1 && flag <= 1 && aiming) *aiming = flag == 1;

    uint64_t weapon = 0;
    const uint64_t manager = PEMReadPointer(self + g_Off.weaponManager);
    if (manager) {
        const uint64_t candidates[4] = {0x9D8, 0x9B0, 0x600, 0x9C0};
        for (uint64_t field : candidates) {
            const uint64_t value = PEMReadPointer(manager + field);
            if (value) { weapon = value; break; }
        }
    }
    if (!weapon) weapon = PEMReadPointer(self + g_Off.currentUsingWeapon);
    if (!weapon) weapon = PEMReadPointer(self + g_Off.cacheCurWeapon);
    if (!weapon) return false;
    int32_t id = 0;
    if (PEMRead(weapon + g_Off.weaponId, &id, 4) != 4 || id <= 0 || id > 1000000000) return false;
    if (itemId) *itemId = (uint32_t)id;
    if (name && capacity) PEWeaponName((uint32_t)id, name, capacity);
    return true;
}