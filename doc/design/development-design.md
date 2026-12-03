# QuietFacet 开发设计

版本 v0.13 · 2026-12-02

本设计实现 [需求设计](../requirements.md) 和 [逻辑设计](logic-design.md)，执行顺序见 [开发计划](../development-plan.md)。现有 HTML 原型用于设计评审。原生工程使用 SwiftPM 与 Command Line Tools。显示面板和 Finder Sync 探针已在本机通过命令行构建与临时签名。 [访达扩展验证记录](../verification/macos-27.md#访达扩展命令行验证)

## 开发语言与框架选型

首发使用 **Command Line Tools 提供的 Swift 6.4 系列编译器，启用 Swift 6 语言模式**，使用 macOS 27 SDK，面向 Apple Silicon arm64。应用与访达扩展代码使用 Swift。设置、菜单、窗口、截图浮层、编辑、OCR 结果与贴图使用 **AppKit**，访达菜单由 Finder Sync 渲染。 [Apple Xcode 27 发布说明](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes) · [Apple Liquid Glass 指南](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)

设置窗口由 `NSWindowController` 管理，使用 AppKit 标准控件与布局实现四页设置。设置窗按需创建，关闭后释放窗口及其视图控制器，已提交偏好由 `SettingsStore` 持有。单一 UI 框架简化窗口生命周期与事件管理。资源占用以签名后的 Release 样包实测为准。

发布目标的界面依赖限于 AppKit 和所需 macOS 系统能力。SwiftUI、WebKit／`WKWebView`、Electron 和 HTML／CSS／JavaScript 界面资源均在目标范围之外。`doc/design/interaction-prototype.html` 保留在文档目录供设计评审。访达提供的 `.html` 新建文件模板属于文件数据。

### 编译器版本与语言模式

| 项目 | 项目约定 | 作用与检查方式 |
| --- | --- | --- |
| Swift 编译器 | Command Line Tools 提供的 Swift 6.4 系列，完整补丁版本以 P00 的记录为准 | 决定实际执行编译、诊断、优化与代码生成的工具版本。运行 `xcrun swift --version` 查看。 |
| Swift 语言模式 | Swift 6（`swiftLanguageModes: [.v6]`） | 决定该目标采用的语言语义和编译期检查规则。Swift 6 模式启用完整的并发数据竞争安全检查。用 `swift package dump-package` 核对包的语言模式。 |

同一版本的编译器可以支持多种语言模式。编译器随 Command Line Tools 更新，语言模式由 SwiftPM 清单独立控制。 [Apple Xcode 工具链支持矩阵](https://developer.apple.com/xcode/system-requirements) · [Swift 版本兼容性](https://docs.swift.org/latest/documentation/the-swift-programming-language/compatibility/) · [Swift 6 并发检查迁移指南](https://www.swift.org/migration/documentation/swift-6-concurrency-migration-guide/enabledataracesafety/)

**暂缓采用 Swift 7。** 已核对的 Command Line Tools 尚未提供 Swift 7 语言模式。首发以命令行工具建立可复现的开发、签名和真机构建基线。语言大版本本身无法证明 CPU、内存或安装体积的收益，资源预算以同机 Release 构建实测为准。正式版命令行工具提供 Swift 7 语言模式后，评估迁移改动，并复验签名、快捷截图与 OCR、访达扩展、显示控制和资源预算，再决定是否切换。 [Apple Xcode 工具链支持矩阵](https://developer.apple.com/xcode/system-requirements)

### macOS 原生技术核对

主应用和访达扩展以 Swift 编写，界面统一采用 AppKit。下表按 Apple 公开接口、外部应用适配和显示驱动实现区分各能力的支持范围。

| 能力 | 技术选型 | 兼容性与验证 |
| --- | --- | --- |
| 工具链与分发 | Command Line Tools、SwiftPM、macOS 27 SDK、Apple Silicon arm64、Developer ID 签名与公证 | 使用 Apple 官方构建与分发工具。通过命令行生成签名 Release 包，并核对依赖、资源和安装行为。 [Xcode 支持矩阵](https://developer.apple.com/xcode/system-requirements) · [macOS 分发](https://developer.apple.com/macos/distribution/) |
| 设置、菜单、窗口与本地化 | AppKit、SF Symbols、系统外观、String Catalog | 使用 Apple 原生控件与资源。设置窗口按需创建并在关闭后释放，菜单和扩展按选定语言更新。 [AppKit](https://developer.apple.com/documentation/appkit) · [String Catalog](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog) |
| 全局快捷键 | Carbon / HIToolbox 的 `RegisterEventHotKey` | 本机 macOS 27.2 SDK 公开头文件 `CarbonEvents.h` 仍有该声明。以 P00 真机探针确认后台触发、冲突、系统保留键和重复按键。 |
| 截图、编辑与输出 | ScreenCaptureKit、Core Graphics、Image I/O、AppKit 和 `NSPasteboard` | 使用公开框架完成按需截图、合成、PNG 编码、贴图和系统剪贴板。截图权限通过 macOS 真机流程验收。 [单帧截图](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager) · [Image I/O](https://developer.apple.com/documentation/imageio) |
| OCR | Vision 的 `RecognizeTextRequest` | 本机处理。以断网真机样本验证简体中文、英文和混排，无需分发第三方 OCR 模型。 [Vision 文字识别](https://developer.apple.com/documentation/vision/recognizetextrequest) |
| 访达菜单、文件及配置 | Finder Sync、Foundation、App Groups、系统文件授权 | Finder Sync 原本用于监控目录，实际菜单层级、覆盖范围、外置卷写权限经签名样包验证。App Group 用于共享配置和请求，目标文件的访问权另按系统授权判定。 [Finder Sync](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html) · [App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [App Sandbox 文件授权](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) |
| 在终端中打开 | AppKit 的 `NSWorkspace`、系统 Terminal | 默认使用系统 Terminal。指定工作目录和标签页行为按应用及版本验证。iTerm、Warp 等仅适配用户已安装的应用。 [NSWorkspace](https://developer.apple.com/documentation/appkit/nsworkspace) |
| 显示控制 | IOKit 的 IORegistry 接口与设备驱动属性 | IOKit 属于 Apple 公开框架，Stillcolor 使用的具体属性没有公开兼容性承诺。首发范围以 [显示控制边界](#stillcolor-显示控制边界) 为准。 |
| 外接显示器音量 | Swift HAL 单向虚拟输出、匿名共享内存和 Core Audio 物理输出回调 | 同一安装包安装驱动和按需启动的本机 XPC 服务。服务用 macOS 的签名要求验证双方，并按进程 ID 和一次性令牌交接内存句柄。音频数据从驱动直接写入主应用映射的缓冲区。主应用通过稳定 UID 识别目标，监听音频设备变化和 NSWorkspace 睡眠通知。 [Apple HAL 示例](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in) · [Apple XPC 共享内存](https://developer.apple.com/documentation/xpc/xpc_shmem_create(_:_:)) |

## 工程与运行边界

```mermaid
flowchart LR
    User[用户] --> App[QuietFacet 主应用]
    Finder[系统访达] --> Extension[Finder Sync 扩展]
    Extension --> Group[App Group 配置快照和单次请求]
    Group --> App
    App --> Group
    App --> Capture[ScreenCaptureKit / Vision / Image I/O]
    App --> Displays[IOKit 显示适配器]
    App --> Output[系统剪贴板 / PNG / 终端]
    Extension --> Pasteboard[系统剪贴板]
```

| 工程单元 | 计划位置 | 所有权与约束 |
| --- | --- | --- |
| `QuietFacet.app` | `Sources/App/` | 设置、菜单栏、全局快捷键、截图会话、显示适配器、访达请求处理。UI 和会话状态由主线程入口统一控制。 |
| `QuietFacetFinderSync.appex` | `Sources/FinderExtension/` | Finder 加载的独立目标。读取配置、生成菜单、解析点击上下文和拷贝路径。提交新建与终端动作。 |
| `QuietFacetShared` | `Sources/Shared/` | 共享配置 DTO、快照和请求编码，以静态代码共享。依赖 Foundation，业务规则不依赖 AppKit 视图。 |
| 应用和扩展资源 | `Resources/` | `.xcstrings`、原生图标、有效文件模板及清单。模板按需读取。 |
| 自动化验收 | `Tests/QuietFacetTests/` | 纯逻辑、边界失败、可注入的系统适配器接口。Finder 菜单与权限使用签名真机样包补验。 |

一个 `.app` 内嵌系统加载的扩展，数据在本地处理。AppKit 生命周期与各能力模块随同一个安装包发版。设置需要变更时由主应用发快照，扩展无需加载截图、OCR 或显示代码。Finder Sync 本身面向同步目录场景，受监控目录、点击位置、一级菜单、写权限和分发方式均需用签名样包确认。 [Apple Finder Sync 指南](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html) · [Apple App Groups 配置](https://developer.apple.com/documentation/xcode/configuring-app-groups)

## 模块接口与系统能力

以下签名定义开发边界，类型由对应模块和测试在首个工作版本中建立。

| 模块与路径 | 入口与结果 | 实现边界 |
| --- | --- | --- |
| `Lifecycle`，`Sources/App/Lifecycle/` | `AppLifecycleController.showSettings()`、`closeSettings()` | 用 AppKit 控制 `.regular`、`.accessory` 与 `NSStatusItem`。设置窗按需创建，关闭后隐藏 Dock 和状态项。应用重开事件走 `showSettings()`。 |
| `Hotkeys`，`Sources/App/Hotkeys/` | `ShortcutRegistrar.replace(mode: CaptureMode, with: KeyChord?) throws` | 优先验证 SDK 中的 `RegisterEventHotKey`，只注册具体组合键。使用按下与释放事件去重，尝试注册新键成功后再解除旧键。设置录入期间屏蔽本应用触发逻辑。真机探针记录系统保留键和注册失败状态。 |
| `Capture`，`Sources/App/Capture/` | `CaptureCoordinator.start(_ mode: CaptureMode)`、`ScreenCapturing.capture(_ target: CaptureTarget) async throws -> CapturedFrame` | 一个截图协调器处理六种模式。调用系统屏幕录制权限 API 并验证拒绝与授权后重试。通过 ScreenCaptureKit 取单帧，确认目标窗口或显示器后用内容过滤器排除自有交互层。 |
| `Editing`，`Sources/App/Editing/` | `ImageRenderer.render(_ snapshot: EditSnapshot) throws -> RenderedImage` | AppKit 处理选区和画笔输入。Core Graphics 合成成片，渲染只读取不可变快照。撤销记录编辑指令或标注值，原图在会话内共享。 |
| `Output`，`Sources/App/Output/` | `CaptureOutput.writeImage(_ image: RenderedImage, to url: URL) throws`、`copyImage(_:)`、`pinImage(_:)` | Image I/O 编码 PNG。`NSPasteboard` 提供图像数据。贴图以独立浮动窗口持有成片，并释放原始截图会话。 |
| `OCR`，`Sources/App/OCR/` | `TextRecognizing.recognize(_ image: RenderedImage) async throws -> [RecognizedLine]` | 使用 Vision `RecognizeTextRequest`。按系统支持列表设置中英文识别，从编辑合成快照获取输入。调用方检查会话 ID 和版本，处理取消与过期。 |
| `Finder`，`Sources/FinderExtension/` 及 `Sources/App/Finder/` | `FinderContextResolver.resolve(_ context: FinderContext) throws -> FinderTarget`、`FileCreator.create(_ request: CreateFileRequest) throws -> URL` | 扩展处理菜单、原始路径和动作；主应用处理命名、模板发布、自动打开和音效。 |
| `Terminal`，`Sources/App/Finder/` | `TerminalLauncher.open(_ directory: URL, using preference: TerminalPreference) async throws -> TerminalOpenResult` | `TerminalOpenResult` 明确新窗口或标签页。按应用版本使用验证过的适配器。`NSWorkspace` 可打开目标应用，按目录启动和标签页仍需逐个验证。 |
| `Displays`，`Sources/App/Displays/` | `DisplayController.set(_ feature: DisplayFeature, enabled: Bool) async -> DisplaySnapshot`、`restore() async -> DisplaySnapshot` | 适配器负责 IOKit 读写，控制器串行调度、记录原值和确认读回。`enabled` 表示用户要求启用该控制功能，由适配器映射为硬件属性值。 |
| `Settings`，`Sources/App/Settings/` | `SettingsStore.commit(_ preferences: Preferences) throws`、`FinderSnapshotStore.read() throws -> FinderSettingsSnapshot` | 主应用是偏好唯一写入方。AppKit 控件将用户操作提交给存储，并按已提交状态刷新。扩展按已提交快照读取，语言与主应用共享。 |

使用 [ScreenCaptureKit 单帧截图](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager)、[Apple Vision 文字识别](https://developer.apple.com/documentation/vision/recognizetextrequest) 与 [NSWorkspace 文档](https://developer.apple.com/documentation/appkit/nsworkspace)。

### 截图与内存

- 用明确类型区分 AppKit 屏幕点、捕获像素和图像内部像素。以捕获目标实际的点像素换算及裁切边界为准。负坐标、副屏位置、混合 Retina 比例分别有回归样本。选区沿开始选择的显示器限制，记忆中保存显示器身份及有效边界。
- 普通会话按需获取冻结帧，编辑过程中使用目标图最小所需的缓存与区域重绘。单次 OCR、保存或复制基于同一逻辑成片。原图和位图在跨任务边界时只读转移，由应用明确持有寿命。OCR 和编码移出主线程。
- 权限被拒绝或取帧失败时释放捕获资源。新会话覆盖旧会话时取消旧任务。异步回调只有在会话 ID 和版本匹配时提交。遮罩、工具条、倒计时和尺寸信息走窗口层，隔离于成片。

### 访达、授权与跨进程处理

1. 主应用将 `FinderSettingsSnapshot` 按版本原子写入 App Group。字段包括 `schemaVersion`、`revision`、语言、监控范围、模板类别和启用顺序、菜单图标、外置卷与终端偏好。扩展保存最后一次可读快照，内容损坏时使用可解释的安全默认值。
2. Finder 通过扩展主类中对应的动作方法触发点击。扩展在动作回调中向 Finder 读取目标 URL，各模板使用独立的动作方法。拷贝路径直接写纯文本，创建文件与打开终端生成 `FinderActionRequest`，包含 `requestID`、有限动作枚举、目标文件 URL、可选模板 ID 和创建时间。主应用经显式定向唤起后领取请求。App Group 或本地专用目录保存一次性请求文件，唤起 URL 只携带请求 UUID。
3. 主应用一次只领取同一请求。拒绝未知动作、过期请求、非文件目标和不可访问目录。正在处理的请求如果因进程退出而中断，显示可重试状态，并由用户重新发起。新建在同目录准备模板后独占发布目标，保留任何已存在的文件。失败删除临时文件。目标卷无法提供所需语义时返回明确错误。
4. 外置卷默认关闭。扩展或主应用只访问目标用户授权的目录，验证适当的安全范围书签或其他公开授权路径。只读、同名、目录变化、扩展禁用等均独立返回失败状态。核验证书、App Group 权限与沙盒配置后接受实现。

临时签名本地包将相同的快照和一次性请求协议放在用户的 `~/Library/Application Support/QuietFacet/FinderLocal/`。Finder Sync 保持沙盒，仅为这个通信目录声明读写权限。定向唤起 URL 仍只携带请求 UUID，目标范围和动作由主程序验证。带授权 App Group 的发布构建使用系统容器。 [Apple App Sandbox 文件路径例外](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/AppSandboxTemporaryExceptionEntitlements.html)

目录始终作为路径参数传递。终端集成按已安装且验证过的应用、版本和工作目录能力开放。无法保证安全传递时停在错误提示。标签页能力与有没有现有窗口分别判断。Terminal 优先验证，其他候选分别标记验证结果。

### Stillcolor 显示控制边界

`IORegistryEntrySetCFProperty` 是公开的 IOKit 接口。`enableDither` 和 `uniformity2D` 是 Stillcolor 读写的驱动属性，Apple 未公开承诺它们在各机型和 macOS 构建上的存在、含义或可写性。`enableDither` 仅覆盖经验证的内建或外接显示器组合，显示面板自身的 FRC 仍可能存在。`uniformity2D` 是独立的实验性能力，仅对经验证的内建显示器开放，默认关闭。两项功能初始均保留系统状态。 [Apple IOKit 接口](https://developer.apple.com/documentation/iokit/1514882-ioregistryentrysetcfproperty) · [Stillcolor 实现](https://github.com/aiaf/Stillcolor/blob/main/Stillcolor/Stillcolor.swift)

首发按功能分别维护支持矩阵。每条记录包含 Mac 机型或芯片、macOS 构建号、显示器型号与内建／外接类型、外接连接方式，以及候选包版本、渠道和签名配置。仅当签名 Release 候选包满足以下条件，才将对应组合列为支持。

1. 读取同一设备的原始值，写入目标值后读回匹配，主动恢复后再次确认读回等于原值。无法读取原值或确认设备身份时保留系统状态。写入或读回失败时显示失败或部分应用状态。
2. 休眠唤醒及适用的拔插重连后重新识别设备和能力。仅在已知支持、可确认设备身份且用户偏好仍有效时重新应用。恢复后取消相应的自动重应用。
3. `enableDither` 在固定画面和相同显示条件下记录面板实际输出对比及采集方法。驱动读回用于验证属性状态，输出对比用于验证显示效果。`uniformity2D` 额外确认外接屏始终不可操作。

属性缺失或组合未验证时显示「不支持」，禁用对应写入。在首发目标范围内，某项能力若没有通过组合，记录 R07 的影响并交由产品评审决定是否延期该能力。验证顺序见 [P07 显示开关与恢复](../development-plan.md#p07-显示开关与恢复r07)。

站外分发先用 Developer ID 签名、公证和实际候选包验证。若计划上架 Mac App Store，按审核规则 2.5.1 单独确认显示驱动实现符合公开 API 要求。无法确认时，商店构建排除对应写入能力。 [Apple macOS 分发](https://developer.apple.com/macos/distribution/) · [App Store 审核规则](https://developer.apple.com/app-store/review/guidelines/#software-requirements)

### 后台与资源控制

- 主应用按系统事件唤醒，Finder 扩展只在系统启动其进程时工作。待机停止截图、OCR 和图像处理。退出解除快捷键、注销观察、取消会话和收起窗口。日志仅记录操作类别、错误码和必要的版本，省略截图、OCR 内容与用户路径。

## 验证与发布决策

| 开发假设 | 验证结果与负责人 |
| --- | --- |
| macOS 27 签名构建支持全局快捷键及后台窗口生命周期 | macOS 开发负责在使用 Command Line Tools 的 Apple Silicon 真机验证，覆盖同一组合键长按、后台和其他应用前台。 |
| Finder Sync 覆盖目标目录、提供可用菜单和受控写入 | 扩展开发负责签名安装、App Group 交换、手动启用和外置卷验证。Finder 的层级位置以真机结果为准。 |
| 驱动属性在目标组合上可读、可改、可恢复 | 显示开发和测试按 [显示控制边界](#stillcolor-显示控制边界) 逐项核验候选包并记录支持矩阵。 |
| 资源预算适用于最终交付形态 | 测试负责采样 5 分钟待机 CPU、空闲及反复截图后 physical footprint、5K 峰值、安装体积和磁盘临时数据。目标分别为单核 0.2%、50 MiB、实测设定峰值、15 MiB。 |
| 站外签名分发可用 | 发布负责人先评估 Developer ID、Hardened Runtime 和公证。用干净环境核验最终签名安装包、扩展启用和原生功能。Mac App Store 渠道依据能力和分发要求另行评审。 |

如关键验证不通过，先记录不可用的能力、可接受的降级和受影响的需求编号，再决定是否调整首发范围。 [Apple macOS 分发说明](https://developer.apple.com/macos/distribution/)
