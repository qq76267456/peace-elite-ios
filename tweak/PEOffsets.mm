#import "PEOffsets.h"
#import "PEMemory.h"
#import "PECompat.h"

#include <string>
#include <vector>

// 源码默认值快照：PEOffsetsResetToSourceDefaults 用它整体回滚。
static const PEOffsets kSourceDefaults = {
    // 全局：以源码数值为起点，探测页会按 iOS 构建重新校准。
    .gworld = 0x181BF200ULL,
    .gnames = 0x176E6650ULL,
    .gobjects = 0x17E8B538ULL,
    .objObjects = 0x17E8B548ULL,
    .matrixBase = 0x18188930ULL,

    .uObjectClass = 0x10,
    .uObjectOuter = 0x20,
    .uObjectName = 0x18,
    .uObjectIndex = 0xC,
    .uStructSuper = 0x30,

    .netDriver = 0xC0,
    .levels = 0xAF0,
    .persistentLevel = 0xB8,
    .gameState = 0xAD8,
    .owningGameInstance = 0xB20,
    .worldOriginLocation = 0x15F8,
    .worldTimeSeconds = 0x15B0,
    .myHud = 0x678,
    .aactors = 0xA0,
    .actorCount = 0xA8,

    .localPlayers = 0x48,
    .uPlayerController = 0x30,
    .serverConnection = 0x88,

    .acknowledgedPawn = 0x660,
    .playerCameraManager = 0x680,
    .controlRotation = 0x620,

    .cameraCachePrivate = 0x640,
    .cameraPovOffset = 0x10,
    .cameraPovRotation = 0x18,
    .cameraPovFov = 0x30,

    .rootComponent = 0x260,
    .mesh = 0x658,
    .capsuleComponent = 0x668,
    .capsuleHalfHeight = 0x7F0,
    .capsuleRadius = 0x7F4,

    .relativeLocation = 0x1CC,
    .relativeRotation = 0x1D8,
    .componentToWorld = 0x1F0,
    .translation = 0x200,

    .meshBoneArray = 0x848,
    .meshBoneArrayFallback = 0x858,
    .meshBoneStride = 0x30,
    .peaceSkeletalMesh = 0x828,
    .refBoneInfo = 0x240,
    .refBonePose = 0x250,
    .refBoneInfoStride = 0x10,

    .peacePlayerName = 0xAF8,
    .peaceTeamId = 0xB78,
    .peaceIsAi = 0xB94,
    .peaceHealth = 0x1060,
    .peaceHealthMax = 0x1068,
    .peaceDead = 0x10E0,
    .peaceDying = 0x2695,
    .peaceAds = 0x1848,
    .peaceFiring = 0x27A8,
    .peacePose = 0x27B8,
    .peaceRescued = 0x2AF9,
    .peaceVelocity = 0x250,
    .peacePlayerState = 0x5F0,
    .peaceController = 0x608,
    .peaceControlRotation = 0x620,
    .peaceActorObjectId = 0xC,

    .cacheCurWeapon = 0x2818,
    .weaponId = 0xDE8,
    .currentUsingWeapon = 0x1170,
    .weaponManager = 0x3830,
    .shootComponent = 0x20D0,
    .shootEntity = 0x20E8,
    .bulletTrackComponent = 0x20D8,
    .shootEntityBulletSpeed = 0x15D4,
    .weaponFireSpeedModifier = 0x2330,
    .shootEntityGravityModifier = 0x1604,
    .bulletTrackRecoil = 0x208,

    .gameStateAlivePlayers = 0x141C,
    .gameStateAliveTeams = 0x148C,

    .matrixOne = 0x20,
    .matrixTwo = 0x270,

    .calibrated = 0,
    .reserved = 0,
};

PEOffsets g_Off = kSourceDefaults;

