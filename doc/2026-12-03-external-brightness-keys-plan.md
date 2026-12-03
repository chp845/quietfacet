# 外接屏亮度键实现计划

**目标** QuietFacet 在后台用 F1/F2 调节当前受支持的外接屏，并验证实际亮度读回。

**设计** 由 DDC/CI 适配器读取和写入外接屏背光。亮度控制器串行调节并把读回值同步给 AppKit 设置。按键接管仅在用户开启、目标可读写且注册成功时生效。

**环境** Apple Silicon、macOS 27、Swift 6、AppKit、IOKit、HIToolbox。

**需求** [外接屏亮度键](design/display-configuration.md#外接屏亮度键)

- [x] 用当前 LEN-A570-B-C 验证 DDC 回读和可逆调节，验证 Apple 顶排亮度键到应用的交付路径。
- [x] 在 `Sources/App/Displays/` 实现背光读写和唯一设备映射，在 `Sources/DisplayPanel/` 接入 F1/F2、开关、手动调节和按设备保存。
- [x] 用自动化回归覆盖 DDC 响应校验、步进及消费者键和 Apple 键的方向，正常退出时核对键盘映射已移除。
- [x] 构建签名本地包，在 BetterDisplay 已退出时确认背光随键变化、显示浮窗、0% 覆盖整屏以及恢复。 [当前外接屏结果](verification/macos-27.md#外接屏亮度与-f1f2)
- [ ] 在额外设备上验证多屏指针切换、热拔插和第三方键盘映射冲突。
