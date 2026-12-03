# QuietFacet 本地候选包验收

测试环境为 Apple M5、macOS 27.2.1（26B131）、Swift 6.4.2、SDK 27.2、外接 Dell P2419H。使用 Command Line Tools 和 SwiftPM。当前签名身份查询结果为零。候选包使用本地临时签名，未提交公证。

## 复跑

```sh
./Scripts/build-app.sh
swift test --disable-xctest -Xswiftc -load-plugin-library \
  -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
./Scripts/check-lifecycle.sh
./Scripts/check-lifecycle.sh --visual
./Scripts/check-lifecycle.sh --login-item
./Scripts/check-offline-ocr.sh
./Scripts/package-release.sh --local
```

构建生成 `.build/Products/QuietFacet.app`，内含产品 Finder Sync 扩展。具有 Apple 签名身份和对应 App Group 时，通过 `QUIETFACET_SIGN_IDENTITY` 和 `QUIETFACET_APP_GROUP` 指定签名及 Team ID 前缀组。打包脚本由内到外签名并校验嵌套代码。

重新部署到系统或用户的“应用程序”目录后，首次启动会检查系统显示器 ICC 目录。仅将 QuietFacet 历史虚拟屏生成、且未对应在线屏幕或已注册描述文件的 ICC 移到废纸篓。成功后记录本次安装，检查失败则在下次启动重试。

## 已验证

| 项目 | 证据 |
| --- | --- |
| 原生打包 | arm64 Release 主程序与沙盒 Finder Sync 通过严格嵌套签名校验。使用 `otool -L` 检查 AppKit、Finder Sync、ScreenCaptureKit 和 Vision 依赖。 |
| Finder 运行 | 启用产品扩展后，系统启动了内嵌扩展进程，日志收到产品初始化事件。 |
| 设置和快捷键 | Swift Testing 验证六个默认键位、偏好持久化及菜单显隐模型。真实 Carbon 注册验证冲突时保留旧键并能释放绑定。 |
| 截图与编辑 | 固定像素夹具测试裁切、圆角透明度、阴影及九种标注渲染。系统独立剪贴板通过真实 PNG 写入和读取。 |
| 本机 OCR | 禁用测试进程网络访问后，生产 Vision 适配器通过五组像素样本。 |
| 新建文件 | 并发新建同名 JSON 只有一次成功。已有文件保留，目录无临时残留。验证 Finder 空白区域、目录及单文件的目标解析。 |
| Office 模板 | 本地生成并随包分发 `.docx`、`.xlsx`、`.pptx`，其 OOXML 压缩结构校验通过。Word、Excel、PowerPoint 分别打开测试副本并产生编辑锁，三个程序均持有对应文件句柄。纯文本、富文本、JSON、Markdown、HTML 由 AppKit 应用生成。 |
| Terminal | 原生 NSWorkspace 接口将目录交给系统 Terminal，独立查询新 shell 的实际工作目录与包含中文、空格、单引号、加号和 `&` 的测试路径相符。 |
| 显示安全 | 保留原有驱动验证和安全边界。外接 Dell 的 `enableDither` 已验证写入、读回和恢复，外接屏的 `uniformity2D` 写入被拒。 |
| 自动化 | 22 项 Swift Testing 测试、7 项 AppKit 生命周期检查和 5 组离线 OCR 样本通过。 |

## 六种截图实际取帧

2026-12-02 在 macOS 27.2.1 的 3200 × 1800 单显示器上执行。验收 App 获得系统屏录授权后，通过生产 `CaptureCoordinator`、ScreenCaptureKit 和成片渲染器抓取独立进程绘制的红蓝测试窗口。区域和窗口点击坐标由验收器提交，测试未调用系统剪贴板或保存屏幕图像。报告只包含尺寸和通过状态。