namespace {

std::string g_Diagnostics = "尚未探测";

const char *JsonPath(void)
{
    static std::string path;
    if (path.empty())
        path = PEPathInPreferences(@"ios-offsets.json").UTF8String;
    return path.c_str();
}

// 旧版 GNames 布局：GNames -> 分块指针数组 -> 块内 FNameEntry 指针数组。
// FNameEntry 头 0x0C 字节，正文在 +0xC（宽字符或 ANSI）。
bool ReadLegacyFName(uint64_t table, uint32_t index, char *out, size_t capacity)
{
    if (!out || capacity < 2) return false;
    const uint64_t chunk = PEMReadPointer(table + (uint64_t)(index / 16384u) * 8);
    if (!chunk) return false;
    const uint64_t entry = PEMReadPointer(chunk + (uint64_t)(index % 16384u) * 8);
    if (!entry) return false;
    uint16_t header = 0;
    if (PEMRead(entry, &header, sizeof(header)) != (int)sizeof(header)) return false;
    const bool wide = (header & 1u) == 0;
    size_t written = 0;
    if (wide) {
        for (size_t i = 0; i + 1 < capacity && i < 127; ++i) {
            uint16_t code = 0;
            if (PEMRead(entry + 0xC + i * 2, &code, sizeof(code)) != (int)sizeof(code)) return false;
            if (!code) { out[written] = 0; return written > 0; }
            if (code < 0x80) out[written++] = (char)code;
            else if (code < 0x800 && written + 2 < capacity) {
                out[written++] = (char)(0xC0 | (code >> 6));
                out[written++] = (char)(0x80 | (code & 0x3F));
            } else if (written + 3 < capacity) {
                out[written++] = (char)(0xE0 | (code >> 12));
                out[written++] = (char)(0x80 | ((code >> 6) & 0x3F));
                out[written++] = (char)(0x80 | (code & 0x3F));
            } else break;
        }
    } else {
        char narrow[128]{};
        const size_t bytes = std::min<size_t>(127, capacity - 1);
        if (PEMRead(entry + 0xC, narrow, bytes) != (int)bytes) return false;
        narrow[bytes] = 0;
        memcpy(out, narrow, bytes + 1);
        written = strlen(out);
    }
    out[written] = 0;
    return written > 0;
}

} // namespace

void PEOffsetsResetToSourceDefaults(void)
{
    g_Off = kSourceDefaults;
    g_Off.calibrated = 0;
    g_Diagnostics = "已回滚到源码默认偏移";
    PELog("[偏移] 已回滚到源码默认值（GWorld=0x%llX GNames=0x%llX）",
          (unsigned long long)g_Off.gworld, (unsigned long long)g_Off.gnames);
}

// 主映像范围（缓存一次）：vtable 指针一定落在这里。
static bool AddressInMainImage(uint64_t address)
{
    static PEImage cached{};
    static bool cachedOk = false;
    if (!cachedOk) cachedOk = PEImageMain(&cached);
    if (!cachedOk || !cached.base) return false;
    return address >= cached.base && address < cached.base + cached.size;
}

// 在对象体内找自洽的 TArray 头 { data, count, max }。
// UWorld 必有 PersistentLevel / Levels / ExtraReferencedObjects 这几个数组，
// Level 必有 Actors。这条判据与偏移无关，只认数据形状，用来把
// "结构看着像" 提升成 "内部容器自洽"，候选才敢直接拿去用。
static bool FindSelfConsistentArray(uint64_t object, uint64_t *outData, uint32_t *outCount)
{
    uint8_t body[0x800] = {0};
    if (PEMRead(object, body, sizeof(body)) != (int)sizeof(body)) return false;
    for (size_t offset = 0; offset + 16 <= sizeof(body); offset += 8) {
        uint64_t data = 0;
        int32_t count = 0;
        int32_t max = 0;
        memcpy(&data, body + offset, 8);
        memcpy(&count, body + offset + 8, 4);
        memcpy(&max, body + offset + 12, 4);
        data = PEMUntag(data);
        if (data < 0x10000) continue;
        if (count < 0 || count > 200000) continue;
        if (max < count || max > 400000) continue;
        const size_t probe = std::min<size_t>((size_t)std::max(count, 1) * 8, 4096);
        if (probe == 0 || !PEMRangeReadable(data, probe)) continue;
        if (outData) *outData = data;
        if (outCount) *outCount = (uint32_t)count;
        return true;
    }
    return false;
}

