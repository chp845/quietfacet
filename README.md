# QuietFacet（方寸仪）

QuietFacet 是一款面向 Apple 芯片 Mac 的原生 macOS 工具，把截图、访达快捷操作和显示器控制集中在一个应用里。应用与访达扩展使用 Swift，应用界面使用 AppKit。截图和文字识别均在本机处理。

## 为什么开发 QuietFacet

换成 MacBook 做主力开发机后，几个小麻烦变成了每天都会碰到的问题。我用一台联想一体机当外接屏，接上笔记本后，一体机的扬声器用不了，屏幕亮度也调不了。写代码时，我还习惯在桌面上随手新建文件，或者从当前目录打开终端。截图更是每天都要用的功能。

这些需求原来靠 BetterDisplay、NewFile、Shortcul 和 eqMac 几款软件搭着用。以前主要在 Windows 上开发，偶尔用 Mac，倒也无所谓。换成每天用 MacBook 之后，为几件小事装好几款工具，就觉得有点烦了。

于是我花了半天，敲了个小工具，把自己天天用到的功能放到一起。我也希望它平时尽量少占系统资源，需要时顺手就能用。QuietFacet 就是这么来的。

## 功能

- **截图**：支持区域、上次区域、窗口、全屏、固定尺寸和延时全屏，可配置全局快捷键。截图后可发起滚动长截图、添加标注、复制图片、保存 PNG、置顶贴图或识别中英文文字。
- **访达**：通过 Finder Sync 扩展从右键菜单新建文件、拷贝路径或在终端打开目标目录。
- **显示器**：可配置兼容显示器的亮度、音量、分辨率、HiDPI、刷新率、色彩与时序抖动等。可用项目取决于显示器、连接方式和系统版本，外接显示器音量需要安装音频组件。详见[显示器配置设计](doc/design/display-configuration.md)和[真机验收记录](doc/verification/release.md)。

## 从源码运行

需要 Apple 芯片 Mac、macOS 27 或更新版本，以及提供 Swift 6.4 和 macOS 27 SDK 的 Command Line Tools 或 Xcode 27。项目通过 SwiftPM 构建，使用 Swift 6 语言模式。

在仓库根目录运行：

```sh
./Scripts/build-app.sh
open .build/Products/QuietFacet.app
```

脚本构建 arm64 Release 应用，嵌入 Finder Sync 扩展并随包提供音频组件安装包，默认使用临时签名。首次使用截图功能时，按系统提示授予屏幕录制权限。使用访达右键菜单前，在系统设置中启用 QuietFacet 的 Finder 扩展。

## 测试与 CI

使用完整 Xcode 工具链时，在仓库根目录运行：

```sh
swift test --disable-xctest
```

仅使用 Command Line Tools 时，按当前验收基线显式加载 Swift Testing 宏插件：

```sh
swift test --disable-xctest -Xswiftc -load-plugin-library \
  -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

[GitHub Actions 工作流](.github/workflows/ci.yml)在推送、拉取请求或手动触发时，使用 GitHub 托管的 arm64 `xcode-27` runner 和 Xcode 27.2 执行 Swift 测试、应用打包及嵌套签名校验。托管 runner 跳过两项调用真实 Vision 的 OCR 集成测试，上面的本地命令仍会运行这两项。屏录授权、访达菜单、物理快捷键、外接显示器兼容性和发布签名按[真机验收记录](doc/verification/release.md)中的流程验证。

## GitHub Releases

CI 测试通过后会构建并校验 macOS arm64 DMG。每次成功运行的 `QuietFacet-<版本>-local.dmg` 都可直接从 Actions 产物中下载。打开 DMG 后，可将 `QuietFacet.app` 拖入「应用程序」。应用内嵌访达扩展和音频组件安装包。

推送与应用版本一致的 `vMAJOR.MINOR.PATCH` 标签后，CI 会在 GitHub Releases 创建同名预发布并附上 DMG。当前自动发布的包使用临时签名，尚未通过 Apple 公证。可用 `./Scripts/package-release.sh --local-dmg` 在本机构建同类安装包。正式分发流程见[发布包验收](doc/verification/release.md#发布包)。

## 项目文档

- [需求设计](doc/requirements.md)与[交互原型](doc/design/interaction-prototype.html)
- [逻辑设计](doc/design/logic-design.md)与[开发设计](doc/design/development-design.md)
- [开发计划](doc/development-plan.md)与[发布验收](doc/verification/release.md)
