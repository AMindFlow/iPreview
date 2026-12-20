# 未完成需求

后续开发和待决策范围列在下表。已发布功能的抽查范围见[验证记录](#已实现规格的验证余项)和[总体追踪 #3](https://github.com/AMindFlow/iPreview/issues/3)。

| 稳定编号 | 状态 | 未完成范围及现有进展 | 前置与下一步验收 |
| --- | --- | --- | --- |
| [LIB-006](../specs/official/library.md#lib-006-两种视频作品结构) | 本地结构已验收，自动获取延后 | 双端已接入本地作品目录及其随附样张。免费候选未能覆盖可核实的片方样张。 | 外部样张自动获取另行排期，见[调研与验收](releases/0.4.3.md)。 |
| [UI-009](../specs/official/appearance.md#ui-009-自定义键盘快捷键) | 0.4.4 候选核验 | 查看与修改全应用快捷键、冲突提示、恢复默认。 | 复验双端实际录入、提示和恢复。[#137](https://github.com/AMindFlow/iPreview/issues/137) |
| [LIB-008](../specs/official/library.md#lib-008-单项连续重命名与系统回收) | 0.4.1 候选核验 | 连续单项重命名和系统回收，见[0.4.1 版本登记](releases/0.4.1.md)。 | 见[0.4.1 版本验收](releases/0.4.1.md)。 |
| [META-001](../specs/official/metadata.md#独立音频) | 0.4.1 候选核验 | 0.4.0 已提供视频元信息。0.4.1 补齐[独立音频](../specs/official/metadata.md#独立音频)。 | 见[0.4.1 版本验收](releases/0.4.1.md)。 |
| [PLAT-001](../specs/spike/platforms.md#plat-001-ios-原生体验) | 待排期 | iOS 原生导入与触屏预览范围。 | 先确认媒体和来源，再独立构建与 iOS 实机验收。 |
| [PLAT-002](../specs/spike/platforms.md#plat-002-旧版浏览器与局域网工作流) | 待产品与权限决定 | 是否保留浏览器／局域网入口、认证、移动端编辑及边界。 | 当前桌面应用不开放服务；决定后再验收可信／未授权设备。 |
| [PLAT-004](../specs/spike/platforms.md#plat-004-windows-组件包瘦身) | 独立候选待验收 | [PR #27](https://github.com/AMindFlow/iPreview/pull/27)已完成同基线包体和依赖对照。0.4.3 沿用完整 SDK 自包含基线。 | [#26](https://github.com/AMindFlow/iPreview/issues/26)跟踪标准 Windows 11 x64 的离线核心流程、应用目录运行时加载验证及实包对照。 |

## 已实现规格的验证余项

[0.4.2](releases/0.4.2.md) 和 [0.4.3](releases/0.4.3.md) 均已发布。2026-12-17 用户确认两版 macOS 端已验证。以下记录用于后续回归，保留原版本的实测范围。

- 0.4.2 已交付 [LIB-004 多工作区](../specs/official/library.md#lib-004-多工作区)、[ALB-007 合集单项移除](../specs/official/virtual-albums.md#alb-007-移除当前合集中的单项引用)及 [META-002 元信息写回](../specs/official/metadata.md#m4aflacwavmp4-与-mov-写回)。2026-12-20 在 Individual Win 上用 0.4.3 正式安装版完成[迁移、五格式写回和历史恢复](releases/0.4.2.md#发布后回归)。另有 FLAC 探测提示待复核。Windows 干净首启两入口和设置页旧库备份仍缺正式包实操记录。
- 2026-12-19 在 Individual Win 上用 0.4.3 正式安装版 `4dc4b5f` 回归 ALB-007。将同一 MP4 加入两个合集，从 QA-A 右键移除后重启，QA-A 仅剩 MKV，QA-B 的 MP4 可用空格播放。来源仍为两项，两个文件的 SHA-256 均与发布验收样例原始副本一致。
- 0.4.3 的专辑滚动、简洁侧栏与 MKV 人声已有人工验收。Windows 标准候选实测中英文字幕切换、关闭及五个新增倍速，正式安装版复验中文字幕。双声道物理端点未独立录音。见[正式版验收清单](https://github.com/AMindFlow/iPreview/releases/download/v0.4.3/manual-checklist.md)。

- Windows 实体触摸板验证延期。待有可用设备时复验 [PRE-003 漫画双页](../specs/official/preview.md#pre-003-漫画双页翻页)和 [PRE-004 作品照片](../specs/official/preview.md#pre-004-视频作品的沉浸模式)的双指翻页。
- [PRE-008 长按切换](../specs/official/preview.md#pre-008-按原布局预览)已交付。双端三种布局的持续按键完整矩阵与坏图恢复仍可补齐，见[复验步骤](../specs/spike/preview.md#pre-008-长按方向键连续切换)。

这些是当前实现的证据边界，不另算未实现功能：macOS 15 已有原生启动 CI；其最终视觉未逐项人工对照。系统「减少动态效果」、Windows 高对比／关闭透明效果尚未全矩阵人工切换。视频画面与控制已验收，扬声器输出未完整核验。后续相关改动时按 [UI-003–006](../specs/official/appearance.md)及 [PRE-001](../specs/official/preview.md#pre-001-图片与视频预览)补齐证据。