// 强特征：对象体内存在"元素本身是主映像对象指针"的数组。
// UWorld.Levels 装 ULevel*，ULevel.Actors 装 AActor*，两者的 vtable 都在主映像；
// 普通 UObject 极少长这样。用它把"看着像"筛成"确实挂在对象图上"。
static int CountObjectPointerArrays(uint64_t object, uint32_t *outCount)
{
    uint8_t body[0x800] = {0};
    if (PEMRead(object, body, sizeof(body)) != (int)sizeof(body)) return 0;
    int hits = 0;
    for (size_t offset = 0; offset + 16 <= sizeof(body); offset += 8) {
        uint64_t data = 0;
        int32_t count = 0;
        int32_t max = 0;
        memcpy(&data, body + offset, 8);
        memcpy(&count, body + offset + 8, 4);
        memcpy(&max, body + offset + 12, 4);
        data = PEMUntag(data);
        if (data < 0x10000) continue;
        if (count <= 0 || count > 50000) continue;
        if (max < count || max > 262144) continue;
        if (!PEMRangeReadable(data, 8)) continue;
        const uint64_t first = PEMReadPointer(data);      // 数组第一个元素
        if (!first) continue;
        const uint64_t elementVtable = PEMReadPointer(first);
        if (!elementVtable || !AddressInMainImage(elementVtable)) continue;
        ++hits;
        if (outCount) *outCount = (uint32_t)count;
    }
    return hits;
}

// 名字表判定改成"偏移无关"：
// UE4.23+ 的 GNames 是 FNamePool{ Blocks[8192] }，Blocks[0] 起点就是第一个 FNameEntry，
// 正文在 +0x02（旧布局在 +0x0C）。所以只看块首 32 字节里有没有 "None" 的两种编码。
bool PEOffsetsValidateNames(uint64_t tableAddress)
{
    if (!tableAddress || !PEMRangeReadable(tableAddress, 0x10)) return false;
    const uint64_t block0 = PEMReadPointer(tableAddress);   // FNamePool.Blocks[0]
    if (!block0 || !PEMRangeReadable(block0, 0x40)) return false;
    uint8_t head[40] = {0};
    if (PEMRead(block0, head, sizeof(head)) != (int)sizeof(head)) return false;
    for (size_t i = 0; i + 4 <= sizeof(head); ++i)
        if (memcmp(head + i, "None", 4) == 0) return true;
    static const uint8_t kNoneWide[8] = {'N', 0, 'o', 0, 'n', 0, 'e', 0};
    for (size_t i = 0; i + 8 <= sizeof(head); ++i)
        if (memcmp(head + i, kNoneWide, 8) == 0) return true;
    return false;
}

// 世界对象判定改成"偏移无关"：只判结构，不问 g_Off。
//  1. 首 8 字节是 vtable，且落在主映像里（UObject 必备）；
//  2. 对象体内至少 6 个位置是指向可读子对象的指针（UWorld 的字段全是对象指针）。
// 这样即使偏移全错，也能把候选挑出来，再靠训练场逐个试。
bool PEOffsetsValidateWorld(uint64_t world)
{
    if (!world || !PEMRangeReadable(world, 0x120)) return false;
    const uint64_t vtable = PEMReadPointer(world);
    if (!vtable || !AddressInMainImage(vtable)) return false;
    uint64_t body[36] = {0};
    if (PEMRead(world, body, sizeof(body)) != (int)sizeof(body)) return false;
    int strongRefs = 0;
    for (int i = 4; i < 36; ++i) {          // 跳过 vtable + ObjectFlags/InternalIndex
        const uint64_t value = PEMUntag(body[i]);
        if (value < 0x10000) continue;
        if (!PEMRangeReadable(value, 0x10)) continue;
        if (++strongRefs >= 6) return true;
    }
    return false;
}

