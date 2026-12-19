# 光头强AI · 和平精英 —— iOS / TrollStore 移植工程

把安卓版内核辅助（`peace-elite`，UE4 内存读取 + 覆盖层绘制 + 触摸/陀螺仪自瞄）
完整搬到 iOS 巨魔环境。游戏侧二进制注入 + 独立启动器，两边都出 .ipa。

```
ios-port/
├── tweak/                 进程内注入库（对应安卓 jni/）
│   ├── PETweak.m          入口：等 UIApplication 就绪后挂覆盖层
│   ├── PECompat.h/.m      日志环、偏好目录、单调时钟、屏幕尺寸/方向
│   ├── PEMemory.h/.mm     进程内内存读写、AOB 扫描、ADRP/LDR 解码、FName 读取
│   ├── PEOffsets.h/.mm    偏移表（JSON 持久化 + 全局扫描校准）
│   ├── PEEngine.h/.mm     UWorld→Actors→骨骼→相机→WorldToScreen（对应 dfm_engine.h）
│   ├── PEConfig.h/.m      配置单例（约 130 项，反射读写 config.plist）
│   ├── PEHID.h/.mm        IOHID 触摸注入（对应 Android /dev/input 与 Syscall 后端）
│   ├── PEAim.h/.mm        自瞄数学/贝塞尔曲线/陀螺仪/扳机/子弹追踪（对应 so_touch_math.h）
│   ├── PERender.h/.mm     CoreGraphics 绘制（对应 esp_overlay.h）
│   └── PEMenu.h/.m        白玻璃菜单（对应 menu.h）
├── app/                   TrollStore 启动器（对应 apk_launcher/）
├── entitlements/          三份授权：注入库 / 启动器 / 游戏本体
├── tools/
│   ├── insert_dylib.py    Mach-O 追加 LC_LOAD_DYLIB（纯 Python，arm64 + fat）
│   ├── make_ipa.py        .app → .ipa + sha256 清单
│   ├── build_ios.py       一条命令：编译 → 签名 → 注入 → 打包
│   ├── validate_ios.py    配置键/声明实现/Mach-O 注入/ipa 打包 四组回归
│   ├── syntax_lint.py     无 clang 环境下的括号与签名配平体检
│   ├── encoding_probe.py  源码编码体检（乱码报告）
│   └── fix_encoding.py    把被错误解码的源文件回译成正常 UTF-8
├── Makefile               同上的手敲入口
└── README.md
```

## 一、移植原理（各层怎么换的）

| 能力 | 安卓实现 | iOS 实现 | 说明 |
| --- | --- | --- | --- |
| 内存读取 | `process_vm_readv` / Syscall 只读后端 + root | `vm_read_overwrite` + `mach_vm_region_recurse`（同进程） | 注入后自己是进程内的，直接读自己的地址空间，不需要 `task_for_pid` |
| 触摸注入 | 写 `/dev/input/event*` 或 Syscall 槽 | `IOHIDEventCreateDigitizerFingerEvent` → `IOHIDEventSystemClientDispatchEvent` | 一次下发多指，槽位号沿用源码 8/9/10 |
| 覆盖层 | ImGui + Vulkan/GL 独立 Surface | 进程内 `UIWindow`（`UIWindowLevelAlert+1`）+ CoreGraphics | 绘制函数同名同参，规则照搬 |
| 渲染循环 | 独立渲染线程 + ANativeWindow | `CADisplayLink` + 采样队列（8ms） | 采样与绘制分离，3 块帧缓冲轮换 |
| 防录屏 | `FLAG_SECURE` | 覆盖层挂进 `secureTextEntry` 视图树 | 录制/截图管线跳过该子树 |
| 陀螺仪 | 内核层注入陀螺仪事件 | `CMMotionManager` 读姿态 + 触摸拖动 | 效果等价：读取角速度后转成视角位移 |
| 偏移表 | 硬编码 `Offset_*` 常量 | `PEOffsets` 结构 + `ios-offsets.json` + 扫描页 | iOS 包体每次更新都变，必须现场校准 |
| 打包 | `build_apk.py` → apk | `tools/build_ios.py` → dylib + .ipa | 签名用 `ldid`（TrollStore 无证书体系） |

## 二、能力保留清单（与安卓版逐项对照）

绘制：方框、3D 方框、骨骼、骨骼着色（chams）、分段血条、名字、队伍、距离、射线、
胶囊、角色（真人/人机/倒地）、开火标记、可救援标记、装备、武器状态、绘制预览、
战斗模式（9 个隐藏项 + 只显示真人）、人物文字/整体缩放。

自瞄：FOV 半径、强度、压枪、优先部位（头/胸/腰/自适应）、角度或距离优先、
忽略倒地/人机/队友、目标连线、自适应强度与轻辅助、X/Y 反向、悬浮球（可拖拽、位置记忆）。

瞄准轨迹：贝塞尔控制点、时长 100–2000ms、随机起点（源码 `aim_curve.h` 的转向投影算法）。

