#import "PEMemory.h"
#import "PECompat.h"

#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <string>
#include <vector>

namespace {

struct Mapping {
    uint64_t start;
    uint64_t end;
};

bool EnumerateRegions(std::vector<Mapping> &out)
{
    vm_address_t address = 0;
    while (true) {
        vm_size_t size = 0;
        vm_region_submap_info_data_64_t info{};
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        natural_t depth = 0;
        kern_return_t kr = vm_region_recurse_64(mach_task_self(), &address, &size, &depth,
                                                (vm_region_recurse_info_t)&info, &count);
        if (kr != KERN_SUCCESS) break;
        if (!info.is_submap && (info.protection & VM_PROT_READ))
            out.push_back({(uint64_t)address, (uint64_t)address + (uint64_t)size});
        address += size;
    }
    return !out.empty();
}

} // namespace

bool PEImageMain(PEImage *out)
{
    if (!out) return false;
    out->base = 0; out->slide = 0; out->size = 0; out->name[0] = 0;
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    if (!header || header->magic != MH_MAGIC_64) return false;
    out->base = (uint64_t)header;
    out->slide = (uint64_t)_dyld_get_image_vmaddr_slide(0);
    const char *name = _dyld_get_image_name(0);
    if (name) snprintf(out->name, sizeof(out->name), "%s", name);

    uint64_t maxEnd = out->base + header->sizeofcmds;
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            // vmaddr 是链接地址，必须叠加 slide 才是运行地址；
            // 直接拿 vmsize 当偏移累加会让 size 变成几 GB，后续扫描会去申请巨块内存。
            if (strncmp(segment->segname, "__PAGEZERO", 10) == 0) { cursor += command->cmdsize; continue; }
            if (segment->vmsize == 0 || segment->vmsize > (1ULL << 32)) { cursor += command->cmdsize; continue; }
            const uint64_t segmentEnd = (uint64_t)segment->vmaddr + out->slide + (uint64_t)segment->vmsize;
            if (segmentEnd > maxEnd) maxEnd = segmentEnd;
        }
        if (command->cmdsize == 0) break;
        cursor += command->cmdsize;
    }
    out->size = maxEnd - out->base;
    return out->base != 0 && out->size > 0x1000;
}

bool PEImageFind(const char *nameFragment, PEImage *out)
{
    if (!nameFragment || !out) return false;
    const uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; ++i) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strstr(name, nameFragment)) continue;
        const struct mach_header_64 *header =
            (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (!header || header->magic != MH_MAGIC_64) continue;
        out->base = (uint64_t)header;
        out->slide = (uint64_t)_dyld_get_image_vmaddr_slide(i);
        out->size = header->sizeofcmds;
        snprintf(out->name, sizeof(out->name), "%s", name);
        // 用 segment 补全范围
        const uint8_t *cursor = (const uint8_t *)(header + 1);
        uint64_t maxEnd = out->base;
        for (uint32_t c = 0; c < header->ncmds; ++c) {
            const struct load_command *command = (const struct load_command *)cursor;
            if (command->cmdsize == 0) break;
            if (command->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
                if (strncmp(segment->segname, "__PAGEZERO", 10) == 0 ||
                    segment->vmsize == 0 || segment->vmsize > (1ULL << 32)) {
                    cursor += command->cmdsize;
                    continue;
                }
                const uint64_t end = (uint64_t)segment->vmaddr + out->slide + (uint64_t)segment->vmsize;
                if (end > maxEnd) maxEnd = end;
            }
            cursor += command->cmdsize;
        }
        out->size = maxEnd - out->base;
        return true;
    }
    return false;
}