int PEOffsetsProbeGlobals(PEOffsetCandidate *out, int capacity)
{
    if (!out || capacity <= 0) return 0;
    PEImage image{};
    if (!PEImageMain(&image)) {
        g_Diagnostics = "主映像定位失败";
        return 0;
    }
    g_Diagnostics = "开始扫描主映像可写数据段";

    int found = 0;
    // 直接在数据段里找两类候选：
    //  1) 名字表：指向分块数组且索引 0 解析为 "None" 的指针。
    //  2) 世界：指向 UWorld 且能走通 Level/Actors 的指针。
    //
    // 只扫 __DATA 段（GWorld/GNames 这类全局就在这），并且分块读取：
    //  * 旧实现按 region 整段申请最多 64MB，且 region size==0 时 address 原地不动会死循环；
    //  * 旧实现还会对数据段里每个可读指针做两遍校验，几十万次 mach_vm_read 会拖死主线程。
    uint64_t scanStart = 0;
    uint64_t scanEnd = 0;
    if (!PEMDataSegmentRange(&image, &scanStart, &scanEnd)) {
        g_Diagnostics = "定位 __DATA 段失败";
        PELog("[偏移] %s", g_Diagnostics.c_str());
        return 0;
    }
    {
        char head[192];
        snprintf(head, sizeof(head), "扫描 __DATA 段 0x%llX-0x%llX（%.1f MB）",
                 (unsigned long long)scanStart, (unsigned long long)scanEnd,
                 (double)(scanEnd - scanStart) / (1024.0 * 1024.0));
        g_Diagnostics = head;
        PELog("[偏移] %s", head);
    }

    const int kValidateBudget = 3000;        // 校验上限，挡住几十万次 syscall
    // 256KB 一块：__DATA 段内部有空洞与未映射页，4MB 整块跨页会整块读失败，
    // 一旦失败就整段放弃，表现就是"69MB 扫了半秒、候选 0 个"。
    const size_t kChunkBytes = 256u << 10;
    const uint64_t deadlineMs = PEMonotonicMs() + 4000;   // 4 秒硬上限
    const uint64_t budgetBytes = 512ULL << 20;            // 最多读 512MB
    std::vector<uint64_t> buffer(kChunkBytes / 8);
    uint64_t scannedBytes = 0;
    uint64_t cursor = scanStart;
    int validated = 0;
    int failedChunks = 0;
    int strongChecked = 0;
    bool stop = false;

    while (cursor < scanEnd && !stop) {
        const size_t want = (size_t)std::min<uint64_t>(kChunkBytes, scanEnd - cursor);
        const int got = PEMRead(cursor, buffer.data(), (int)want);
        if (got <= 0) {
            // 这一块落在空洞/未映射页：跳过它继续，整段扫描不因此中断。
            // 连续 64 块都读不动才认定这段没戏（约 16MB 死区）。
            if (++failedChunks >= 64) break;
            cursor += want;
            continue;
        }
        failedChunks = 0;
        {
            const size_t words = (size_t)got / 8;
            for (size_t i = 0; i < words; ++i) {
                if (found >= capacity || validated >= kValidateBudget) { stop = true; break; }
                const uint64_t value = PEMUntag(buffer[i]);
                if (!PEMValidPointer(value)) continue;
                PEOffsetCandidate candidate{};
                candidate.address = cursor + i * 8;
                candidate.value = value;
                ++validated;
                if (PEOffsetsValidateNames(value)) {
                    candidate.score += 2;
                    // note 一律用 ASCII：中文在 char[] 里过界截断会变成乱码，
                    // 状态栏显示成 "%¤ΠñÁìÄò" 那种，反而看不清候选是什么。
                    snprintf(candidate.note, sizeof(candidate.note), "names(None hit)");
                }
                if (PEOffsetsValidateWorld(value)) {
                    candidate.score += 4;
                    // 强判定代价高（每个候选最多数百次读），只对前 64 个弱命中做。
                    bool strong = false;
                    int actorLikeCount = 0;
                    if (strongChecked < 64) {
                        ++strongChecked;
                        uint32_t firstArrayCount = 0;
                        actorLikeCount = CountObjectPointerArrays(value, &firstArrayCount);
                        strong = (actorLikeCount > 0) || FindSelfConsistentArray(value, NULL, NULL);
                        if (strong && actorLikeCount > 0) candidate.score += 4;
                    }
                    if (candidate.note[0])
                        snprintf(candidate.note, sizeof(candidate.note), "names+world");
                    else if (strong)
                        snprintf(candidate.note, sizeof(candidate.note), "world+objptr(strong)");
                    else
                        snprintf(candidate.note, sizeof(candidate.note), "world(struct)");
                }
                if (candidate.score > 0) out[found++] = candidate;
            }
            scannedBytes += (uint64_t)got;
            // 每 8MB 留一行进度：日志能证明扫描真的走完了这段内存。
            static int lastProgressMb = -1;
            const int progressMb = (int)(scannedBytes >> 20);
            if (progressMb >= lastProgressMb + 8) {
                lastProgressMb = progressMb;
                PELog("[偏移] 已扫 %d MB / 候选 %d", progressMb, found);
            }
        }
        cursor += want;
        if (scannedBytes > budgetBytes || PEMonotonicMs() > deadlineMs) stop = true;
    }

    char report[192];
    snprintf(report, sizeof(report), "扫描完成：候选 %d 个（按可信度排列）", found);
    g_Diagnostics = report;

    // 高分在前，方便菜单直接应用第一个。
    for (int i = 0; i < found; ++i)
        for (int j = i + 1; j < found; ++j)
            if (out[j].score > out[i].score) {
                PEOffsetCandidate temporary = out[i];
                out[i] = out[j];
                out[j] = temporary;
            }
    return found;
}