陀螺仪：强度/范围/反向、开火触发、开镜触发、保持锁定、手部抖动补偿。

扳机：仅开镜、部位、FOV、开火点、容差像素、确认时间、长按/连点、连点间隔。

子弹追踪：部位、优先级、命中率、FOV、预判系数（速度×飞行时间）、360 度、自动开火、
忽略倒地/人机、追踪球与 FOV 圈。

物资：地面/容器/盒子/保险箱/空投/载具/投掷物、隐藏已搜刮盒子、距离、分类标签、
文字缩放、六档品质筛选、价值过滤、右侧物资列表（按距离排序，最多 12 条）。

雷达：人物雷达（300 米，随相机朝向旋转）、背敌指示、大地图/小地图标记、开图隐藏世界。

预警：疑似被瞄、手雷、近距离、投掷物。

其它：人口/队伍统计、地图与模式名、帧率统计、自动闪身、自动连跳、日志导出、
偏移扫描与候选应用、HID 自检、方向校准。

## 三、在 macOS 上构建（Xcode Command Line Tools + ldid）

```bash
# 0. 工具
xcode-select --install
brew install ldid                      # 或者用 TrollStore 自带的 ldid

# 1. 只出启动器（不带游戏本体）
cd ios-port
python3 tools/build_ios.py            # 产物：build/PeaceEliteLauncher.ipa

# 2. 出「注入版游戏」——这是真正装进手机的包
#    先在 TrollStore 里装好和平精英，然后取它的 .app 目录：
#    TrollStore → Apps → 和平精英 → 导出 .app（或用 Filza 从
#    /var/containers/Bundle/Application/<UUID>/ 拷出 ShadowTrackerExtra.app）
python3 tools/build_ios.py \
  --game-app /path/to/ShadowTrackerExtra.app \
  --output build/和平精英-光头强AI.ipa
```

`build_ios.py` 里做的事：编 `tweak/*.mm` → `PeaceEliteTweak.dylib`（arm64，
`-miphoneos-version-min=15.0`，install_name `@executable_path/Frameworks/PeaceEliteTweak.dylib`）；
编 `app/*.m` → `PeaceElite.app`；`ldid -S` 三份 entitlements；可选把 dylib 注入游戏主二进制并
重签全部 Mach-O；最后 `make_ipa.py` 打成 `Payload/xxx.app` 的 .ipa 并输出 sha256 清单。

## 四、TrollStore 安装流程

1. TrollStore 安装 `build/PeaceEliteLauncher.ipa`（启动器负责状态/日志/拉起游戏）。
2. 安装 `build/和平精英-光头强AI.ipa`（已注入的游戏本体）。
   走 A 路（推荐）：直接用上面注入版 .ipa 覆盖安装。
   走 B 路（分离式）：游戏本体保持原版，用 TrollStore 的「注入」功能选择
   `PeaceEliteTweak.dylib`，并确认 dylib 落在
   `/var/mobile/Library/Preferences/com.gtq.peaceelite/PeaceEliteTweak.dylib`。
3. 首次进游戏：三指轻点或点悬浮球呼出菜单 → 偏移页 → 「扫描候选全局」。
4. 看到方框/骨骼贴合人物后 → 「应用最高分候选」→ 世界页 →「保存全部配置」。

## 五、偏移校准（每换一个游戏版本都要做一次）

源码里 Android 的 `Offset_*` 常量在 iOS 包体里一律对不上，所以：

1. **先校准全局**：偏移页「扫描候选全局」→ 工具用「GNames 索引 0 = "None"」+
   「UWorld→Level→Actors」双约束给候选打分，最高分自动填 `gworld`/`gnames`。
2. **再校准字段**：`PEOffsets.h` 里的每个字段都有注释说明对应的安卓偏移。
   在游戏里开一局训练场，用 Xcode 挂调试或菜单里的 `打印当前偏移` 逐项验证：
   - `peaceHealth` / `peaceHealthMax`：血量变化时读值应同步；
   - `peaceTeamId`：自己队伍编号应与实际一致；
   - `peaceDead` / `peaceDowned`：倒地/淘汰状态翻转；
   - `playerCameraManager` / `cameraCache`：`POV` 位置随视角移动；
   - `matrixBase`：`WorldToScreen` 投影点落在人物身上即正确。
3. 校准结果存 `ios-offsets.json`（
   `/var/mobile/Library/Preferences/com.gtq.peaceelite/`），下次启动自动加载。

## 六、物品表（items.json）

内置常见枪械/物资名映射（`PEEngine.mm` 的 `PEItemTableLoad`）。
想显示新道具：把 `{"id": 数值, "name": "中文名", "grade": 1..6}` 追加到
`/var/mobile/Library/Preferences/com.gtq.peaceelite/items.json`，重启进程生效。

## 七、平台差异与注意事项

