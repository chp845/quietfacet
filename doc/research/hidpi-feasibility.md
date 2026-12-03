# QuietFacet 的 HiDPI 可行性

QuietFacet 可以用 Swift 和 Core Graphics 切换 macOS 已提供的 HiDPI 模式，并通过 AppKit 在菜单栏显示当前状态。BetterDisplay 的「高分辨率 (HiDPI)」也会选择已有模式。如果相同桌面尺寸、刷新率和色深没有匹配项，BetterDisplay 可能切到另一种桌面尺寸。QuietFacet 使用同一套模式列表提供显示设置和菜单栏控制。 [Apple Quartz Display Services](https://developer.apple.com/documentation/coregraphics/quartz-display-services) · [BetterDisplay 的 HiDPI 开关说明](https://betterdisplay.pro/guide/faq/scaling/hidpi-toggle-size/) · [QuietFacet 需求设计](../requirements.md#3-显示控制)

| 功能 | 实现条件 |
| --- | --- |
| **切换现有模式** | 用 `CGDisplayCopyAllDisplayModes` 枚举目标显示器的模式，比较 `width`／`height` 与 `pixelWidth`／`pixelHeight` 识别 1× 与 2×，切换后用 `CGDisplayCopyDisplayMode` 读回。适合同一桌面尺寸有两种模式时提供开关。缺少同尺寸、同刷新率的对应模式时，可让用户显式选择其他可用模式。`CGDisplaySetDisplayMode` 的更改随应用退出而恢复。需要登录会话或永久生效时，使用 `CGConfigureDisplayWithDisplayMode` 和相应的事务提交范围。镜像组切换可能影响组内其他屏幕。 [Apple 显示模式 API](https://developer.apple.com/documentation/coregraphics/cgdisplaymode) · [Apple 模式切换 API](https://developer.apple.com/documentation/coregraphics/cgdisplaysetdisplaymode%28_%3A_%3A_%3A%29) · [Apple 显示配置事务](https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/QuartzDisplayServicesConceptual/Articles/DisplayTransactions.html) |
| **为实体屏新增模式** | BetterDisplay 的自定义分辨率和灵活缩放会安装显示器型号配置覆盖，需要辅助组件或管理员授权，以及按设备重新激活或重启。是否产生目标模式取决于 Mac 的 GPU、macOS、显示器和连接方式。查阅的 Core Graphics 公开接口只提供已有模式的列举和切换。 [BetterDisplay 的系统配置说明](https://betterdisplay.pro/guide/interface-reference/settings/displays/display/system-configuration/) · [BetterDisplay 的灵活缩放教程](https://betterdisplay.pro/guide/tutorials/fully-scalable-hidpi-desktop/) · [Apple Quartz Display Services](https://developer.apple.com/documentation/coregraphics/quartz-display-services) |
| **用虚拟屏获得更多缩放选项** | BetterDisplay 可将虚拟桌面镜像或串流到实际屏幕，适用于原生配置覆盖不可用的部分 DisplayLink 或 Sidecar 场景。串流需要屏幕录制权限。本机 macOS 27.2 公开 SDK 中未找到 `CGVirtualDisplay` 声明。Chromium 的测试实现使用从 Core Graphics 二进制提取的接口，因此不能把这条实现路径视为公开 API。 [BetterDisplay 的虚拟屏教程](https://betterdisplay.pro/guide/tutorials/fully-scalable-hidpi-desktop/#use-a-virtual-screen-when-native-scaling-is-unavailable) · [Chromium 虚拟显示器测试实现](https://chromium.googlesource.com/chromium/src/%2B/1b72286560637710932b4ef43908d0d6a121a432/ui/display/mac/test/virtual_display_util_mac.mm#30) |

**本机只读核对。** Apple Silicon、macOS 27.2.1（26B131）上连接 LEN-A570-B-C 时，曾读到逻辑桌面 1920 × 1080、渲染 3840 × 2160 和名义 100 Hz。独立探针读到实体链路输出 2560 × 1440。枚举时开启 `kCGDisplayShowDuplicateLowResolutionModes`，还读到了逻辑尺寸相同、以 1920 × 1080 渲染的 1× 模式（100 Hz 和 60 Hz）。切到 1× 后，1920 × 1080 的 2× 档从 Core Graphics 和系统设置中消失。现有模式适配器无法重新创建该档。1920 × 1080 HiDPI 表示桌面尺寸，面板的物理像素数由硬件决定。 [Apple 的模式枚举选项](https://developer.apple.com/documentation/coregraphics/kcgdisplayshowduplicatelowresolutionmodes) · [BetterDisplay 的 HiDPI 定义](https://betterdisplay.pro/guide/technical-reference/hidpi/)

如纳入 QuietFacet，建议先交付现有模式切换。验收应记录显示器及连接方式，在签名候选包上验证切换读回和恢复，并覆盖睡眠唤醒、拔插及镜像场景。 [QuietFacet 开发计划](../development-plan.md#p07-显示开关与恢复r07)

## LEN-A570-B-C 原生缩放配置

本机通过 Core Graphics 确认标识为 `30ae:e499`，系统覆盖目录没有该型号的现有文件。验证包只向 `/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-30ae/DisplayProductID-e499` 提供一条 `scale-resolutions`。该条目是大端 `UInt32` 序列 `3840, 2160, 1`，对应 1920 × 1080 逻辑尺寸。安装器会拒绝覆盖不同内容的配置。macOS 需要管理员授权安装，并在系统识别档位后才能由 QuietFacet 选用。读回条件为逻辑 1920 × 1080 和渲染 3840 × 2160，分别记录名义与链路刷新率。 [Acuity 原生缩放说明](https://github.com/paulhkang94/acuity#how-it-works) · [原生覆盖编码实测](https://github.com/ac50/machidpi/blob/main/scripts/native-hidpi.sh)

1.1 配置同时提供 1920 × 1080、2048 × 1152 和 2560 × 1440 的 2× 条目。重启后，前两种尺寸的 60 Hz 和 100 Hz 可从 Core Graphics 枚举。2560 × 1440 的 2× 档保留在 WindowServer 模式表内，两种刷新率均通过 SkyLight 会话事务短时切换，读回 5120 × 2880 并恢复原模式。QuietFacet 仅对实测的系统构建 `26B131` 和显示器型号 `30ae:e499` 补充此档，使用当前系统记录和既有确认、恢复流程。 [读回与回退记录](../verification/macos-27.md#显示页与-1920--1080-hidpi-复测)