| 模式 | 原始帧（像素） | 成片（像素） | 关键检查 |
| --- | --- | --- | --- |
| 区域截图 | 3200 × 1800 | 560 × 300 | 定位测试图并校验选区的 Retina 像素尺寸 |
| 上次区域 | 3200 × 1800 | 560 × 300 | 输出尺寸和位置均与先前的区域一致 |
| 窗口截图 | 920 × 664 | 920 × 664 | 匹配测试窗口 ID，输出完整窗口画面 |
| 全屏截图 | 3200 × 1800 | 3200 × 1800 | 输出完整主显示器画面 |
| 固定尺寸 | 3200 × 1800 | 400 × 300 | 输出符合 400 × 300 像素预设 |
| 延时全屏 | 3200 × 1800 | 3200 × 1800 | 保持全屏尺寸，实际延时 3.14 秒 |

六种成片均通过测试图颜色检查。本轮覆盖实际取帧与合成，物理键盘触发、混合缩放多屏和屏幕边缘可视验收仍单独跟踪。

使用 `./Scripts/build-capture-acceptance.sh` 构建验收 App，打开脚本输出的应用。授权后选择「开始验收」。报告位于 `.build/LiveAcceptance/capture-results.json`。

## 截图保留右键菜单

区域和固定尺寸的回归测试通过生产截图协调器打开原生选区浮层。测试画面在浮层显示后切换颜色，用于模拟菜单收起。修复前两种模式都输出切换后的像素，修复后都在浮层显示前取帧并保留原始像素。真实右键菜单展开时按物理快捷键的复验仍待完成。

## 滚动长截图

截图工具条的复制操作显示为勾号。自动化检查验证勾号与长截图图标分别调用对应动作，并核对 Return 键和辅助提示。长截图会话的轮廓允许在原应用里滚动。完成后以原始像素尺寸进入编辑器，后续可复制图像或保存 PNG。

同进程的原生滚动测试窗口用 ScreenCaptureKit 获取首帧和三次滚动后的画面，再交给产品拼接器。图像由 640 × 440 像素拼接为 640 × 824 像素，宽度保持一致，新增高度与三个滚动位移相符。独立像素测试覆盖行顺序、重复帧、倒滚、无重叠时保留原进度，以及从重叠处继续拼接。外部应用的整条交互路径和峰值内存仍待真机复验。 [Apple 单帧截图 API](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager/captureimage%28contentfilter%3Aconfiguration%3Acompletionhandler%3A%29)

## Finder 真机右键验收

安装包在 Finder 共享配置的授权目录列表为空时，仍在访达的「桌面」文件夹右键菜单显示「在 Terminal 中打开」「拷贝路径」和「新建文件」。已验证三个开关默认开启、独立保存，以及根目录观察与操作授权隔离。

修复前，沙盒探针证实 Foundation 的两个主目录查询均返回与 POSIX 账户主目录不同的位置。产品扩展虽能启动，打开真实「文稿」时未收到目录观察事件。修复后使用 POSIX 用户记录确定监控根目录，同一机器上的产品扩展收到 Finder 的目录观察事件。

本轮使用临时签名的产品扩展和「文稿 → QuietFacet Finder QA → QuietFacet Finder Test.txt」。仅对这个验收文件，菜单将拷贝路径项标注为「QuietFacet · 拷贝路径」，以区分其他扩展。Finder 请求菜单与拷贝回调分别写日志。拷贝成功以系统剪贴板读回同一路径为准。实时菜单与点击证据仍在等待。

### 本地包的终端与新建文件入口

0.1.0 本地包没有配置 App Group，扩展因读不到快照而隐藏终端和新建文件入口。0.1.1 本地包使用专用通信目录，共享菜单偏好和一次性请求。在 macOS 27.2.1 上，主应用成功发布设置，使用相同权限的沙盒探针读回设置并提交终端及新建 `.txt` 请求，独立宿主进程成功领取两项请求。系统已注册并启用 0.1.1 扩展，Finder 加载新版并在打开桌面目录后发出目录观察回调。桌面空白处实际菜单和点击仍需手动复验。