- **iOS 包体是 arm64 单体 Mach-O，没有 so 分模块**：源码里所有 `.so` 侧逻辑合并进一个 dylib。
- **渲染矩阵**：iOS 版 UE4 的 `ViewProjection` 在 `PlayerController + 0x2D0` 附近，
  默认走 `FCameraCacheEntry` 的 POV 手工构造矩阵（`useMatrixProjection` 关）；
  若版本内 `matrixBase` 可用，打开该开关绕开手工构造，远景更稳。
- **FName 编码**：iOS 目前走 legacy 明文 `GNames`（与源码 `dfm_engine.h` 的 legacy 分支一致）。
  如果目标版本启用了 FNamePool 分块，用偏移页的 `gnames` 调成 `FNamePool` 基址，
  `PEMReadFString` 会自动按分块偏移回退。
- **触摸注入权限**：`IOHIDEventSystemClientDispatchEvent` 需要
  `com.apple.private.hid.client.event-dispatch`，entitlements 已包含；
  TrollStore 环境用 `ldid -S` 生效。
- **自瞄槽位**：源码用 8/9/10 三个槽，iOS 沿用；多指上限 16，`g_Active[]` 里已预留。
- **帧率**：默认自适应 60–120fps；采样固定 8ms，绘制跟随 `CADisplayLink`，
  掉帧时先降 `targetFrameRate` 再降 `actorBudget`。

## 八、自检

```bash
python3 -m py_compile tools/*.py                          # 脚本语法
python3 tools/validate_ios.py . validate-report.json      # 18 项回归（配置键/声明实现/Mach-O/ipa）
python3 tools/syntax_lint.py . lint-report.json           # 括号与 ObjC 签名配平
python3 tools/encoding_probe.py . encoding-report.json    # 编码体检
python3 tools/insert_dylib.py --help                      # 注入器参数
python3 tools/make_ipa.py --help                          # 打包器参数
```

Windows 端跑前三条即可拿到全部静态结论（当前状态：validate 18/18 通过、lint 0 问题）；
编 Mach-O 与签名必须在 macOS 上做。`make check` 只做第一条。
真机上第一次跑请先看启动器「查看注入日志」，
里面会打印基址、连接状态、HID 可用性、偏移扫描结果。

## 九、两条落地路线

两条都出同一套功能，按手里有没有 macOS 选。

**路线 A：手上有 macOS（本机 / 借用 / 云 Mac）——出注入版游戏 ipa**

```bash
# 1. 从手机上取游戏包（Filza 打包成 zip 传回电脑，解压得 ShadowTrackerExtra.app）
# 2. Mac 上装工具
xcode-select --install && brew install ldid
# 3. 编 + 签 + 注入 + 打包
python3 tools/build_ios.py --game-app /path/ShadowTrackerExtra.app \
        --output build/和平精英-光头强AI.ipa
# 4. 校验产物（arm64/arm64e 切片、install_name、签名、LC_LOAD_DYLIB、Payload 结构）
python3 tools/verify_products.py build/PeaceEliteTweak.dylib \
        build/PeaceEliteLauncher.ipa build/和平精英-光头强AI.ipa
```

**路线 B：手上只有 Windows/Linux——CI 出 dylib，手机侧用 TrollStore 注入**

```bash
# 1. 只把 ios-port 这个目录推到私有仓库（纯源码，几百 KB，游戏包不进仓库）
# 2. GitHub Actions → build-ios-artifacts → Run workflow
# 3. 下载 artifact：PeaceEliteTweak.dylib + PeaceEliteLauncher.ipa + verify.json
# 4. 手机 Filza 把 dylib 放到 /var/mobile/Documents/PeaceEliteTweak.dylib
# 5. TrollStore → 应用列表 → 和平精英 → 详情 → 注入 dylib → 选这个文件
```

CI 定义在 `.github/workflows/ios-build.yml`，用 `macos-14` runner，产物带校验报告。

## 十、架构与签名要点

**目标机型已定**：iPhone 14 Pro Max（A16 / arm64e）+ iOS 16.3 + TrollStore 2.x，
`PEConfig.m` 的首局默认值按这台机器写好（FOV 210pt、强度 45、平滑 0.35、预判 1.0、
扳机容差 12px / 确认 60ms / 连点 90ms、界面缩放 0.9 / 透明度 0.95）。

- `ARCHS ?= arm64 arm64e`：A11 及更早走 arm64，iPhone XS 起的机器走 arm64e；
  两条切片一起编进 fat 包，`insert_dylib.py` 对 fat 的每个切片都追加 `LC_LOAD_DYLIB`。
- `ldid -Sentitlements/tweak.entitlements`：必须含 `platform-application`、
  `com.apple.private.security.no-container`、`task_for_pid-allow`、`get-task-allow`。
- dylib 的 `install_name` 固定 `@executable_path/Frameworks/PeaceEliteTweak.dylib`，
  TrollStore 注入与全量注入两条路都靠这个路径找库。