bool PEMRangeReadable(uint64_t address, size_t size)
{
    if (!address || !size) return false;
    if (address + size < address) return false; // 溢出
    vm_address_t regionAddress = (vm_address_t)address;
    vm_size_t regionSize = 0;
    vm_region_submap_info_data_64_t info{};
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    natural_t depth = 0;
    while (true) {
        kern_return_t kr = vm_region_recurse_64(mach_task_self(), &regionAddress, &regionSize,
                                                &depth, (vm_region_recurse_info_t)&info, &count);
        if (kr != KERN_SUCCESS) return false;
        if (info.is_submap) { ++depth; continue; }
        if (!(info.protection & VM_PROT_READ)) return false;
        const uint64_t start = (uint64_t)regionAddress;
        const uint64_t end = start + (uint64_t)regionSize;
        return address >= start && address + size <= end;
    }
}

bool PEMValidPointer(uint64_t address)
{
    return address > 0x100000000ULL && address < 0x00007FFFFFFFFFFFULL;
}

int PEMRead(uint64_t address, void *buffer, size_t size)
{
    if (!buffer || size == 0 || !PEMValidPointer(address)) return 0;
    if (!PEMRangeReadable(address, size)) {
        // 跨 region 的读取（例如 TArray 数据跨越相邻段）按页回退逐段拷贝。
        uint8_t *dst = (uint8_t *)buffer;
        size_t done = 0;
        while (done < size) {
            uint64_t current = address + done;
            vm_address_t regionAddress = (vm_address_t)current;
            vm_size_t regionSize = 0;
            vm_region_submap_info_data_64_t info{};
            mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
            natural_t depth = 0;
            kern_return_t kr = vm_region_recurse_64(mach_task_self(), &regionAddress, &regionSize,
                                                    &depth, (vm_region_recurse_info_t)&info, &count);
            if (kr != KERN_SUCCESS || !(info.protection & VM_PROT_READ)) return (int)done;
            const uint64_t regionStart = (uint64_t)regionAddress;
            const uint64_t regionEnd = regionStart + (uint64_t)regionSize;
            if (current < regionStart || current >= regionEnd) return (int)done;
            const size_t chunk = (size_t)std::min<uint64_t>(regionEnd - current, size - done);
            vm_size_t received = 0;
            kr = vm_read_overwrite(mach_task_self(), (vm_address_t)current, chunk,
                                   (vm_address_t)(dst + done), &received);
            if (kr != KERN_SUCCESS) return (int)done;
            done += received;
            if (received != chunk) return (int)done;
        }
        return (int)done;
    }
    vm_size_t received = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)address, size,
                                         (vm_address_t)buffer, &received);
    if (kr != KERN_SUCCESS || received != size) return (int)received;
    return (int)size;
}

uint64_t PEMReadU64(uint64_t address) { uint64_t v = 0; return PEMRead(address, &v, sizeof(v)) == (int)sizeof(v) ? v : 0; }
uint32_t PEMReadU32(uint64_t address) { uint32_t v = 0; return PEMRead(address, &v, sizeof(v)) == (int)sizeof(v) ? v : 0; }
int32_t PEMReadI32(uint64_t address) { int32_t v = 0; return PEMRead(address, &v, sizeof(v)) == (int)sizeof(v) ? v : 0; }
uint8_t PEMReadU8(uint64_t address) { uint8_t v = 0; return PEMRead(address, &v, sizeof(v)) == 1 ? v : 0; }
float PEMReadF32(uint64_t address) { float v = 0; return PEMRead(address, &v, sizeof(v)) == (int)sizeof(v) ? v : 0.f; }

uint64_t PEMReadPointer(uint64_t address)
{
    const uint64_t raw = PEMReadU64(address);
    return PEMValidPointer(PEMUntag(raw)) ? PEMUntag(raw) : 0;
}

size_t PEMReadCString(uint64_t address, char *out, size_t capacity)
{
    if (!out || capacity < 2 || !PEMValidPointer(address)) return 0;
    size_t written = 0;
    while (written + 1 < capacity) {
        char chunk[64];
        const size_t want = std::min(sizeof(chunk), capacity - written - 1);
        if (PEMRead(address + written, chunk, want) != (int)want) break;
        for (size_t i = 0; i < want; ++i) {
            if (chunk[i] == 0) { out[written] = 0; return written; }
            out[written++] = chunk[i];
        }
    }
    out[written] = 0;
    return written;
}