bool PEOffsetsApplyCandidate(const PEOffsetCandidate *candidate)
{
    if (!candidate) return false;
    if (PEOffsetsValidateNames(candidate->value)) {
        g_Off.gnames = candidate->address;
        g_Off.calibrated |= 2u;
        PELog("[偏移] GNames 校准为 0x%llX", (unsigned long long)candidate->address);
    }
    if (PEOffsetsValidateWorld(candidate->value)) {
        g_Off.gworld = candidate->address;
        g_Off.calibrated |= 1u;
        PELog("[偏移] GWorld 校准为 0x%llX", (unsigned long long)candidate->address);
    }
    if (!g_Off.calibrated) return false;
    PEOffsetsSave();
    return true;
}

const char *PEOffsetsDiagnostics(void)
{
    return g_Diagnostics.c_str();
}

bool PEOffsetsSave(void)
{
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
    const uint64_t *values = (const uint64_t *)&g_Off;
    const size_t fieldCount = sizeof(PEOffsets) / sizeof(uint64_t);
    NSArray<NSString *> *names = @[
        @"gworld", @"gnames", @"gobjects", @"objObjects", @"matrixBase",
        @"uObjectClass", @"uObjectOuter", @"uObjectName", @"uObjectIndex", @"uStructSuper",
        @"netDriver", @"levels", @"persistentLevel", @"gameState", @"owningGameInstance",
        @"worldOriginLocation", @"worldTimeSeconds", @"myHud", @"aactors", @"actorCount",
        @"localPlayers", @"uPlayerController", @"serverConnection",
        @"acknowledgedPawn", @"playerCameraManager", @"controlRotation",
        @"cameraCachePrivate", @"cameraPovOffset", @"cameraPovRotation", @"cameraPovFov",
        @"rootComponent", @"mesh", @"capsuleComponent", @"capsuleHalfHeight", @"capsuleRadius",
        @"relativeLocation", @"relativeRotation", @"componentToWorld", @"translation",
        @"meshBoneArray", @"meshBoneArrayFallback", @"meshBoneStride", @"peaceSkeletalMesh",
        @"refBoneInfo", @"refBonePose", @"refBoneInfoStride",
        @"peacePlayerName", @"peaceTeamId", @"peaceIsAi", @"peaceHealth", @"peaceHealthMax",
        @"peaceDead", @"peaceDying", @"peaceAds", @"peaceFiring", @"peacePose", @"peaceRescued",
        @"peaceVelocity", @"peacePlayerState", @"peaceController", @"peaceControlRotation",
        @"peaceActorObjectId",
        @"cacheCurWeapon", @"weaponId", @"currentUsingWeapon", @"weaponManager",
        @"shootComponent", @"shootEntity", @"bulletTrackComponent", @"shootEntityBulletSpeed",
        @"weaponFireSpeedModifier", @"shootEntityGravityModifier", @"bulletTrackRecoil",
        @"gameStateAlivePlayers", @"gameStateAliveTeams",
        @"matrixOne", @"matrixTwo",
    ];
    // 结构尾部是 calibrated/reserved 两个 32 位字段，按 64 位读取会合并成一个。
    const size_t namedCount = std::min(fieldCount, (size_t)names.count);
    for (size_t i = 0; i < namedCount; ++i)
        dictionary[names[i]] = @(values[i]);
    dictionary[@"calibrated"] = @(g_Off.calibrated);

    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dictionary
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:&error];
    if (!data) {
        PELog("[偏移] 序列化失败: %s", error.localizedDescription.UTF8String);
        return false;
    }
    const bool ok = [data writeToFile:@(JsonPath()) atomically:YES];
    PELog("[偏移] 保存%s", ok ? "成功" : "失败");
    return ok;
}

