// PEHomeController.m - 启动器主界面：状态、启动游戏、日志、安装说明。
#import "PEHomeController.h"

#import <dlfcn.h>

static NSString *const kPrefsDir = @"/var/mobile/Library/Preferences/com.gtq.peaceelite";
static NSString *const kLogPath = @"/var/mobile/Library/Preferences/com.gtq.peaceelite/peace-elite.log";
static NSString *const kDylibPath = @"/var/mobile/Library/Preferences/com.gtq.peaceelite/PeaceEliteTweak.dylib";

static NSArray<NSString *> *TargetBundleIDs(void)
{
    // 和平精英与国服/国际服同类包名，按安装情况自动挑一个。
    return @[@"com.tencent.tmgp.pubgmhd", @"com.tencent.ig", @"com.rekoo.pubgm",
             @"com.pubg.krmobile", @"com.vng.pubgmobile", @"com.tencent.tmgp.pubgm"];
}

static BOOL ApplicationLauncher(NSString *bundleID)
{
    void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
                          RTLD_LAZY);
    if (!handle) return NO;
    typedef int (*LaunchFn)(CFStringRef, CFDictionaryRef, Boolean *);
    LaunchFn launch = (LaunchFn)dlsym(handle, "SBSLaunchApplicationWithIdentifier");
    if (!launch) { dlclose(handle); return NO; }
    CFErrorRef error = NULL;
    typedef void (*TerminateFn)(CFStringRef, void *);
    (void)error;
    (void)NULL;
    (void)TerminateFn;
    const Boolean ok = launch((__bridge CFStringRef)bundleID, NULL, NULL);
    dlclose(handle);
    return ok;
}

@interface PEHomeController ()
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) NSArray<NSString *> *installedTargets;
@end

@implementation PEHomeController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"光头强AI · 和平精英";
    self.view.backgroundColor = [UIColor colorWithRed:.95 green:.96 blue:.98 alpha:1];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:scroll];

    CGFloat y = 24;
    UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(20, y, self.view.bounds.size.width - 40, 26)];
    header.text = @"TrollStore 注入版 · iOS 15+";
    header.font = [UIFont boldSystemFontOfSize:17];
    header.textColor = [UIColor colorWithWhite:.18 alpha:1];
    [scroll addSubview:header];
    y += 34;

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, y, self.view.bounds.size.width - 40, 96)];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.statusLabel.textColor = [UIColor colorWithWhite:.32 alpha:1];
    self.statusLabel.backgroundColor = [UIColor colorWithWhite:1 alpha:.7];
    self.statusLabel.layer.cornerRadius = 12;
    self.statusLabel.layer.masksToBounds = YES;
    self.statusLabel.textAlignment = NSTextAlignmentLeft;
    [scroll addSubview:self.statusLabel];
    y += 110;

    NSArray<NSDictionary *> *actions = @[
        @{@"title": @"启动游戏", @"selector": @"launchGame", @"hint": @"按已安装包名启动，dylib 由 TrollStore 注入"},
        @{@"title": @"查看注入日志", @"selector": @"showLog", @"hint": @"进程内覆盖层与偏移探测记录"},
        @{@"title": @"检查注入文件", @"selector": @"checkFiles", @"hint": @"核对 dylib / 偏移 / 配置是否就位"},
        @{@"title": @"安装说明", @"selector": @"showGuide", @"hint": @"TrollStore 注入与偏移校准流程"},
        @{@"title": @"重载状态", @"selector": @"refresh", @"hint": @"重新扫描已安装目标应用"},
    ];
    for (NSDictionary *action in actions) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.frame = CGRectMake(20, y, self.view.bounds.size.width - 40, 52);
        button.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        button.backgroundColor = [UIColor colorWithWhite:1 alpha:.92];
        button.layer.cornerRadius = 12;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        button.titleEdgeInsets = UIEdgeInsetsMake(0, 16, 0, 0);
        [button setTitle:action[@"title"] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        [button setTitleColor:[UIColor colorWithWhite:.16 alpha:1] forState:UIControlStateNormal];
        SEL selector = NSSelectorFromString(action[@"selector"]);
        [button addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];
        [scroll addSubview:button];

        UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(36, y + 52, self.view.bounds.size.width - 72, 18)];
        hint.text = action[@"hint"];
        hint.font = [UIFont systemFontOfSize:11];
        hint.textColor = [UIColor colorWithWhite:.5 alpha:1];
        hint.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [scroll addSubview:hint];
        y += 80;
    }
    scroll.contentSize = CGSizeMake(self.view.bounds.size.width, y + 40);
    [self refresh];
}