复验发现测试包和解压包使用同一扩展标识，系统日志记录同一标识对应不同路径的启动冲突。将验证通过的 0.1.1 构建固定安装到 `/Applications/QuietFacet.app`，注销各项目测试包的扩展记录后，`pluginkit` 仅列出该安装目录的启用记录。Finder 从该目录加载扩展，并在打开桌面和文稿目录时发出观察回调。

将本机偏好、通信目录、缓存和扩展容器移入备份后，从默认设置重新注册并重启 Finder。系统日志记录到一次实际打开右键菜单，扩展仍无菜单返回记录。0.1.2 补齐 Finder Sync 扩展属性字典，在菜单入口与目标校验处添加诊断，日志记录菜单种类和跳过原因。新版以干净设置启动，只有一条扩展注册记录，29 项自动化测试通过。 [Apple Finder Sync 配置指南](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html)

0.1.2 在桌面右键时仍未收到菜单回调。同一 Finder 进程中，单独注册的沙盒对照扩展对临时本地子目录中的文件收到 `contextualMenuForItems` 与有效目标 URL，Finder 显示验证项，并调用了点击动作。该对照省去了产品设置、目录切换和动作通信。NewFile 和 Shellcut 在系统中已注册但禁用。Keka 启用时对照菜单正常。临时关闭 Keka 后，Finder 结束了其扩展请求，但测试窗口内未记录到新的右键操作，桌面交叉验证尚未完成。

桌面对照沿用已验证的最小扩展二进制，将监控目录换为用户的桌面目录。对照扩展收到 5 次 `contextualMenuForContainer` 回调，均带有目标 URL，菜单动作成功触发 3 次。0.1.3 在每个扩展进程启动时主动提交监控目录，之后由配置或卷变动更新，目录观察回调只记录事件。新版安装后收到并返回了 10 次右键菜单。两轮日志均未同步记录点击落在访达窗口还是壁纸层。29 项自动化测试通过。