void PEOffsetsLoad(void)
{
    NSData *data = [NSData dataWithContentsOfFile:@(JsonPath())];
    if (!data) {
        PELog("[偏移] 无本地校准文件，使用源码数值起点");
        return;
    }
    NSError *error = nil;
    NSDictionary *dictionary = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (![dictionary isKindOfClass:[NSDictionary class]]) {
        PELog("[偏移] 校准文件损坏: %s", error.localizedDescription.UTF8String);
        return;
    }
    uint64_t *values = (uint64_t *)&g_Off;
    const size_t fieldCount = sizeof(PEOffsets) / sizeof(uint64_t);
    NSArray<NSString *> *names = @[
        @"gworld", @"gnames", @"gobjects", @"objObjects", @"matrixBase",
        @"uObjectClass", @"uObjectOuter", @"uObjectName", @"uObjectIndex", @"uStructSuper",
        @"netDriver", @"levels", @"persistentLevel", @"gameState", @"owningGameInstance",
        @"worldOriginLocation", @"worldTimeSeconds", @"myHud", @"aactors", @"actorCount",
        @"localPlayers", @"uPlayerController", @"serverConnection",
        @"acknowledgedPawn", @"playerCameraManager", @"controlRotation",
        @"cameraCachePrivate", @"cameraPovOffset", @"cameraPovRotation", @"cameraPovFov",
        @"rootComponent", @"mesh", @"capsuleComponent", @"capsuleHalfHeight", @"capsuleRadius",
        @"relativeLocation", @"relativeRotation", @"componentToWorld", @"translation",
        @"meshBoneArray", @"meshBoneArrayFallback", @"meshBoneStride", @"peaceSkeletalMesh",
        @"refBoneInfo", @"refBonePose", @"refBoneInfoStride",
        @"peacePlayerName", @"peaceTeamId", @"peaceIsAi", @"peaceHealth", @"peaceHealthMax",
        @"peaceDead", @"peaceDying", @"peaceAds", @"peaceFiring", @"peacePose", @"peaceRescued",
        @"peaceVelocity", @"peacePlayerState", @"peaceController", @"peaceControlRotation",
        @"peaceActorObjectId",
        @"cacheCurWeapon", @"weaponId", @"currentUsingWeapon", @"weaponManager",
        @"shootComponent", @"shootEntity", @"bulletTrackComponent", @"shootEntityBulletSpeed",
        @"weaponFireSpeedModifier", @"shootEntityGravityModifier", @"bulletTrackRecoil",
        @"gameStateAlivePlayers", @"gameStateAliveTeams",
        @"matrixOne", @"matrixTwo",
    ];
    const size_t namedCount = std::min(fieldCount, (size_t)names.count);
    for (size_t i = 0; i < namedCount; ++i) {
        NSNumber *number = dictionary[names[i]];
        if ([number isKindOfClass:[NSNumber class]]) values[i] = number.unsignedLongLongValue;
    }
    if ([dictionary[@"calibrated"] isKindOfClass:[NSNumber class]])
        g_Off.calibrated = [dictionary[@"calibrated"] unsignedIntValue];
    PELog("[偏移] 已载入本地校准（标记 0x%X）", g_Off.calibrated);
}
