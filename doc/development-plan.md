# QuietFacet 开发计划

版本 v0.14 · 2026-12-02

> 每个任务用复选框跟踪。完成条件由自动化结果或真机记录确认。

**目标** 交付面向 Apple Silicon、macOS 27 的原生 QuietFacet，覆盖快捷截图、访达右键与显示控制。

**架构** 单一 `.app` 内嵌独立 Finder Sync 扩展。主应用持有设置、会话和系统能力。扩展通过 App Group 读取配置，并将需用户交互的动作交给主应用。

**技术栈** Command Line Tools、SwiftPM、Swift 6.4 系列编译器、Swift 6 语言模式、macOS 27 SDK，纯 AppKit 原生界面，ScreenCaptureKit、Core Graphics、Vision、Image I/O、Finder Sync 和 IOKit。

**设计依据** [需求设计](requirements.md) · [逻辑设计](design/logic-design.md) · [开发设计及语言选型](design/development-design.md) · [macOS 原生技术核对](design/development-design.md#macos-原生技术核对) · [可点击原型](design/interaction-prototype.html)

## 全局约束

- 应用与访达扩展使用 Swift，应用界面统一采用 AppKit。HTML 可点击原型保留在设计文档中。
- 本地开发和构建使用 Command Line Tools 与 SwiftPM。通过 `xcode-select -p`、`xcrun swift --version` 和 `xcrun --sdk macosx --show-sdk-version` 记录工具链，并用 `swift package dump-package` 核对 `Package.swift` 的 Swift 6 语言模式和 macOS 27 部署目标。
- 已核对的 Command Line Tools 尚未提供 Swift 7 语言模式。正式版命令行工具提供该模式后，按 P08 评估迁移、签名构建和同机资源实测，再决定是否切换。 [开发设计的选型说明](design/development-design.md#编译器版本与语言模式)

- 首发运行基线为 macOS 27、Apple Silicon `arm64`，支持简体中文、英文和系统／浅色／深色外观。设置窗口按需打开，关闭后隐藏 Dock，按用户偏好保留菜单栏图标，全局快捷键继续有效。
- 截图设置页只列模式与快捷键。编辑、OCR 和输出在快捷键或菜单触发的独立截图会话中完成。首发区域截图按单显示器设计，支持从混合缩放的任一显示器取图。
- 图像、OCR、文件与偏好在本地处理。原始截图和识别结果保留在会话内存。访达文件发布尊重用户授权，目录传给终端时保持原始路径语义。
- 全局快捷键、访达扩展与终端适配先验证实际行为。显示控制使用 IOKit 公开接口读写未获 Apple 公开兼容性承诺的驱动属性，两项开关初始均保留系统状态。首发仅对 P07 通过的功能与设备组合开放写入。
- Release 目标是待机平均 CPU ≤ 单核 0.2%、待机进程合计 physical footprint ≤ 50 MiB、安装后的 `.app` ≤ 15 MiB。5K 峰值首轮实测后定预算。

## 顺序与交付

| 里程碑 | 依赖 | 可交付结果 |
| --- | --- | --- |
| M0 原生能力验证 | P00 | 编译环境、签名探针和真实可用范围。 |
| M1 工程与基础截图 | P01 → P02 | 可打开和关闭设置，可在后台按独立快捷键完成截图。 |
| M2 截图编辑、访达和显示 | 截图 P03 → P04，访达 P05 → P06，显示 P07 | 各能力独立验收，入口可在主应用联动。P05 和 P07 以 P00 与 P01 为前置。 |
| M3 首发构建 | P01 到 P07 → P08 | 满足需求、签名和资源预算的可安装候选包及兼容清单。 |

交付顺序按依赖安排。实际日期取决于真机、签名权限与开发人力。截图、访达与显示三条工作线可独立验证，合并发布时使用同一版本的共享配置。

## 优先审查的失败路径

- 快捷键注册冲突和输入法变化时保留原键，并准确显示实际已注册的绑定，由 P00、P01 验证。
- 不同缩放比例、负屏幕坐标和截图中途拔屏时，像素坐标正确且会话可取消，由 P02 验证。
- OCR 运行期间改变选区或打码后，只接受同一版本结果，由 P04 验证。
- 访达目标卷只读、同名并发创建或一次性请求重复交付时保留已有文件，由 P05 验证。
- 终端启动数据含空格、中文、引号和特殊字符时保持目录，驱动部分失败时不误写其他显示器，由 P06、P07 验证。

## P00 工具链与系统探针

**计划位置** `Probes/`、`Scripts/`、`doc/verification/macos-27.md`。**负责人角色** macOS 开发、扩展开发、显示开发和发布。

**已验证** 本机以 Command Line Tools 的 Swift 6.4.2 和 macOS 27.2 SDK 构建 arm64 Release 宿主与沙盒 Finder Sync 扩展。命令行临时签名、嵌套签名校验、系统注册和启用均通过。Finder 实际启动扩展并调用目录观察回调。 [复跑方式与真机结果](verification/macos-27.md#访达扩展命令行验证)

- [x] 在 Apple Silicon 真机记录 Command Line Tools、Swift 编译器、SDK 和 `Package.swift` 的实际生效设置。验证 AppKit Release 包可以从命令行构建、签名并启动。
- [x] 用 `Scripts/check-finder-probe.sh` 打包 `.app/Contents/PlugIns/*.appex`，先签扩展再签宿主，验证系统注册与 Finder 目录观察回调。
- [x] 验证 Carbon 注册冲突会保留旧键、长按事件只触发一次，以及 ScreenCaptureKit 探针未获授权时停在权限状态、授权后能真实取帧。 [实际取帧](verification/release.md#六种截图实际取帧)
- [ ] 用物理键盘验证系统保留键，以及由其他应用前台触发的注册、替换、长按与隐藏窗口交互。
- [x] 修复 Finder Sync 沙盒回退监控目录。用产品扩展在真实「文稿」中观察到目录事件。 [Finder 真机记录](verification/release.md#finder-真机右键验收)
- [ ] 在 Finder 中打开测试文件的右键菜单，并点击「QuietFacet · 拷贝路径」，核对菜单回调和剪贴板写入。
- [ ] 使用同一 Apple Team ID 的签名和授权 App Group 复验主程序写设置、扩展读设置写回执、主程序重新启动后读回。临时签名下受保护容器写入已实测被拒，已有指定签名身份和组 ID 的命令行入口。 [App Groups 双向验证](verification/macos-27.md#app-groups-双向通信)
- [x] 验证 macOS Terminal 指定目录打开。真实 shell 的工作目录保留中文、空格、单引号、加号和 `&`。
- [ ] 真机验证系统 Terminal 已有窗口时的标签页偏好及无窗口时的回退。
- [ ] 用签名探针分别检查 `enableDither` 和 `uniformity2D` 的原值读取、有限写入、写后读回和恢复。每次改变后恢复原始值并读回确认。记录应用版本、机型、macOS 构建、显示器类型和连接方式。属性缺失、原值不可读或设备身份不明时跳过写入，记录原因供 P07 选择候选组合。
- [x] 记录本机驱动读取、写入、恢复与禁用状态。首发支持清单等待面板效果、唤醒重连与内建屏证据。 [当前真机结果](verification/macos-27.md#当前真机结果)

**完成条件** 工具链能构建签名的最小样包，编译器完整版本和 Swift 6 语言模式均有构建记录，系统能力有可复跑的结果，P01 至 P07 使用已验证或明确待验证的边界。

## P01 原生外壳、设置与快捷菜单（R01、R02、R08）

**计划位置** `Package.swift`、`Sources/App/Lifecycle/`、`Sources/App/Hotkeys/`、`Sources/App/Settings/`、`Sources/Shared/`、`Resources/Localizable.xcstrings`、`Tests/QuietFacetTests/ShortcutTests.swift`。

- [x] 用 SwiftPM 的 `Package.swift` 维护 AppKit 主应用、共享代码和测试目标。所有 Swift 目标统一使用 `swiftLanguageModes: [.v6]`。用 AppKit 原生控件实现通用、截图、访达和显示四页设置。按需创建设置窗口，关闭时释放其窗口和视图控制器。
- [x] 通过 AppKit 生命周期验收和快捷键测试覆盖图标可见性、空快捷菜单的设置和退出、冲突保留旧绑定及长按只触发一次。
- [x] 实现六项键位表、录入、清除及重启恢复。接好菜单项显隐、两个显示开关映射、中英文和三种外观。菜单使用 AppKit 原生勾选和快捷键布局，待真机确认视觉对齐。
- [x] 按交互原型补齐顶部四页导航、截图行内录入与清除、通用快捷项、访达菜单预览与两个偏好表单、显示控制分组。核对简中、英文、浅色和深色样张。 [原型界面回归](verification/release.md#原型界面回归)
- [x] 将设置外壳更新为 macOS 原生侧栏和统一工具栏。访达预览并入设置行，系统开关和分组表单用于各页。验收侧栏换页、标题同步与快捷菜单显隐。 [macOS 原生样式](verification/release.md#macos-原生样式)
- [x] 为侧栏与顶部快捷菜单补充玻璃材质，固定「偏好设置…」于首项，打包包含高清图标的候选包。通用设置增加登录项和可恢复默认的截图提示文字颜色。 [界面与图标](verification/release.md#液态玻璃与图标) · [登录与提示](verification/release.md#登录时启动与截图提示)
- [x] 在快捷菜单加入「隐藏菜单栏图标」，验收菜单动作、偏好持久化和从通用设置恢复。 [菜单隐藏验收](verification/release.md#隐藏菜单栏图标)
- [x] 将快捷菜单入口集中在菜单栏。用原生关闭按钮验证设置窗口关闭后保留状态项，并通过状态菜单重新打开设置。 [右键操作与关闭窗口回归](verification/release.md#右键操作与关闭窗口回归)
- [x] 用 Release 运行设置生命周期验收并记录打开前、切换各页和关闭后三秒的内存。访达模板设置采用 AppKit 可复用表格单元。 [设置窗口与内存](verification/release.md#设置窗口与内存)
- [ ] 在桌面实际操作 Spotlight 重开、主动退出及菜单文字视觉对齐。设置重开的 AppKit 委托回调已通过自动化验收。

**完成条件** 开发样包可打开设置并在隐藏状态栏时收到快捷键，菜单、偏好与生命周期测试通过。

## P02 六种截图与系统权限（R02）

**依赖** P01。**计划位置** `Sources/App/Capture/`、`Tests/QuietFacetTests/CaptureCoordinatorTests.swift`、`Tests/QuietFacetTests/CaptureGeometryTests.swift`。

- [ ] 验证单屏、负坐标副屏、1×／2× 混合缩放、找不到上次区域、延时中取消或拔屏、截图权限拒绝的结果。
- [x] 实现 `CaptureCoordinator.start(_:)`、`ScreenCapturing.capture(_:)` 和单会话版本检查。快捷键及菜单进入相同模式处理。选择期间保持会话原有前后台状态。
- [x] 真机验证区域、窗口、全屏、固定尺寸、上次区域和延时全屏的实际取帧与成片。六种模式均通过尺寸及测试图校验。 [实测矩阵](verification/release.md#六种截图实际取帧)
- [ ] 真机用六个物理快捷键从其他应用触发各模式，验证混合缩放、多屏定位和浮层隔离。

**完成条件** 六种模式均可独立触发，截图失败、授权与取消可从系统交互正常回退。

## P03 编辑、剪贴板、PNG 与贴图（R03）

**依赖** P02。**计划位置** `Sources/App/Editing/`、`Sources/App/Output/`、`Tests/QuietFacetTests/ImageRendererTests.swift`。

- [x] 用固定像素输入验收圆角透明、阴影范围、裁切和含马赛克在内的九种标注。新增撤销顺序测试，验证撤销选区和样式时复用原始帧。
- [x] 实现单一 `ImageRenderer.render(_:)`、工具条、选区样式和屏幕边缘避让。接入 `CaptureOutput.writeImage(_:to:)`、`copyImage(_:)` 和 `pinImage(_:)`。
- [x] 按原型区分标注与输出工具，并提供原生选区样式面板、延时倒计时和 OCR 结果布局。用合成图像检查 AppKit 浮层布局。 [原型界面回归](verification/release.md#原型界面回归)
- [x] 在工具条使用勾号复制，并接入手动滚动取帧、向下拼接和继续编辑。验证重复帧、倒滚、失去重叠和底部新增像素行。
- [ ] 在浏览器、访达和外接屏上验证真实长截图流程及峰值内存。
- [ ] 对同一成片比较 PNG、备忘录和 Pages 粘贴结果以及置顶贴图。验证直接复制、直接保存、保存取消继续编辑、Esc 保留原剪贴板、贴图关闭释放成片。

**完成条件** 当前版本所列编辑功能都可完成，三个输出入口基于同一合成结果。

## P04 本机文字识别（R04）

**依赖** P03。**计划位置** `Sources/App/OCR/`、`Tests/QuietFacetTests/OCRSessionTests.swift`。

- [x] 验证选区和编辑变化、关闭会话或开始新会话后，旧版本识别结果失效。
- [ ] 在真实编辑窗口验证 OCR 失败重试、迟到结果弹窗、马赛克后识别、复制前保留剪贴板及复制纯文本。
- [x] 实现 `TextRecognizing.recognize(_:)` 与 Apple Vision 适配，接入选中文字和复制全部。按 `sessionID` 与成片版本过滤结果。
- [x] 在测试进程网络访问被禁用时，用生产 Vision 适配器验收简中、英文、混排、无文字和完全遮盖的像素输入，记录系统支持列表。 [本机 OCR 与自动化](verification/release.md#本机-ocr-与自动化)

**完成条件** OCR 全程本机运行，功能状态满足设计且证据可复查。

## P05 访达菜单与文件模板（R05、R08）

本地临时签名包 0.1.1 已验证共享设置和两类菜单请求的进程间传递，授权 App Group 发布验收继续按 P00 跟踪。 [本地包的终端与新建文件入口](verification/release.md#本地包的终端与新建文件入口)

**依赖** P00 与 P01。**计划位置** `Sources/FinderExtension/`、`Sources/App/Finder/`、`Sources/Shared/FinderSettingsSnapshot.swift`、`Resources/FileTemplates/`、`Tests/QuietFacetTests/FinderCreationTests.swift`。

- [x] 验证文件名、扩展名、模板缺失、同名并发、只读、目录失效、过期／损坏请求及并发重复领取。八个并发消费者对同一请求只有一个领取成功。只读或目录失效不留下临时文件。
- [x] 将产品 Finder Sync 目标接入 SwiftPM 和命令行打包脚本，沿用 P00 已验证的扩展入口、嵌套布局和签名顺序。
- [ ] 用产品签名配置验收实际 App Group 读写、一次性请求交付、扩展退出及唤起。按目标目录验证一级菜单、外置卷和控制访问权限。
- [x] 实现目标目录解析、共享设置读取、文件创建、一次性请求领取、菜单层级、图标、启用、重排和「通过窗口新建」。主应用通过选取目录保存可撤销的安全范围书签。扩展按系统挂载事件更新外置卷观察范围。
- [ ] 为 14 种类型提供可打开的有效模板。默认勾选 `.txt`、`.md`、`.docx`、`.xlsx` 和 `.pptx`。逐项在对应桌面应用打开与编辑。验证成功后打开文件和音效，失败状态保留有效文件。
- [ ] 在桌面、文稿、授权目录和已验证外置卷试用签名扩展。检查外置卷待生效与用户主动重载，中英文同步以及一级菜单受限时的子菜单入口。

**完成条件** 支持范围和 14 种模板均有实际验证记录。未能通过的首发模板或目录标明受影响需求。

## P06 访达路径与终端（R06）

**依赖** P05，并使用 P00 的 Terminal 探针。**计划位置** `Sources/App/Finder/TerminalLauncher.swift`、`Sources/FinderExtension/`、`Tests/QuietFacetTests/TerminalLauncherTests.swift`。

- [ ] 以空白处、文件夹、文件和含空格、中文、引号的路径编写区分目标的用例。测试终端不存在、无权访问、标签页不可用与回退。
- [x] 实现纯文本拷贝路径、终端启动方案及图标和标签页偏好。终端路径通过目录 URL 或独立参数传递。设置提供七个候选，默认仅开放已验证的系统 Terminal。其他终端需要命中随包版本清单才可用。 [终端验收](verification/release.md#终端与访达请求)
- [ ] 在 Terminal 和计划支持的第三方版本分别检查工作目录、新窗口、已有窗口新标签页、权限提示和原有应用窗口状态。

**完成条件** 图示的首发 Terminal 流程可真实运行。有明确的第三方终端和标签页支持矩阵。

## P07 显示开关与恢复（R07）

**依赖** 首发整合依赖 P00 与 P01。当前可独立构建 [显示面板与探针](verification/macos-27.md#本地构建与探针)，真机证据见 [当前真机结果](verification/macos-27.md#当前真机结果)。

**实现位置** `Sources/App/Displays/`、`Sources/DisplayPanel/` 和 `Sources/DisplayProbe/`。**回归位置** `Tests/DisplayControlTests/`。

- [ ] 用模拟驱动验证用户未操作、属性缺失、原值不可读、设备身份不明和组合未验证时的写入限制。检查读回不匹配或部分设备失败时按设备报错，以及重复唤醒合并、恢复成功或退出后停止自动重应用。
- [x] 实现 `DisplayController.set(_:enabled:)` 和 `restore()`，由显示页和两个默认可见的菜单开关共享读回状态。验证实验性 `uniformity2D` 只在通过验证的内建屏可操作，外接屏保持禁用。
- [ ] 在 Apple Silicon 真机用目标渠道的签名 Release 候选包逐项验证。记录每组原始值、写入目标、写后读回和恢复后读回。覆盖休眠唤醒及适用的外接屏拔插，检查设备重识别、偏好重应用和恢复后的状态。
- [ ] 在相同显示条件下，用固定画面对比 `enableDither` 切换前后的面板实际输出。记录采集方法与结果。将 R07 的证据和限制写入 `doc/verification/macos-27.md`，按机型、macOS 构建、显示器和连接方式分别标记通过、失败或待验证。

**完成条件** 每个列入首发支持矩阵的组合满足 [显示控制边界](design/development-design.md#stillcolor-显示控制边界)。未通过或未验证的组合显示「不支持」并禁用写入。某项能力没有通过组合时，记录 R07 的影响并提交首发范围评审。

## P08 整体回归、性能与候选分发（R01–R09）

**依赖** P01 到 P07。**计划位置** `doc/verification/macos-27.md`、`doc/verification/release.md` 和命令行构建、签名及发布包输出。

- [x] 使用 `swift test` 运行工程测试，单模块回归用 `--filter`。当前 Command Line Tools 的 Swift Testing 宏加载参数见 [本机测试方式](verification/macos-27.md#自动化回归)。
- [x] 用前一轮本地 Release 构建采样 300 秒待机。主应用与已加载扩展的 CPU 增量为 0.06 秒，采样末尾合计 physical footprint 为 20.19 MiB。 [资源记录](verification/release.md#待机资源)
- [ ] 测量 WindowServer 空跑对照、连续 20 次截图后的 physical footprint、5K 峰值和缓存增长。以文档预算判断，超出时使用 Instruments 定位并重测。
- [x] 用 `swift build -c release --arch arm64` 和打包脚本生成 `.app` 与内嵌 `.appex`。用 `otool -L` 及资源清单核对仅包含所需原生框架和产品资源。
- [x] 增加命令行本地 ZIP 和正式发布流程。本地 ZIP 验证解包及嵌套签名。正式发布入口要求 Developer ID、App Group 和钥匙串公证配置。 [发布包](verification/release.md#发布包)
- [ ] 在干净 macOS 27 环境安装签名候选包。检查扩展启用与更新、屏幕录制权限、Finder 目标目录、显示恢复、后台重开、深浅色、中英文和剪贴板。站外包用命令行 `codesign` 从扩展向宿主依次执行 Developer ID 签名，用 `xcrun notarytool` 提交、`xcrun stapler` 装订，再验证 Gatekeeper 与 App Group。当前环境没有可用的 Developer ID 签名身份，尚未提交公证。 [Apple 命令行签名指南](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)
- [ ] 按 P07 的签名候选包验证记录核对发布说明中的显示支持范围。若上架 Mac App Store，按审核规则 2.5.1 核对驱动能力是否满足公开 API 要求。无法确认时，验收商店构建已排除对应写入能力。 [App Store 审核规则](https://developer.apple.com/app-store/review/guidelines/#software-requirements)
- [ ] 输出需求编号对应的验收记录、支持矩阵和资源结果。对首发待定项给出明确支持范围。后续的多窗口合成、带壳截图与用户模板导入独立排期。

**完成条件** 交付可安装候选包、可复查验收记录和支持清单。未达到的预算或首发需求有可定位的阻塞原因及评审决定。

## 本地候选包结果

已通过命令行构建原生 AppKit 主程序与内嵌 Finder 扩展。本轮 22 项自动化、7 项设置生命周期检查和 5 项禁用网络的 OCR 样本通过。六种截图已通过真实取帧，系统 Terminal 已核对真实工作目录。首发仍需完成 Finder 真实点击、授权 App Group、生产包屏录及物理快捷键、未验证模板与终端、显示器兼容性、连续截图资源及 Developer ID 公证。 [本地候选包验收](verification/release.md)

## 外接显示器音量集成

**目标** 在「显示」设置中按需开启外接显示器音量控制，并在 LEN-A570-B-C 上验证拔插与睡眠唤醒。已通过真机的虚拟输出方案作为实现基础。 [音频探针记录](verification/external-display-audio-probe.md)

- [x] 在主应用复用 Swift 音频转发，默认关闭。用系统安装器安装独立 HAL 组件，获得虚拟回环的系统音频输入授权，再注册可选输出并启用转发。
- [x] 用设备 UID 识别恢复目标，监听 Core Audio 设备和默认输出变更及 AppKit 睡眠事件。失去显示器时恢复可用输出，重新连接或唤醒后重建转发。保留用户后来选择的输出。
- [x] 用签名本地候选包验证开关、禁用后的输出恢复、物理拔插、系统睡眠和唤醒。逐项记录默认设备和实际播放信号。 [主应用验收记录](verification/external-display-audio-probe.md#主应用集成)

### 音频组件第二版

- [x] 让 Swift HAL 设备仅发布音频输出。用 XPC 验证签名并交接匿名共享缓冲区，从驱动的播放回调写入，主应用只打开物理输出。保留现有主音量与静音控制。
- [x] 检测旧组件并提供更新入口。移除主应用的麦克风权限文案、授权检查与签名权限，保留按 UID 恢复输出的规则。
- [x] 用升级候选包核对零输入流、无麦克风授权要求、系统滑块与实体音量键。复验物理拔插、系统睡眠唤醒及同一路由的可听播放。 [仅输出驱动模式验收](verification/external-display-audio-probe.md#仅输出驱动模式)

## 需求追踪

| 需求 | 实现任务 | 主要验收 |
| --- | --- | --- |
| R01 | P01、P08 | 菜单显隐、键位独立、后台重开与主动退出。 |
| R02 | P00、P01、P02、P08 | 六种模式、冲突、后台、权限和混合缩放。 |
| R03 | P03、P08 | 九种标注、透明成片、复制／保存／贴图。 |
| R04 | P04、P08 | 离线中英混排、打码、失败与迟到结果。 |
| R05 | P00、P05、P08 | 目录覆盖、模板有效性、图标与外置卷。 |
| R06 | P00、P06、P08 | 路径保真、工作目录、窗口／标签页支持。 |
| R07 | P00、P07、P08 | 按功能和设备组合核对原值读取、写后读回、恢复、面板效果、唤醒重连及发布限制。 |
| R08 | P01、P05、P08 | 简中和英文、外观、扩展同步及系统辅助能力。 |
| R09 | P00、P08 | 签名安装、CPU、内存、体积、临时数据。 |
