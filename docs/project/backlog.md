# 未完成需求

本清单保留后续开发、待确认的范围和独立验证。原文见[完整需求](requirements.md#原始需求逐项对应)。本期各工作包的合入与双端验收见 [0.4.0 范围与验收](releases/0.4.0.md)。[总体追踪 #3](https://github.com/AMindFlow/iPreview/issues/3)。

| 稳定编号 | 状态 | 未完成范围及现有进展 | 前置与下一步验收 |
| --- | --- | --- | --- |
| [LIB-003](../specs/spike/library.md#lib-003-旧版图库管理) | 部分完成 | 已有自然排序、按需缩略图、手动重扫与离线索引；导入显示名设置、扫描忽略数量与单项问题摘要、目录外部变化监测、重连或失效索引清理仍待实施。移除来源见[本期工作包](releases/0.3.0.md#工作包与合入状态)。 | 用可丢弃来源增删文件、改路径、断开和重连，核对索引与原文件；不重复重写现有扫描。 |
| [LIB-004](../specs/spike/library.md#lib-004-多工作区) | 待实施 | 创建、打开、切换和重启恢复工作区；数据隔离与并发行为。 | 先定工作区数据契约，再用两库同源、重启和并发样例验收。 |
| [LIB-006](../specs/official/library.md#lib-006-两种视频作品结构) | 自动获取待确认 | 双端已接入本地作品目录及其随附样张。 | 外部样张提供方和自动获取方式待用户调研后确认。 |
| [LIB-008](../specs/spike/library.md#lib-008-旧版源文件操作) | 部分完成，余项待确认 | 同父目录真实重命名已完成；旧版连续重命名、将真实源文件移回收站的产品功能仍待决定。 | 先确认允许范围和恢复语义，再只用合成副本验收；不因开发物料清理授权而扩展源文件操作。 |
| [META-001](../specs/spike/metadata.md#meta-001-提取和展示专辑文件元信息) | 独立音频元信息查看待实施 | 0.4.0 提供[视频元信息读取](../specs/official/metadata.md#meta-001-提取和展示视频文件元信息)。 | 按 LIB-007 支持的音频格式，用标签、缺失与损坏样例核对。 |
| [META-002](../specs/spike/metadata.md#meta-002-修改并写回实际文件) | 待范围确认 | 可写格式和字段、用户触发、失败与恢复。 | 用户确认后实施；合成副本修改并以独立工具回读。 |
| [PLAT-001](../specs/spike/platforms.md#plat-001-ios-原生体验) | 待排期 | iOS 原生导入与触屏预览范围。 | 先确认媒体和来源，再独立构建与 iOS 实机验收。 |
| [PLAT-002](../specs/spike/platforms.md#plat-002-旧版浏览器与局域网工作流) | 待产品与权限决定 | 是否保留浏览器／局域网入口、认证、移动端编辑及边界。 | 当前桌面应用不开放服务；决定后再验收可信／未授权设备。 |
| [PLAT-003](../specs/spike/platforms.md#plat-003-旧版桌面安装与升级体验) | 部分完成 | 新原生 DMG／EXE 由 PLAT-005 覆盖；旧 Electron/Squirrel 数据发现、兼容升级与自动升级尚未交付。 | 依赖受支持旧版本确认，旧库数据迁移与恢复见 [LIB-005](../specs/official/library.md#lib-005-旧库迁移备份与恢复)。 |
| [PLAT-004](../specs/spike/platforms.md#plat-004-windows-组件包瘦身) | 独立候选待验收 | [PR #27](https://github.com/AMindFlow/iPreview/pull/27)已完成同基线包体和依赖对照。0.2.0 沿用主线自包含基线。 | [#26](https://github.com/AMindFlow/iPreview/issues/26)继续跟踪干净 Windows 11 x64 离线实机，记录预装状态并通过完整流程后独立合入。 |

## 已实现规格的验证余项

- Windows 实体触摸板验证延期。待有可用设备时复验 [PRE-003 漫画双页](../specs/official/preview.md#pre-003-漫画双页翻页)和 [PRE-004 作品照片](../specs/official/preview.md#pre-004-视频作品的沉浸模式)的双指翻页。
- [PRE-008 长按切换](../specs/official/preview.md#pre-008-按原布局预览)已交付。双端三种布局的持续按键完整矩阵与坏图恢复仍可补齐，见[复验步骤](../specs/spike/preview.md#pre-008-长按方向键连续切换)。

这些是当前实现的证据边界，不另算未实现功能：macOS 15 已有原生启动 CI；其最终视觉未逐项人工对照。系统「减少动态效果」、Windows 高对比／关闭透明效果尚未全矩阵人工切换。视频画面与控制已验收，扬声器输出未完整核验。后续相关改动时按 [UI-003–006](../specs/official/appearance.md)及 [PRE-001](../specs/official/preview.md#pre-001-图片与视频预览)补齐证据。
