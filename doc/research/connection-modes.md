# Apple Silicon 连接色彩、刷新率与强制 HDR

核对环境为 Apple M5、macOS 27.2.1（26B131）。读取了 Apple 系统框架导出、ARM64 指令及在线显示器数据。全部真机调用为只读，切换、读回一致性及超时回退仍需在签名候选包中验收。

## 连接色彩

系统把连接色彩档位与桌面显示模式分别枚举。Core Graphics 提供桌面模式及其刷新率，BetterDisplay 的连接色彩菜单按当前连接分辨率、刷新率和 SDR/HDR 状态列出色深、编码、色度采样和范围。 [Apple 显示模式](https://developer.apple.com/documentation/coregraphics/cgdisplaymode) · [BetterDisplay 色彩菜单](https://betterdisplay.pro/guide/interface-reference/app-menu/device-menu/color-mode/) · [BetterDisplay CLI](https://betterdisplay.pro/guide/integration/cli-examples/#connection-color-modes)

本机 SkyLight 私有 ABI 可通过 `dyld_info -exports` 核对导出，并在 `lldb` 中反汇编由 `dlsym` 解析的函数地址。下列类型记录该版本调用约定，供独立适配器运行时检查。

```c
int32_t SLSGetCurrentDisplayMode(uint32_t display, int32_t *modeIndex);
int32_t SLSGetDisplayOutputModeCount(uint32_t display, int32_t modeIndex, int32_t *count);
int32_t SLSGetDisplayOutputModeLinkDescriptions(uint32_t display, int32_t modeIndex,
    void *records, int32_t *capacityAndCount, uint32_t *activeOutputIndex);
int32_t SLSSetDisplayOutputMode(uint32_t display, uint64_t recordLow, uint64_t recordHigh);
int32_t SLSConfigureDisplayOutputMode(CGDisplayConfigRef config, uint32_t display,
    uint64_t recordLow, uint64_t recordHigh);
```

`SLSGetDisplayOutputModeLinkDescriptions` 按 16 字节步长写记录，回填记录数。最后一个参数可选。当前索引是该屏正在用的连接记录索引，所以要与当前桌面模式索引所列的记录配对。`SLSSetDisplayOutputMode` 的调用约定来自 Apple 的 HDR 切换函数，它从选定记录连续取两段 64 位值传给 setter。一个可验证的流程是重新枚举当前模式、按完整记录选档、再次读取活跃索引及记录，再用原记录验证回退。完成返回值和实际切换仍需分别验收。

`SLSSetDisplayOutputMode` 的反汇编显示，它自行创建事务并按内部条件以 `0` 或 `2` 提交。SDK 中 `2` 为 `kCGConfigurePermanently`。会话切换可以借用同一个事务对象：用 `CGBeginDisplayConfiguration` 开始，调用 `SLSConfigureDisplayOutputMode` 入队，失败时取消，成功时以 `.forSession` 提交。Apple 的公开事务入口和私有切换函数调用同一组底层函数。 [Apple 显示事务](https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/QuartzDisplayServicesConceptual/Articles/DisplayTransactions.html)

外屏 LEN-A570-B-C 在线时，当前桌面模式索引为 `44`，读到 3 条记录，当前连接索引为 `0`。四个小端 `UInt32` 分别为 `(8,1,0,0)`、`(8,0,0,1)`、`(8,0,0,2)`。第一个字段与每色分量位数相符，第二个字段与全范围标志相符。第三个字段为 SDR/HDR 相关值。Apple 的普通 HDR 切换会选第三字段为 `2` 且第四字段高位不落入 `4...7` 的记录，关闭时选择第三字段为 `0` 的记录。第四字段 `0` 与当前 RGB 档吻合，`1` 和 `2` 的具体色度采样仍需同一显示器切换前后核对。

IORegistry 读取的 `ColorElements.PixelEncoding` 有自己的值。用本机 IOKit 的 `IOAVVideoPixelEncodingString` 解析，`0` 为 RGB 4:4:4，`1` 为 YCbCr 4:2:0，`2` 为 YCbCr 4:2:2，`3` 为 YCbCr 4:4:4。该外屏的 `ColorElements` 列出实体彩色元素 `0`、`2`、`3`，SkyLight 列出 `0`、`1`、`2`。两个接口的枚举映射尚待验证。DisplayFixer 作者记录过直接用 `IOMobileFramebufferSetDigitalOutMode` 提交已不在可用列表的档位触发内核崩溃。 [DisplayFixer 的设备实测记录](https://github.com/Vextil/DisplayFixer/blob/main/research/direct-set-digitaloutmode.md)

**外接屏验收补充。** LEN-A570-B-C 恢复在线后，候选包切换的 SkyLight 色彩字段 `1`、`2` 分别在独立 IOAV 链路读回中对应 `PixelEncoding=3`（YCbCr 4:4:4）和 `PixelEncoding=2`（YCbCr 4:2:2）。两档均为 8-bit SDR 有限范围，确认保留及超时回退均留下链路记录。名义 100 Hz 实测 99.97412 Hz，名义 60 Hz 实测 59.95055 Hz。两种时序均只有 SDR 实际输出候选。 [真机验收](../verification/macos-27.md#len-a570-b-c-重连验收)

## 连接刷新率

`ioreg -a -l -w0 -r -c IOMobileFramebufferAP` 在该外屏条目下返回 `TimingElements`，每条包括尺寸、`VerticalAttributes.PreciseSyncRate`、色彩元素和时序 ID。其精确刷新率为 Q16.16，即原值除以 65,536。外屏同时报告 1920 × 1080 的 `59.94006` 与 `60.00000` Hz，以及时序 ID `59` 的 2560 × 1440、`59.95055` Hz。连接分辨率须用连接读数匹配，因为桌面缩放会让逻辑尺寸和渲染尺寸各自变化。BetterDisplay 也单独列出这类档位。 [BetterDisplay 连接层刷新率](https://betterdisplay.pro/guide/interface-reference/app-menu/device-menu/refresh-rate/#additional-connection-level-rates)

本机内建屏验证了按显示器定位 framebuffer 的路径。私有 `CoreDisplay_DisplayCreateInfoDictionary(displayID)` 返回的 `IODisplayLocation` 是完整 IOService 路径，`IORegistryEntryFromPath` 将它解析到同一台屏幕的 `IOMobileFramebufferShim`。外屏匹配需在重连后复核。Framebuffer 与 `DCPAVVideoInterfaceProxy` 服务位于不同分支，能读取其中一个服务的属性仍需另行确认另一个服务的归属。

在能唯一识别的 `DCPAVVideoInterfaceProxy` 服务上，`IOAVVideoInterfaceCreateWithService` 可获得句柄，`IOAVVideoInterfaceGetLinkData(handle, buffer)` 返回 `IOReturn` 并最多填 256 字节。本机内建屏读取返回成功。宽、高分别来自 `0x30`、`0x50` 的小端 `UInt32`，`0x60` 处 Q16.16 为 `120.000473` Hz，与像素时钟除以横纵总像素数得到的 `120.000477` Hz 相符。DisplayFixer 源码也使用同一个缓冲区读取协商色深和实际输出尺寸。外屏在该探针前已离线，外屏的活跃链路值仍待核对。已有证据支持枚举和读回方向，连接档位至受控切换接口之间的映射尚未证实。 [DisplayFixer 链路读取源码](https://github.com/Vextil/DisplayFixer/blob/main/src/DisplayFixCore.m)

只读取当前名义刷新率时，仍可使用公开、已弃用的 `CVDisplayLinkCreateWithCGDisplay` 与 `CVDisplayLinkGetNominalOutputVideoRefreshPeriod`，按 `timeScale / timeValue` 计算。无需启动链路，也无需匹配私有设备节点。内建屏返回 `24,000,000 / 199,999`，即 `120.000600` Hz，与 DCP 连接读数相符。应跳过无效或不定周期，实时 VRR 估算仍由 AppKit 显示链路提供。 [Apple 名义周期 API](https://developer.apple.com/documentation/corevideo/cvdisplaylinkgetnominaloutputvideorefreshperiod%28_%3A%29) · [Apple NSScreen 显示链路](https://developer.apple.com/documentation/appkit/nsscreen/displaylink%28target%3Aselector%3A%29)

## 允许强制 HDR

BetterDisplay 的「允许强制 HDR」只是显示当前可用的强制选项，仍由用户另选档位。Apple 的 `SLSDisplaySupportsHDRMode` 和 `SLSDisplayIsHDRModeEnabled` 可按 `CGDirectDisplayID` 读取普通 HDR。该外屏在观测配置下两者均返回 `0`。Apple 的 `SLSDisplaySetHDRModeEnabled` 从当前桌面模式的连接列表寻找普通 HDR 档位，可作为普通 HDR 切换的候选接口。 [BetterDisplay 强制 HDR 行为](https://betterdisplay.pro/guide/interface-reference/app-menu/device-menu/color-mode/#forced-hdr) · [普通 HDR 接口调用实例](https://github.com/Vextil/DisplayFixer/blob/main/src/DisplayFixCore.m)

该外屏的 IORegistry 列出带 PQ（`EOTF=2`）且 `IsVirtual=true` 的 12 位元素，但 SkyLight 的当前连接记录均为 SDR。光凭这些条目无法确认显示器支持 PQ、能接受该时序下的 HDR 信号，或能将虚拟元素映射成有效 SkyLight 记录。只有找到当前连接可用且可恢复的 HDR 档位，才具备开放强制切换的条件。 [QuietFacet 显示器配置设计](../design/display-configuration.md#实现方案)