同步采集鼠标点击位置类型和系统日志后，确认 0.1.3 在壁纸空白处的 4 次右键均触发 Finder 菜单，扩展收到 0 次回调。访达窗口里的 3 次右键中，有 2 次收到并返回菜单。最小扩展的分位置复验窗口内未捕获到点击，复验结束后已注销临时扩展并恢复产品注册。 [Apple 关于窗口背景菜单的说明](https://developer.apple.com/documentation/findersync/fimenukind/contextualmenuforcontainer)

用户在「访达偏好设置 → 授权目录」加入根目录 `/` 后，确认壁纸空白处恢复显示两个菜单项。随后读回配置确认根目录已添加，系统日志显示监控目录从 4 个变为 5 个，并记录多次菜单请求与返回。目前「授权目录」同时用于向 Finder 注册监控范围，以及在主应用执行动作时校验目标目录。目录书签用于点击动作后的文件操作。

## 终端与访达请求

系统 Terminal 已实测打开正确的工作目录。Warp、Warp Preview、kitty、Ghostty 已接入各自的 URI 或启动参数方案。iTerm 与 Prompt 的目录 URL 交付需要应用明确声明可打开文件夹。第三方终端还需命中 `TerminalCompatibility.json` 中的已验证版本和构建号。本轮该清单为空，设置仅开放系统 Terminal。参数测试覆盖空格、中文、引号、`&` 和标签页不可用时的回退。 [Warp URI](https://docs.warp.dev/terminal/more-features/uri-scheme/) · [kitty 启动参数](https://sw.kovidgoyal.net/kitty/invocation/) · [Ghostty 配置](https://ghostty.org/docs/config/reference)

用隔离目录模拟请求时，八个并发消费者中恰好一个原子领取成功，过期和损坏请求被拒绝。主应用保存和撤销用户选取目录的安全范围书签，独立探针确认书签创建成功。外置卷启用时，扩展订阅系统挂载和卸载通知。授权签名后的实际接力、书签跨次启动和外置卷创建仍需联测。

### 右键操作与关闭窗口回归

0.1.4 的产品扩展采用 Finder 动作回调提供的目标 URL。真机在「文稿 → QuietFacet Finder QA」点击打开 Terminal 和新建纯文本、Word，日志确认请求入队、主应用领取和执行成功。访达菜单移除设置入口，拷贝路径使用系统访达图标，新建文件入口由文字与子菜单箭头组成，文件类型仍显示各自图标。

Release AppKit 验收通过 17 项检查。原生关闭按钮关闭设置窗口并切换为后台运行，既有菜单栏状态项保持可用，从该菜单可重新打开设置。设置窗口右上角快捷菜单按钮已移除。

0.1.5 从具体文件类型直接新建。用已安装的主应用处理四项文件请求，在预置 `未命名.txt` 的目录内创建 `未命名 2.txt`、`未命名 3.txt`、`未命名 4.txt` 和 `未命名.docx`。核对了已有文件内容及 Word 模板结构。30 项 Swift Testing 测试通过，覆盖并发时自动命名和同名保护。

## 本机 OCR 与自动化

使用 `sandbox-exec` 禁止测试进程访问网络，并用生产 Apple Vision 适配器识别五组合成图像。英文、简体中文、中英混排、全空白和完全遮盖均通过。系统报告 32 种识别语言，包含 `en-Latn-US` 和 `zh-Hans-CN`。识别结果版本测试验证编辑或重开会话后拒绝旧结果。撤销测试覆盖按逆序恢复标注、选区和样式，并确认复用原始帧。样本结果位于 `.build/OfflineOCR/results.json`。

## 设置窗口与内存

Release AppKit 生命周期验收通过七项检查，涵盖后台启动、打开设置、菜单兜底项、关闭菜单栏入口、三种外观、关闭回后台和重开委托回调。访达设置使用 AppKit 可复用表格单元和按文件格式分组的 SF Symbols，访达扩展的右键菜单使用系统文件图标。试用系统文件图标时，访达设置页的主进程曾达到 76.34 MiB。下表按主应用 physical footprint 计量，数据来源为 `.build/LifecycleAcceptance/results.json`。

| 阶段 | 主应用内存 |
| --- | ---: |
| 打开设置前 | 15.66 MiB |
| 首次打开设置 | 30.41 MiB |
| 访达设置页 | 43.25 MiB |
| 浏览四页并关闭三秒后 | 39.11 MiB |
| 通过 AppKit 委托重开 | 40.39 MiB |

## 原型界面回归

截图设置使用两列快捷键表，支持行内录入、取消和清除。通用设置展示外观、输出、快捷项和后台关闭入口。访达支持菜单预览、文件模板、终端及访达偏好。显示页分组展示驱动开关与设备状态。截图编辑保留标注和输出分组及独立选区样式面板。

实际访达右键动作、屏录授权、物理快捷键、混合缩放及真实 OCR 复制仍按对应的真机计划执行。

上轮顶部页签版通过 22 项 Swift Testing 测试和 10 项 AppKit 生命周期检查，浏览设置时最高采样为 101.64 MiB，关闭并回到后台三秒后为 48.95 MiB。当前原生侧栏版本见下节。

## macOS 原生样式

设置使用 NSSplitViewController 侧栏、统一窗口标题与原生工具栏菜单。各页使用浅色和深色自适应的分组表单。访达菜单预览为设置行，模板、终端设置与访达偏好各有入口。截图浮层将 SF Symbols 标注按钮与输出分组置于同一块 Liquid Glass 上，选区检查器使用系统滑块、开关和颜色选择器。 [Apple 的 macOS 27 AppKit 更新](https://developer.apple.com/videos/play/wwdc2026/289/) · [Apple 的 AppKit 侧栏和工具栏说明](https://developer.apple.com/videos/play/wwdc2025/310/)

`./Scripts/check-lifecycle.sh --visual` 将样张写到 `.build/LifecycleAcceptance/previews/`。覆盖四页简中浅色、访达深色、最小窗口宽度的英文访达、两个设置表单，以及合成测试图的编辑浮层。设置样张仅取验收进程自身的窗口。另检查侧栏选中状态与标题更新、工具栏的快捷菜单和图标显隐、快捷键录入与取消，以及实验性显示开关的默认菜单项。

本轮 22 项 Swift Testing 测试与 11 项 AppKit 检查通过。打开设置前主进程为 15.75 MiB，首次打开为 34.70 MiB，浏览时最高采样 100.63 MiB，关闭三秒后为 49.52 MiB。访达扩展和主进程的合计待机占用还需复测。重新打包解包后，主程序和内嵌扩展通过严格签名校验，应用磁盘占用为 2144 KiB。

## 液态玻璃与图标

侧栏导航在渐变背景上使用 AppKit 的 `NSGlassEffectView`。顶部快捷菜单采用 `NSToolbarItem` 的高亮样式，窗口标题保留原生工具栏。两处使用系统强调色，已核对浅色、深色和中英文切换。快捷菜单在默认配置和全部快捷项隐藏时，首项均为「偏好设置…」。 [AppKit Liquid Glass](https://developer.apple.com/documentation/appkit/nsglasseffectview) · [macOS 27 工具栏与侧栏](https://developer.apple.com/videos/play/wwdc2026/289/)

[QuietFacet 高清图标](../../Resources/QuietFacetIcon.png) 使用透明背景的 1024 × 1024 PNG。命令行构建通过 `iconutil` 生成含常规和 Retina 尺寸的 `QuietFacet.icns`，并通过 `CFBundleIconFile` 供访达和 Dock 读取。

候选包解包后通过主应用与内嵌扩展签名校验。包内图标可解出 10 个尺寸，包含带透明通道的 1024 × 1024 图像。应用占用 3524 KiB。24 项 Swift Testing 测试和 14 项生命周期检查通过，注册和移除登录项的独立运行另通过登录项检查。打开设置前主进程为 9.16 MiB，关闭设置三秒后为 50.31 MiB，含扩展的待机预算待复测。

图标由内建 ImageGen 工具生成，最终提示词如下。

> One original, understated, design-studio-quality macOS application icon for QuietFacet, a screenshot utility. The design should feel contemporary, quiet and deliberate, with a restrained editorial graphic identity. Deliver a front-on square master with a genuinely transparent exterior. Center one exact continuous-corner macOS-style squircle tile occupying about 82% width, in matte charcoal blue-green (#172c32), with extremely subtle desaturated petrol (#30525c) illumination near the upper edge. The ONE graphic mark centered inside is an abstract crop symbol made of two opposing offset right-angle strokes with generously rounded ends. They have consistent bold thickness, a precisely balanced interlocking negative space, and are big enough to read at 16px. The upper-left stroke is frosted warm off-white; the lower-right stroke is muted pale glacier teal, with only a slight tonal shift across each stroke. Keep the silhouette simple and design geometric, with generous breathing room. Use a very faint tonal edge on the tile, if any. Flat frontal view, no perspective, no studio setup. No gemstones, jewels, literal diamonds, metallic rim, neon, heavy shadows, glare sparkle, texture noise, text, initials, borders, or extra decorative shapes. Single icon only, no preview grid.

## 隐藏菜单栏图标

在「退出 QuietFacet」上方选择「隐藏菜单栏图标」。验收调用菜单项的原生动作，确认菜单栏与窗口工具栏入口移除、窗口保持打开、偏好写入且通用设置同步。开启「通用 → 快捷菜单 → 显示菜单栏图标」后，两处入口恢复。隐藏图标和保存偏好独立于截图快捷键的注册。

### 跨应用全局快捷键

`./Scripts/build-capture-acceptance.sh --global-hotkey` 用生产应用的菜单动作、Carbon 快捷键注册器和截图管线构建独立验收包。打开脚本输出的应用，授权屏幕录制并选择「开始验收」。应用隐藏菜单栏和工具栏入口，另起一个红蓝测试进程。测试窗口在前台时按 Control + Shift + W。验收核对快捷键回调时的前台进程、菜单显隐、实际捕获的窗口 ID、像素尺寸和测试图颜色。只把结果写到 `.build/CrossAppAcceptance/cross-app-results.json`。

本次验收包通过签名检查，窗口截图快捷键 Control + Shift + W 注册成功。运行报告当前为 `permission_required`，跨应用按键与真实取帧等待该验收包的屏幕录制授权和实体键盘输入。

## 登录时启动与截图提示

「通用 → 启动与后台」通过 `SMAppService.mainApp` 注册和移除登录项，使用系统状态更新开关。独立签名的验收包在同一 macOS 会话中完成注册、读回和移除。已用带登录事件标记的输入核对后台启动分支，真实注销和重新登录的启动流程仍待实测。 [Apple 登录项注册](https://developer.apple.com/documentation/servicemanagement/smappservice/register%28%29) · [Apple 登录启动事件](https://developer.apple.com/documentation/coreservices/1556410-launch_apple_event_constants/keyaelaunchedasloginitem)

「通用 → 截图行为」的颜色选择器保存或重置框选浮层左下角提示的文字颜色。补充测试覆盖旧偏好读取、自定义颜色往返与提示背景对比度。

## 待机资源

本地临时签名 Release 样包以后台模式运行 300 秒，主程序与 Finder 扩展均在采样窗口内运行。

| 指标 | 实测 | 首轮预算 |
| --- | --- | --- |
| 合计 CPU 时间增量 | 0.06 秒，约单核 0.02% | 0.6 秒，单核 0.2% |
| 采样末尾合计 physical footprint | 20.19 MiB | 50 MiB |
| 当时 `.app` 实际磁盘占用 | 1668 KiB（约 1.63 MiB） | 15 MiB |

采样使用 `ps` 与系统 `footprint`。连续 20 帧验收器通过 `./Scripts/build-capture-acceptance.sh --stress` 构建，核对每帧像素，并记录前后和峰值内存。首次启动时该验收包等待独立屏录授权。报告位于 `.build/StressAcceptance/capture-stress-results.json`。WindowServer 空跑对照和 5K 峰值仍待测。

## 发布包

`./Scripts/package-release.sh --local` 生成 `.build/Distribution/QuietFacet-0.1.0-local.zip`。解包后通过主应用和内嵌扩展的严格嵌套签名检查，主程序为 arm64，直接依赖包含 AppKit、Core Graphics、ScreenCaptureKit 和 Vision。核对包内文件和链接依赖，界面均使用原生 AppKit。本轮解包磁盘占用 2004 KiB，ZIP 占用 604 KiB。

`./Scripts/package-release.sh --notarize` 使用 `QUIETFACET_SIGN_IDENTITY`、`QUIETFACET_APP_GROUP` 和 `QUIETFACET_NOTARY_PROFILE`，依次检查 Developer ID 签名、提交公证、验证接收状态、装订并运行 Gatekeeper 检查。本机缺少可用 Apple 签名身份，尚未提交公证。 [Apple 公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## 待验收

- 生产包的屏录授权、物理全局快捷键跨应用触发、选择浮层的可视验收、混合缩放多屏、5K 峰值和连续截图资源复测保持开放。验收 App 的六种模式已通过真实取帧。
- 实际 Finder 右键点击、产品 App Group 双向通信、目标目录和外置卷覆盖。临时签名不能写入受保护组容器。运行日志及签名复验方式见 [访达扩展命令行验证](macos-27.md#访达扩展命令行验证)。
- Pages、Numbers、Keynote 与 WPS 三种本机格式需要真实原生模板及对应应用的打开和编辑验收。当前这六种格式在设置中显示为不可用。三个 OOXML 测试副本的打开和编辑锁已核对，实际修改后保存仍待验收。
- 系统 Terminal 已确认路径。系统 Terminal 的窗口／标签页行为与其余六种终端的版本仍待真机验证，未验证的终端保持不可用。
- 显示面板的实际时序输出、休眠唤醒、拔插和内建屏 `uniformity2D` 待确认。当前 Release 驱动支持清单为空。
- Developer ID、授权 App Group、公证及干净环境 Gatekeeper 属于正式发布验收。