size_t PEMReadFString(uint64_t fstringAddress, char *out, size_t capacity)
{
    if (!out || capacity < 2) return 0;
    struct Header { uint64_t data; int32_t num; int32_t max; } header{};
    if (PEMRead(fstringAddress, &header, sizeof(header)) != (int)sizeof(header)) return 0;
    const uint64_t data = PEMUntag(header.data);
    if (!PEMValidPointer(data) || header.num <= 0 || header.num > 128 || header.max < header.num) return 0;

    uint16_t utf16[128]{};
    const size_t characters = std::min<size_t>((size_t)header.num, 127);
    if (PEMRead(data, utf16, characters * sizeof(uint16_t)) != (int)(characters * sizeof(uint16_t))) {
        // 退回窄字符（部分字段是 ANSI FString）
        char narrow[128]{};
        const size_t bytes = std::min<size_t>(characters, sizeof(narrow) - 1);
        if (PEMRead(data, narrow, bytes) != (int)bytes) return 0;
        const size_t copy = std::min(bytes, capacity - 1);
        memcpy(out, narrow, copy);
        out[copy] = 0;
        return copy;
    }
    // UTF-16LE -> UTF-8
    size_t written = 0;
    for (size_t i = 0; i < characters; ++i) {
        uint32_t code = utf16[i];
        if (code == 0) break;
        if (code < 0x80) {
            if (written + 1 >= capacity) break;
            out[written++] = (char)code;
        } else if (code < 0x800) {
            if (written + 2 >= capacity) break;
            out[written++] = (char)(0xC0 | (code >> 6));
            out[written++] = (char)(0x80 | (code & 0x3F));
        } else {
            if (written + 3 >= capacity) break;
            out[written++] = (char)(0xE0 | (code >> 12));
            out[written++] = (char)(0x80 | ((code >> 6) & 0x3F));
            out[written++] = (char)(0x80 | (code & 0x3F));
        }
    }
    out[written] = 0;
    return written;
}

namespace {

struct Pattern {
    std::vector<uint8_t> bytes;
    std::vector<uint8_t> mask;
};

bool ParsePattern(const char *text, Pattern &pattern)
{
    pattern.bytes.clear(); pattern.mask.clear();
    if (!text) return false;
    const char *cursor = text;
    while (*cursor) {
        while (*cursor == ' ' || *cursor == '\t') ++cursor;
        if (!*cursor) break;
        if (cursor[0] == '?' && cursor[1] == '?') {
            pattern.bytes.push_back(0); pattern.mask.push_back(0); cursor += 2; continue;
        }
        auto hexValue = [](char c) -> int {
            if (c >= '0' && c <= '9') return c - '0';
            if (c >= 'a' && c <= 'f') return c - 'a' + 10;
            if (c >= 'A' && c <= 'F') return c - 'A' + 10;
            return -1;
        };
        const int high = hexValue(cursor[0]);
        const int low = hexValue(cursor[1]);
        if (high < 0 || low < 0) return false;
        pattern.bytes.push_back((uint8_t)(high * 16 + low));
        pattern.mask.push_back(0xFF);
        cursor += 2;
    }
    return pattern.bytes.size() >= 4;
}

uint64_t ScanImage(const PEImage *image, const Pattern &pattern, unsigned wanted)
{
    if (!image || pattern.bytes.empty()) return 0;
    std::vector<Mapping> regions;
    if (!EnumerateRegions(regions)) return 0;
    const uint64_t imageEnd = image->base + image->size;
    unsigned seen = 0;
    const size_t length = pattern.bytes.size();
    for (const Mapping &region : regions) {
        uint64_t start = std::max(region.start, image->base);
        uint64_t end = std::min(region.end, imageEnd);
        if (start >= end || end - start < length) continue;

        // 分块流式扫描：单块 4MB，块尾回退 length-1 字节做重叠，
        // 峰值内存恒定，避免在主二进制上一次性申请数百 MB 被 jetsam 干掉。
        const size_t kChunk = 4u << 20;
        uint64_t cursor = start;
        std::vector<uint8_t> buffer(kChunk + length);
        while (cursor < end) {
            const size_t want = (size_t)std::min<uint64_t>(kChunk, end - cursor);
            const int got = PEMRead(cursor, buffer.data(), (int)want);
            if (got <= 0) { cursor += want; continue; }
            const size_t span = (size_t)got;
            for (size_t i = 0; i + length <= span; ++i) {
                size_t k = 0;
                for (; k < length; ++k) {
                    if (pattern.mask[k] && buffer[i + k] != pattern.bytes[k]) break;
                }
                if (k != length) continue;
                if (seen++ == wanted) return cursor + i;
            }
            if (span < length || span < want) break;
            const size_t step = span - (length - 1);
            cursor += step ? step : span;
        }
    }
    return 0;
}

} // namespace

