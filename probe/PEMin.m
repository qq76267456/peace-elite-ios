// PEMin.m - 最小注入探针。
// 目的：把"注入后启动闪退"拆成两种可能——(A) dylib 容器/签名/架构问题，(B) 主逻辑初始化崩溃。
// 只用 Foundation，不链 libc++、不建任何 UI、不碰 UIKit，构造函数只落盘一行。
// 探针能让游戏正常进大厅并在文件里留下 pe-probe.txt → 容器没问题，锅在主逻辑。

#import <Foundation/Foundation.h>
#include <unistd.h>
#include <stdio.h>

static void PEProbeWrite(NSString *line)
{
    NSArray<NSString *> *paths = @[
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"pe-probe.txt"],
        @"/var/mobile/Library/Preferences/pe-probe.txt",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/pe-probe.txt"],
    ];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *path in paths) {
        NSString *dir = [path stringByDeletingLastPathComponent];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        if ([data writeToFile:path atomically:YES]) {
            NSLog(@"[PEProbe] 落盘成功 %@", path);
        }
    }
}

__attribute__((constructor))
static void PEProbeCtor(void)
{
    @autoreleasepool {
        NSString *stamp = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                        dateStyle:NSDateFormatterMediumStyle
                                                        timeStyle:NSDateFormatterMediumStyle];
        NSString *line = [NSString stringWithFormat:
            @"PEProbe alive pid=%d ppid=%d iOStime=%@ %@\n",
            (int)getpid(),
            (int)getppid(),
            [[NSProcessInfo processInfo] operatingSystemVersionString],
            stamp];
        NSLog(@"[PEProbe] ctor 进入 %@", line);
        PEProbeWrite(line);
    }
}