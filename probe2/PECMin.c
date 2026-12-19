/* PECMin.c - 纯 C 探针，零 Objective-C、零 Foundation。
 * 目的：把"装载即退"再切一刀。
 *   * 只链 libSystem（open/write/close/snprintf）→ 排除 ObjC 运行时与 libobjc 绑定；
 *   * 构造器只写两个纯文本文件 → 不依赖任何 UIKit/Sandbox 扩展；
 *   * 配合 -no_fixup_chains，走传统 LC_DYLD_INFO_ONLY 绑定。
 * 若这个包能让游戏进大厅，问题就锁定在 ObjC/Foundation 依赖或 chained fixups 上。
 */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static void pe_write_file(const char *path, const char *text)
{
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    size_t len = strlen(text);
    ssize_t written = write(fd, text, len);
    (void)written;
    close(fd);
}

__attribute__((constructor))
static void pe_c_ctor(void)
{
    char line[256];
    snprintf(line, sizeof(line),
             "PECProbe alive pid=%d uid=%d\n"
             "argv0=/var/mobile/Containers\n"
             "note=construction-ok\n",
             (int)getpid(), (int)getuid());
    pe_write_file("/var/mobile/Library/Preferences/pe-probe-c.txt", line);
    pe_write_file("/tmp/pe-probe-c.txt", line);
    pe_write_file("/var/mobile/Documents/pe-probe-c.txt", line);
}