// PEMemory.h - 进程内内存读取层。
// Android 侧靠 process_vm_readv / LS 驱动跨进程读取；
// iOS 侧采用 TrollStore 注入后在同进程内读取，API 语义与 dr->Read 对齐：
// 成功返回读取字节数，失败返回 0，调用方永远先校验返回值。
#pragma once

#include <mach/mach.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint64_t base;      // __TEXT 起始虚拟地址
    uint64_t slide;     // dyld slide
    uint64_t size;      // 各 segment 覆盖的最大范围
    char name[160];     // 可执行文件路径
} PEImage;

// 定位游戏主映像（被注入进程的 MH_EXECUTE）。失败返回 false。
bool PEImageMain(PEImage *out);
// 在已加载映像里按名字片段查找（例如 UnityFramework / Metal 驱动 dylib）。
bool PEImageFind(const char *nameFragment, PEImage *out);

// 打包指针解引用：UE4 4.2x 起高位带 tag，与 Android 源码 UntagRemotePointer 一致。
static inline uint64_t PEMUntag(uint64_t pointer) { return pointer & 0x00FFFFFFFFFFFFFFULL; }

bool PEMValidPointer(uint64_t address);
bool PEMRangeReadable(uint64_t address, size_t size);

// 与 DriverBackend::Read(address, buffer, size) 同语义：返回实际读到的字节数。
int PEMRead(uint64_t address, void *buffer, size_t size);

uint64_t PEMReadU64(uint64_t address);
uint32_t PEMReadU32(uint64_t address);
int32_t PEMReadI32(uint64_t address);
uint8_t PEMReadU8(uint64_t address);
float PEMReadF32(uint64_t address);
// 读取指针字段并解 tag，失败返回 0。
uint64_t PEMReadPointer(uint64_t address);

// UE FString 读取：{TCHAR* data; int32 num; int32 max}。
// 返回写入 out 的 UTF-8 字节数（不含结尾 0）；失败返回 0。
size_t PEMReadFString(uint64_t fstringAddress, char *out, size_t capacity);

// 读取 C 字符串（远程内存），失败返回 0。
size_t PEMReadCString(uint64_t address, char *out, size_t capacity);

// AOB 扫描：pattern 形如 "48 8B 05 ?? ?? ?? ?? 48 85 C0"。
// 在映像全部可读区间内查找，返回首个匹配地址，未命中返回 0。
uint64_t PEMScanPattern(const PEImage *image, const char *pattern);
// 同一匹配的第 index 个结果（用于列举候选）。
uint64_t PEMScanPatternNth(const PEImage *image, const char *pattern, unsigned index);

// 取 __DATA 段的运行期范围：GWorld / GNames 这类全局都落在这里，
// 校准扫描只看这一段，避免把 __TEXT 的几 MB 代码也读一遍。
bool PEMDataSegmentRange(const PEImage *image, uint64_t *start, uint64_t *end);

// ARM64 指令解码：ADRP 的目标页地址；紧随其后的 LDR/ADD immediate 目标。
uint64_t PEMDecodeAdrp(uint32_t instruction, uint64_t pc);
uint64_t PEMDecodeLdrOrAdd(uint64_t adrpPage, uint32_t instruction);

#ifdef __cplusplus
}
#endif