bool PEMDataSegmentRange(const PEImage *image, uint64_t *start, uint64_t *end)
{
    if (!image || !image->base || !start || !end) return false;
    const struct mach_header_64 *header = (const struct mach_header_64 *)image->base;
    if (header->magic != MH_MAGIC_64) return false;

    const uint8_t *cursor = (const uint8_t *)(header + 1);
    bool found = false;
    uint64_t bestStart = 0;
    uint64_t bestEnd = 0;
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize == 0) break;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            // 精确匹配 "__DATA"（结尾的 NUL 也参与比较），
            // 这样不会把 "__DATA_CONST" 一起算进来。
            if (strncmp(segment->segname, "__DATA", 7) == 0) {
                const uint64_t segmentStart = (uint64_t)segment->vmaddr + image->slide;
                const uint64_t segmentEnd = segmentStart + (uint64_t)segment->vmsize;
                if (segmentEnd <= segmentStart) { cursor += command->cmdsize; continue; }
                if (!found || segmentStart < bestStart) bestStart = segmentStart;
                if (!found || segmentEnd > bestEnd) bestEnd = segmentEnd;
                found = true;
            }
        }
        cursor += command->cmdsize;
    }
    if (!found) return false;
    *start = bestStart;
    *end = bestEnd;
    return bestEnd > bestStart;
}

uint64_t PEMScanPattern(const PEImage *image, const char *pattern)
{
    return PEMScanPatternNth(image, pattern, 0);
}

uint64_t PEMScanPatternNth(const PEImage *image, const char *pattern, unsigned index)
{
    Pattern parsed;
    if (!ParsePattern(pattern, parsed)) return 0;
    return ScanImage(image, parsed, index);
}

uint64_t PEMDecodeAdrp(uint32_t instruction, uint64_t pc)
{
    // ADRP: immlo = bits[30:29], immhi = bits[23:5]，页对齐后叠加 PC 页。
    int64_t immediate = ((instruction >> 5) & 0x7FFFF) << 2 | ((instruction >> 29) & 0x3);
    if (immediate & (1LL << 20)) immediate |= ~((1LL << 21) - 1);
    return (pc & ~0xFFFULL) + (uint64_t)(immediate << 12);
}

uint64_t PEMDecodeLdrOrAdd(uint64_t adrpPage, uint32_t instruction)
{
    // LDR (immediate, 64-bit): 0xF9400000 mask 0xFFC00000
    if ((instruction & 0xFFC00000u) == 0xF9400000u) {
        const uint32_t imm12 = (instruction >> 10) & 0xFFF;
        return adrpPage + (uint64_t)imm12 * 8;
    }
    // ADD (immediate, 64-bit): 0x91000000 mask 0xFF000000
    if ((instruction & 0xFF000000u) == 0x91000000u) {
        const uint32_t imm12 = (instruction >> 10) & 0xFFF;
        const bool shifted = (instruction >> 22) & 1;
        return adrpPage + (uint64_t)(shifted ? (imm12 << 12) : imm12);
    }
    return 0;
}
