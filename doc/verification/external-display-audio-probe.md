# 外接显示器音频原型

2026-12-03 · Apple M5 · macOS 27.2.1（26B131）· LEN-A570-B-C／DisplayPort

这是本机可移除的 Swift 探针。HAL 插件注册 `LEN-A570-B-C (QuietFacet)`，在虚拟设备上提供主音量与静音，并把处理后的双声道 48 kHz PCM 写入虚拟回环。AppKit 转发程序通过 Core Audio 读取该回环，只向本机实测的 LEN-A570-B-C 设备 UID 写入。转发程序需要系统的麦克风权限来读取虚拟输入，音频仅在内存中处理。退出时，若默认输出仍是虚拟设备，会尝试恢复原选择，无法恢复时切换到可用的物理输出。

## 运行

在项目根目录运行以下命令。安装与移除会弹出 macOS 管理员授权窗口，Core Audio 重载期间播放会短暂停顿。

```sh
Scripts/probe-external-display-audio.sh install
Scripts/probe-external-display-audio.sh run --meter
```

在「控制中心 → 声音」选择 `LEN-A570-B-C (QuietFacet)`。播放一段声音，用滑块和实体音量键调节。菜单栏 `QF Audio` 显示送往显示器的信号峰值。

```sh
afplay /System/Library/Sounds/Glass.aiff
Scripts/probe-external-display-audio.sh status
/usr/bin/log show --last 1m --style compact --predicate 'subsystem == "local.quietfacet.audio-probe"'
```

从 `QF Audio` 菜单退出转发程序，或运行以下命令移除探针驱动。

```sh
Scripts/probe-external-display-audio.sh uninstall
```

## 本机结果

| 检查 | 结果 |
| --- | --- |
| 控制中心选择 | 已看到虚拟设备与真实 DisplayPort 设备并列，检查时虚拟设备显示为已选中，Core Audio 同时报告它为默认媒体输出。 |
| DisplayPort 输出 | 向虚拟端连续写入 960,000 个测试音帧。转发程序在真实设备的输出回调读到非零峰值，用户现场确认显示器出声。音量为 25% 的一轮测试，物理输出峰值为 0.010625，与发送幅值 0.17 乘以音量标量平方一致。虚拟设备被选为默认输出后，`afplay` 播放的系统音效也到达 DisplayPort。 |
| 系统音量滑块 | 在 macOS 声音设置中直接把输出滑块从 18.75% 调到 33%，系统界面返回 33%，随后恢复到 18.75%。 |
| 实体音量键 | 用户现场确认可以调节。按键测试期间，Core Audio 读回多次 6.25 个百分点的变化，DisplayPort 信号幅值随音量变化。 |
| 退出 | 第一次退出转发程序后，虚拟输出已被替换，默认媒体输出回到 eqMac 的 LEN-A570-B-C。 |

当前原型绑定这一台显示器和一种音频格式。分发签名、长时间时钟漂移、拔插和唤醒须在后续开发中另行验证。

## 主应用集成

2026-12-03 · Apple M5 · macOS 27.2.1（26B131）· LEN-A570-B-C／DisplayPort

用 `Scripts/build-app.sh` 构建主应用。在「显示 → 音频输出」开启「外接显示器音量控制」。首次使用会引导安装 `QuietFacetAudio.pkg`，并通过系统授权读取 QuietFacet 的虚拟回环。关闭开关会撤下虚拟输出，并恢复可用的原输出。

| 检查 | 本机签名候选包结果 |
| --- | --- |
| 安装与开启 | 从主应用打开系统安装器，安装收据和 HAL 组件签名均已核对。主应用获得权限后自动选择 `LEN-A570-B-C (QuietFacet)`，收到非零 DisplayPort 采样。 |
| 关闭与重新开启 | 关闭后系统设备列表撤下虚拟输出，默认回到真实 `LEN-A570-B-C`。重新开启后虚拟输出重新注册并成为默认。 |
| 拔插 | 01:40:08 拔线后虚拟设备撤下，默认输出切到 MacBook Pro 扬声器。01:40:24 接回同一台显示器后，主应用用相同 UID 重建转发。播放测试音时读到 DisplayPort 峰值 0.002438，用户现场确认出声。 |
| 睡眠唤醒 | 电源日志记录 01:41:50 进入睡眠、01:42:00 从深度空闲唤醒。QuietFacet 在 01:42:01.510 恢复虚拟默认输出。第一声短音在 DisplayPort 回调中有非零采样，现场未听到。保持同一次唤醒后的路由，重新播放三声清晰短音，用户现场确认全部听到。唤醒后全程无需重新切换输出或开关。 |

本机通过 30 项现有 Swift 自动化测试。此次范围为这款显示器的双声道、48 kHz DisplayPort 音频。Developer ID 发行包及安装器公证尚未验证。

## 仅输出驱动模式

2026-12-03 · Apple M5 · macOS 27.2.1（26B131）· LEN-A570-B-C／DisplayPort · 音频组件构建 4

本轮升级沿用「显示 → 音频输出」中的开关。同一安装包更新 HAL 组件，并安装以系统 Core Audio 账户运行的按需 XPC 服务。该服务仅验证连接方和转交匿名共享内存句柄，PCM 由驱动直接送往主应用。

| 检查 | 本机结果 |
| --- | --- |
| 麦克风权限 | 安装包的主应用无麦克风用途声明和音频输入 entitlement。播放时 Core Audio 的 QuietFacet 进程报告 `RunningInput=0`、`RunningOutput=1`，虚拟设备报告 0 个输入声道。 |
| XPC 验证 | 两个服务均拒绝没有相应签名标识的独立命令行进程。Developer ID 构建要求主应用与驱动来自同一 Apple 签名团队，本机验证使用临时签名。 |
| 系统滑块与实体键 | 系统设置显示 QuietFacet 为所选输出，滑块从 18.75% 调至 33% 并读回。用户现场确认实体音量键可调。 |
| 拔插 | 02:04:32 拔线后虚拟输出消失，系统切回 MacBook Pro 扬声器。02:04:39 接回后恢复 QuietFacet 输出，用户确认听到短音。 |
| 睡眠唤醒 | 电源日志记录 02:05:34 进入系统睡眠、02:05:35 完全唤醒。QuietFacet 收到唤醒通知后约 1 秒恢复默认输出，用户确认听到三声短音。该轮为短时系统睡眠。 |

32 项自动化测试通过，其中两项验证共享内存映射和无效句柄拒绝。本轮只验收了上述显示器及本地安装包。
