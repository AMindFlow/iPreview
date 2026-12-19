# 已撤回的平台与分发规格

## PLAT-003 旧版桌面安装与升级体验

用户确认撤出规划，不再实施旧版 Electron／Squirrel 安装和升级兼容需求。PLAT-003 状态为已撤回。参见[总体需求 #3](https://github.com/AMindFlow/iPreview/issues/3)。

### 历史需求

- **边界** 新原生 DMG／EXE 安装器由 [PLAT-005](../official/platforms.md#plat-005-首版标准安装包)交付；本条仍保留旧 Electron／Squirrel 数据发现、兼容升级、自动升级与相关旧版工作流。
- **要求** 记录原 Electron 版本的 macOS、Windows 桌面分发、安装升级和旧数据发现，包括 Windows 旧 Squirrel 安装形态，以及旧版已提出的安装向导要求（语言、目录选择、确认及进度）。原生安装器已单独确定；兼容哪些旧版本和旧版升级方式仍待定。旧库数据迁移见 [LIB-005](../official/library.md#lib-005-旧库迁移备份与恢复)。
- **来源** [总体需求 #3](https://github.com/AMindFlow/iPreview/issues/3)，旧版桌面分发与桌面体验补缺规格
- **验收** 确认分发形态后，用实机验证全新安装、支持版本的升级及保留库数据。使用测试工作区验证。

现行原生安装器见 [PLAT-005](../official/platforms.md#plat-005-首版标准安装包)，已交付的资料库迁移、备份和恢复见 [LIB-005](../official/library.md#lib-005-旧库迁移备份与恢复)。
