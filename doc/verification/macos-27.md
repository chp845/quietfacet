# macOS 27 原生能力验证

对应 [P00 系统探针](../development-plan.md#p00-工具链与系统探针) 和 [P07 显示开关与恢复](../development-plan.md#p07-显示开关与恢复r07)。当前 Swift Package 提供独立的纯 AppKit 显示面板和 IOKit 探针。

## 本地构建与探针

```sh
Scripts/build-display-app.sh
swift run -c release QuietFacetDisplayProbe list
```

构建脚本输出临时签名的 `QuietFacet.app` 路径。打开该应用可查看显示设置和菜单开关。探针的 `list` 只读，并输出在线、可以匹配到驱动服务的设备和当前属性。

`verify <registry ID> <enableDither|uniformity2D>` 会短暂切换指定设备的一项属性，读回并恢复原值。它会先保存恢复记录。若验证中断且留下记录，连接原设备后执行 `swift run -c release QuietFacetDisplayProbe restore`。探针与应用共用一把写入锁，运行写入探针前须退出应用。

探针输出的 `supportCandidate` 记录驱动读写结果对应的配置。通过 [首发验证条件](../design/development-design.md#stillcolor-显示控制边界) 后，将该配置加入 `Sources/App/Displays/DisplaySupport.json`。

## 当前真机结果

| 项目 | 设备与系统 | 结果 |
| --- | --- | --- |
| `enableDither` 写入、读回和恢复 | Mac17,2（Apple M5），macOS 27.2.1（26B131），Dell P2419H，HDMI，Apple Swift 6.4.2，Release 探针 | 原值 `false`，写入并读回 `true`，恢复并独立读回 `false`。面板实际输出、休眠唤醒和拔插重连待测。 |
| `uniformity2D` 外接屏限制 | 同上 | 探针拒绝写入，独立读回显示状态保持原样。 |
| 内建屏时序抖动与 `uniformity2D` | Mac17,2（Apple M5），macOS 27.2.1（26B131），内建 Liquid Retina XDR，vendor 1552／product 41054，IOMobileFramebufferShim | 两项均从 `true` 写入 `false`，读回一致，恢复后独立读回 `true`。 |
| AppKit 显示面板 | 本地 arm64 Release 应用，临时签名 | 本地候选包从 `Resources/LocalDisplaySupport.json` 加载上述两项内建屏支持记录。已在安装包的「显示」页分别关闭并恢复两项驱动属性。正式发布矩阵等待面板实际输出与睡眠唤醒验收。 |
| 双屏入口与 ICC | 内建屏幕与 DELL P2419H 同时在线 | 依次验证菜单锚点和设置窗口所在屏幕、手动换屏、菜单内预览并撤销分辨率。安装包首次打开「显示」页时约 0.7 秒读到完整界面，ICC 描述文件列表可用。 |
| HDR 档位与驱动提示 | 内建 Liquid Retina XDR 与 DELL P2419H | 激活内建屏时通过读回隐藏已支持能力的提示。戴尔的现有连接读回 3 个 SDR、0 个 HDR 档位，设置页说明该限制。已用测试数据验证普通 HDR 和需许可的强制 HDR 选项。 |

## 自动化回归

使用 `swift test` 运行测试。当前 Command Line Tools 环境需要显式加载自带的 Swift Testing 宏：

```sh
swift test --disable-xctest -Xswiftc -load-plugin-library \
  -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

覆盖两项开关隔离、未验证配置和外接亮度补偿的写入限制、原值持久化、设备替换、读回失败、恢复和模拟唤醒后的重应用。

## 外接屏亮度与 F1/F2

2026-12-03 在 Apple M5、macOS 27.2.1（26B131）、LEN-A570-B-C 单外接屏上验收。安装本地 arm64 Release 包，退出 BetterDisplay。QuietFacet 在「显示」设置页报告接管成功。设置页通过 DDC/CI 读回实际背光，启用后的新读数按物理屏幕身份保存。

| 验证项 | 实测 |
| --- | --- |
| 亮度键接管 | 检查系统映射，显示器减亮用法由 QuietFacet 接到 F1 降低动作，增亮用法接到 F2 提高动作。实机记录背光从 48% 到 54%，随后从 54% 到 48%、42%。退出时核对 QuietFacet 添加的映射消失。 |
| 「屏幕亮度」浮窗 | 目标屏逻辑尺寸为 1920 × 1080，观察到浮窗尺寸 252 × 72，左上角为 (834, 48)，位于菜单栏下方水平居中。最终版使用 AppKit 的透明 Liquid Glass。 |
| 零亮度与恢复 | 读回 0% 时，窗口服务器记录 QuietFacet 在第 1000 层覆盖完整 1920 × 1080 显示区域。恢复到测试前的 12% 后，遮罩消失。后续正亮度命令可恢复普通显示。 |
| 自动化 | 共 35 项测试通过，新增 DDC 响应校验、亮度范围钳制和媒体键方向测试。 |

多屏指针切换、热拔插、第三方重映射兼容及其它接口组合待验证。

## 剩余显示控制候选包

剩余控制通过「显示」设置页与菜单栏「显示器」入口共用一份状态。亮度支持硬件、组合和软件调暗。音量优先读写 DDC/CI 硬件控制，可用时也能调节当前屏对应的 QuietFacet 虚拟输出。分辨率、HiDPI、刷新率和连接色彩切换以会话事务提交，未确认时在 15 秒后回退。颜色描述文件由 ColorSync 读写。

外接环境恢复后，使用本地候选包逐项验收。

1. 确认目标屏识别，记录系统模式、连接刷新率、当前色彩和 ICC 以及背光和音量读数。
2. 调节亮度和音量并恢复原值。分别核对硬件与软件来源、F1/F2 亮度反馈和 0% 撤下黑色遮罩的路径。
3. 切换分辨率、HiDPI、刷新率和连接色彩，每项检查实际读回、确认保留和超时回退。只有 Core Graphics 枚举为可切换模式的分数刷新率可以选择，独立连接层时序的语义及切换接口仍需核对。
4. 选择或导入 ICC，通过系统读回并复原。配置写入后模拟重启、唤醒、断开及重新连接。同型号多屏需要分别确认身份与作用范围。
5. 在提供 HDR 候选档位的屏上验证允许开关、档位显示、正常模式回退和超时恢复。连接仅报告 SDR 时记录该设备的 HDR 能力边界。YCbCr 档位编号与实际色度采样的对应关系也在该轮采集。 [连接色彩与强制 HDR 研究](../research/connection-modes.md)

### LEN-A570-B-C 重连验收

2026-12-03，Apple M5、macOS 27.2.1（26B131），通过本地签名候选包和独立的 Core Graphics、SkyLight、IOAV、ColorSync 只读探针核对。外接屏是唯一在线显示器。

| 项目 | 真机结果 |
| --- | --- |
| 分数刷新率 | 名义 100 Hz 的实际输出为 2560 × 1440、99.97412 Hz。用候选包的 Core Graphics 适配器选择 1600 × 900、1×、名义 60 Hz 后，读回实际链路为 2560 × 1440、59.95055 Hz。Core Graphics 只枚举 60/100 Hz，无法独立选择驱动报告的 59.94/59.95 Hz。 |
| 连接色彩 | 在名义 100 Hz 下，原生菜单的两档分别读回为 YCbCr 4:4:4 和 4:2:2，均为 8-bit SDR 有限范围。4:4:4 超时回退到 RGB，4:2:2 确认保留后手动恢复 RGB。后续包显示实际采样名称。 |
| 强制 HDR | 60 和 100 Hz 下 SkyLight 均只提供三项 8-bit SDR，普通 HDR 支持与启用读数都为否。该屏的 12-bit PQ 驱动条目标为虚拟，尚无已验证的物理输出事务。菜单显示当前连接无可用强制 HDR 档位。实际 HDR 信号及回退待在提供 HDR 档位的连接验证。 |
| 1920 × 1080 HiDPI | 验收起点为逻辑 1920 × 1080、渲染 3840 × 2160、100 Hz。从适配器切到 1× 低分辨率后，原 HiDPI 档从系统设置和 Core Graphics 消失。已恢复逻辑 1920 × 1080、100 Hz、RGB 和原 ICC，目前渲染为 1920 × 1080。代码在预览期间保留原生模式对象并检查恢复结果。恢复或生成本连接的 1920 × 1080 HiDPI 仍待验证。 |
| ICC | 候选包最初用主机字节序解析 ColorSync 返回的头部，因此错误拒绝系统 RGB 描述文件。改为验证 ICC 文件的原始字节后，ColorSync 适配器切换 Display P3、读回及恢复 sRGB IEC61966-2.1 均通过。描述文件导入待测。 |
| 亮度与音量 | 硬件背光滑条从 36% 调到 42%，设置页读回后恢复 36%。QuietFacet 虚拟输出的 Core Audio 音量由 37.5% 改到 43.75%，设置页实时更新为 43.75%，随后独立读回及设置页均恢复 37.5%。物理媒体键与全屏组合仍需联测。 |
| 菜单布局 | 签名生命周期验证通过状态栏入口、前三条滑条的顺序，以及附加选项默认折叠和展开。通过面板截图核对控件和数值排版。 |
| 配置记忆 | 验证了单屏色彩确认保留和 RGB 恢复。睡眠、再次热拔插和不同屏幕之间的配置隔离待测。 |


### 显示页与 1920 × 1080 HiDPI 复测

在同一台 LEN-A570-B-C 上，已安装版本的硬件亮度从 36% 改为 40%，读回后恢复 36%。刷新率通过设置页选择 60 Hz 后进入确认流程，回退后读回 100 Hz。修订版保留标题未变的下拉菜单项，并在缺少对应 HiDPI 档位时显示具体模式和刷新率。自动化共 41 项通过。

08:29 安装的 1.0 配置适用于实体屏型号 `30ae:e499`。重启后，08:34:15 的 WindowServer 日志已枚举 1920 × 1080、2×、60 Hz 和 100 Hz，早于 BetterDisplay 启动。实际读回逻辑 1920 × 1080、渲染 3840 × 2160、线缆输出 2560 × 1440，名义刷新率 100 Hz。08:51 安装 1.1 配置，保留原条目并加入 4096 × 2304 和 5120 × 2880 渲染档。重启后，Core Graphics 枚举 2048 × 1152 HiDPI 的 60 Hz 和 100 Hz，当前模式读回 4096 × 2304、100 Hz。2560 × 1440 HiDPI 的两个刷新率由 WindowServer 生成，记录带有 `0x00200000` 标志，公开目录未列出。分别通过会话内原生显示配置预览 60 Hz 和 100 Hz，均读回 5120 × 2880，并成功恢复 2048 × 1152 HiDPI、100 Hz。 安装新版 QuietFacet 后，设置页列出两个新增尺寸的 60 Hz 和 100 Hz HiDPI 档。通过应用共用的显示适配器再次切换和恢复均通过，自动化共 42 项通过。 [HiDPI 配置依据](../research/hidpi-feasibility.md#len-a570-b-c-原生缩放配置)

连接 DELL P2419H（`10ac:d0da`，macOS 构建 `26B131`）时，Core Graphics 为 1920 × 1080 · 60 Hz 只列出 1×。WindowServer 的原生模式表还包含同尺寸和刷新率的 2× 档。QuietFacet 的显示适配器实测可枚举并切换该档，读回逻辑 1920 × 1080、渲染 3840 × 2160、60 Hz，再恢复原 1× 档。此项验证无需安装系统覆盖或重启。验证范围是该屏的 60 Hz 档。

同一台 DELL P2419H 通过应用的显示配置控制器验证按屏记忆 HiDPI。关闭开关会预览同尺寸同刷新率的 1×，取消后保留 2×。从 1920 × 1080 HiDPI 切到只有 1× 的尺寸并确认后，重新加载配置仍读到开启偏好。分辨率列表中 1920 × 1080 只出现一次，选回时自动读到 3840 × 2160 渲染和 60 Hz。测试结束恢复开始时的模式。

### DELL P2419H HiDPI 档位与刷新率逐项复测

macOS `26B131`，DELL P2419H `10ac:d0da`。逐项从 1× 切到 2×，核对 Core Graphics 的逻辑尺寸和渲染尺寸，并从物理连接读回切换前后的刷新率。每项结束后恢复 1920 × 1080 HiDPI · 60 Hz。对旧有的 25 个尺寸和刷新率组合，安装戴尔屏专用缩放配置前通过 20 项，重连加载配置后通过 21 项。新配置还提供 1152 × 864 HiDPI 的 50 Hz 和 60 Hz，以及 1280 × 1024 HiDPI 的 50 Hz，三项均完成物理连接读回与恢复。

| 桌面尺寸 | 原有档位通过的刷新率 | 新增并通过的 HiDPI 刷新率 | 原有档位暂无 2× |
| --- | --- | --- | --- |
| 800 × 600 | 50、60 Hz | | 75 Hz |
| 960 × 540 | 50、60 Hz | | |
| 1024 × 576 | 50、60 Hz | | |
| 1024 × 768 | 50、60 Hz | | 75 Hz |
| 1152 × 864 | | 50、60 Hz | 75 Hz |
| 1280 × 720 | 50、60 Hz | | |
| 1280 × 960 | 50、60 Hz | | |
| 1280 × 1024 | 60 Hz | 50 Hz | 75 Hz |
| 1344 × 756 | 50、60 Hz | | |
| 1344 × 1008 | 50、60 Hz | | |
| 1600 × 900 | 50、60 Hz | | |
| 1920 × 1080 | 50、60 Hz | | |

QuietFacet 的分辨率列表按桌面尺寸去重。保留同尺寸 75 Hz 时使用 1×，HiDPI 偏好继续有效。切到有对应 2× 模式的刷新率后自动启用。

对四个缺失的 75 Hz 档位，物理屏均可读回 1× 和 75 Hz。临时虚拟屏探针尝试建立对应的 2×、75 Hz 模式，未能读回可用模式，因此无法验证 75 Hz 镜像。测试退出后实体屏恢复 1920 × 1080 HiDPI · 60 Hz。

### DELL P2419H 四个 75 Hz HiDPI 补充档位

在 macOS `26B131` 上，将虚拟源的创建和镜像配置放在不同进程后，能读到四组有效的 2× · 75 Hz 模式。直接开始镜像时实体屏回到 60 Hz。镜像建立后再次单独设置实体屏的输出模式，才能保留 75 Hz。QuietFacet 分别校验虚拟源模式和物理链路时序。

| 桌面尺寸 | 渲染尺寸 | 物理链路读回 |
| --- | --- | --- |
| 800 × 600 | 1600 × 1200 | 75.000 Hz |
| 1024 × 768 | 2048 × 1536 | 75.000 Hz |
| 1152 × 864 | 2304 × 1728 | 75.000 Hz |
| 1280 × 1024 | 2560 × 2048 | 75.000 Hz |

逐项走过 QuietFacet 的 HiDPI 开关、取消预览、确认和关闭开关。取消和关闭回到同尺寸的 1× · 75 Hz。应用的屏幕列表仍显示实体屏，每个分辨率占一行。签名包还验证了 1280 × 1024 HiDPI · 75 Hz 的保存与重新载入，以及确认超时后回到原来的 HiDPI · 75 Hz。验收结束恢复 1920 × 1080 HiDPI · 60 Hz。

### DELL P2419H 镜像档位的连接色彩与 ICC

本机 ColorSync 枚举曾返回 121 份 QuietFacet 虚拟 HiDPI 与验收屏的描述文件。应用列表过滤后仍保留 Display P3 和 sRGB。连续创建并关闭三次 1280 × 1024、2×、75 Hz 虚拟屏，三次读回同一显示 UUID，ColorSync 只在第一次生成一份描述文件。

现有四份 Mi TV 档案只有 ICC 生成时间不同。已验证安装包将其合并为一项，按内容保留不同的配置。

在四个 75 Hz HiDPI 档逐项切换实体屏的 8-bit SDR RGB 全范围和 YCbCr 4:4:4 有限范围，并验证 sRGB 与 Display P3 的 ICC 切换和恢复。使用新的读回进程确认 ColorSync 当前描述文件和 Core Graphics 色彩空间都随 ICC 选择变化。每次调整后，虚拟源仍为原尺寸的 2×，实体屏连接层仍读到 75.000 Hz。

通过 QuietFacet 逐档验证连接色彩的确认与取消、ICC 切换与恢复，并连续切换四个尺寸。签名包还验证了 1280 × 1024 下切换或取消连接色彩时保留自定义 ICC，以及重新载入配置时同时恢复 HiDPI、75 Hz、连接色彩和 ICC。验收结束恢复原有显示模式、连接色彩和 ICC。

## 访达扩展命令行验证

2026-12-02 在 macOS 27.2.1（26B131）、Apple Silicon 上验证。活动工具链为 `/Library/Developer/CommandLineTools`，Apple Swift 为 6.4.2，SDK 为 27.2。SwiftPM 清单采用 Swift 6 语言模式与 macOS 27.0 部署目标。

在已登录 Finder 的图形会话中，单独验证右键菜单：

```sh
./Scripts/check-finder-probe.sh --menu-only
```

等待脚本提示后，对 Finder 窗口内的 `QuietFacet Finder Probe.txt` 右键，选择「QuietFacet Finder 验证」。脚本核对 Finder 请求菜单和执行动作的两条日志。该模式用临时签名和 App Sandbox，验证结束或超时后禁用并移除探针注册。

### App Groups 双向通信

使用 QuietFacet 主程序的探针模式和沙盒 Finder Sync 扩展，将双方的 App Groups entitlement 设为同一组。宿主用公开的 `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` 定位共享容器，原子写入带运行 ID 和修订 ID 的设置。扩展读取设置并写回目录观察回执。宿主重新启动后校验运行 ID、修订 ID、事件类型和回执进程。启用菜单联测时，扩展还会从共享设置读取菜单标题，点击后写回独立回执。

使用钥匙串中的 Apple 签名身份，以及该签名所属 Team ID 开头的 macOS App Group 标识：

```sh
QUIETFACET_FINDER_SIGN_IDENTITY='钥匙串中的签名身份名称或 SHA-1' \
QUIETFACET_FINDER_GROUP_ID='TEAMID.com.example.quietfacet.finderprobe' \
./Scripts/check-finder-probe.sh --menu
```

省略 `--menu` 时只验证双向通信。脚本先签沙盒扩展再签宿主，校验双方签名及 Team ID，经 Launch Services 注册并用 `pluginkit` 启用。构建及测试目录位于 `.build/FinderGroupProbe/`。 [Apple App Groups 配置](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [macOS 命令行分发签名](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)

| 验证项 | 结果 |
| --- | --- |
| SwiftPM 编译、嵌套打包、临时签名和注册 | 通过。扩展为 arm64 Mach-O，宿主和 `.appex` 通过严格签名校验。 |
| Finder 加载和目录观察 | 通过。Finder 启动扩展并触发 `beginObservingDirectory`。 |
| 真实右键菜单与点击 | 手动窗口内本次未收到菜单及点击回调，测试超时。自动化会话没有 Finder 辅助功能访问权限。 |
| App Groups 临时签名 | 写入受保护容器时失败。两端签名显示相同的 App Groups entitlement，宿主获得容器 URL，但创建测试目录返回 `NSCocoaErrorDomain 513`。`containermanagerd` 日志确认签名不具备容器访问权，并提示使用签名所属 Team ID 前缀。 |
| App Groups 授权签名联测 | 待验证。本机没有可用的 Apple 代码签名身份。 |
| 产品功能与分发 | 桌面／文稿／外置卷覆盖、文件授权、产品级一次性请求领取、Developer ID、公证和 Gatekeeper 待验证。 |

使用 Apple 授权 App Group 的验证结果作为首发证据。签名通过、可解析容器 URL 及扩展初始化分别有自己的检查，双向通信以宿主读回匹配的扩展回执为准。 [Apple App Group 容器访问](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)