- (void)refresh
{
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    for (NSString *bundleID in TargetBundleIDs())
        if ([[NSFileManager defaultManager] fileExistsAtPath:[NSString stringWithFormat:@"/Applications/%@.app", bundleID]] ||
            [[NSFileManager defaultManager] fileExistsAtPath:[NSString stringWithFormat:@"/var/containers/Bundle/Application/%@", bundleID]])
            [found addObject:bundleID];
    self.installedTargets = found;

    const BOOL dylib = [[NSFileManager defaultManager] fileExistsAtPath:kDylibPath];
    const BOOL log = [[NSFileManager defaultManager] fileExistsAtPath:kLogPath];
    NSString *offsets = @"未创建";
    NSString *offsetsPath = [kPrefsDir stringByAppendingPathComponent:@"ios-offsets.json"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:offsetsPath]) {
        NSData *data = [NSData dataWithContentsOfFile:offsetsPath];
        offsets = data ? [NSString stringWithFormat:@"%lu 字节", (unsigned long)data.length] : @"读取失败";
    }
    self.statusLabel.text = [NSString stringWithFormat:
        @"目标应用: %@\n注入库: %@\n偏移表: %@\n日志: %@",
        found.count ? [found componentsJoinedByString:@", "] : @"未检测到（用 TrollStore 装好游戏再来）",
        dylib ? @"已就位" : @"缺少 PeaceEliteTweak.dylib",
        offsets, log ? @"有记录" : @"暂无"];
}

- (void)launchGame
{
    if (!self.installedTargets.count) { self.statusLabel.text = @"未检测到目标应用，先安装游戏"; return; }
    for (NSString *bundleID in self.installedTargets) {
        if (ApplicationLauncher(bundleID)) {
            self.statusLabel.text = [NSString stringWithFormat:@"已请求启动 %@", bundleID];
            return;
        }
    }
    self.statusLabel.text = @"启动请求被系统拒绝，检查启动器 entitlements";
}

- (void)showLog
{
    PELogViewController *log = [PELogViewController new];
    [self.navigationController pushViewController:log animated:YES];
}

- (void)checkFiles
{
    NSMutableString *text = [NSMutableString stringWithFormat:@"目录 %@\n", kPrefsDir];
    NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kPrefsDir error:NULL];
    for (NSString *file in files) [text appendFormat:@"- %@\n", file];
    self.statusLabel.text = text.length > 400 ? [text substringToIndex:400] : text;
    [self refresh];
}

- (void)showGuide
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"安装与校准"
        message:@"1. TrollStore 安装本启动器 .ipa\n2. 把 PeaceEliteTweak.dylib 放进 /var/mobile/Library/Preferences/com.gtq.peaceelite\n3. 用 insert_dylib 给游戏主二进制加 LC_LOAD_DYLIB，或用 TrollStore 的注入安装\n4. 首次进游戏后菜单 → 偏移页 → 扫描候选全局 → 应用最高分候选\n5. 抽查方框/骨骼是否贴合，贴合后点保存全部配置"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@implementation PELogViewController {
    UITextView *_text;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"注入日志";
    self.view.backgroundColor = [UIColor colorWithWhite:.97 alpha:1];
    _text = [[UITextView alloc] initWithFrame:self.view.bounds];
    _text.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _text.editable = NO;
    _text.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightRegular];
    _text.textColor = [UIColor colorWithWhite:.2 alpha:1];
    _text.backgroundColor = UIColor.clearColor;
    [self.view addSubview:_text];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"重新载入" style:UIBarButtonItemStylePlain
                                         target:self action:@selector(reload)];
    [self reload];
}

- (void)reload
{
    NSString *content = [NSString stringWithContentsOfFile:kLogPath encoding:NSUTF8StringEncoding error:NULL];
    if (!content.length) content = @"还没有日志。进游戏并呼出菜单后这里会出现记录。";
    NSArray<NSString *> *lines = [content componentsSeparatedByString:@"\n"];
    const NSUInteger limit = 400;
    if (lines.count > limit)
        content = [[lines subarrayWithRange:NSMakeRange(lines.count - limit, limit)] componentsJoinedByString:@"\n"];
    _text.text = content;
    [_text scrollRangeToVisible:NSMakeRange(_text.text.length, 0)];
}

@end