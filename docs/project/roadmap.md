# 路线图

全部原始需求、交付和未完成状态见[完整需求](requirements.md)、[0.1.0 验收登记](releases/0.1.0.md)、[0.2.0 发布与验收](releases/0.2.0.md)、[0.3.0 发布与验收](releases/0.3.0.md)、[0.3.1 范围与验收](releases/0.3.1.md)、[0.4.0 范围与验收](releases/0.4.0.md)和[未完成清单](backlog.md)。本页维护阶段及依赖。

| 阶段 | 当前状态 | 范围与依赖 |
| --- | --- | --- |
| 0.1.0 一期 | 用户确认交付 | 本地图库、两种创作者结构、三种概览、搜索、图片／基础视频预览、真实重命名、合集批量选片／移除与调整排序、双端 UI 对齐、DMG／EXE 安装器；见[一期登记册](releases/0.1.0.md)。 |
| 0.2.0 交付 | 已确认交付范围 | 预览和列表改进、合集删除、主题与侧栏、创作者与专辑分类标记和标准安装包。见[发布与验收登记](releases/0.2.0.md)。 |
| 0.3.0 | 范围、构建与实机验收见本版登记 | 来源操作与排序、ALB-002、SRCH-003、LIB-006、PRE-004、PRE-006，并复验 ALB-003、UI-007。见[发布与验收登记](releases/0.3.0.md)。 |
| 0.3.1 | [正式包](https://github.com/AMindFlow/iPreview/releases/tag/v0.3.1) · [0.3.1 交付记录](https://github.com/AMindFlow/iPreview/releases/download/v0.3.1/delivery.md) | 沉浸模式、作品目录识别、收藏标签与搜索交互、来源侧滑和 LibVLC 双声道修复。[范围与验收](releases/0.3.1.md) |
| 0.4.0 | [正式包与交付记录](https://github.com/AMindFlow/iPreview/releases/tag/v0.4.0) | 默认资料库升级、备份与恢复（LIB-005），漫画（PRE-003），图片自动播放（PRE-012、#85），本地官方样张和视频取帧（LIB-006、PRE-004），视频元信息读取（META-001），音乐专辑（LIB-007、PRE-005），画廊及视频定位修复（PRE-001、PRE-008）。见[版本登记](releases/0.4.0.md)。 |
| 0.4.1 | [正式包与交付记录](https://github.com/AMindFlow/iPreview/releases/tag/v0.4.1) | 独立音频元信息（META-001）、MP3 元信息写回及历史（META-002）、图片预览层叠（ORIG-15）与 macOS 邻图黑闪修复、图库管理（LIB-003）及源文件操作（LIB-008），修复 [#112](https://github.com/AMindFlow/iPreview/issues/112) 的 macOS 视频导航。见[版本登记](releases/0.4.1.md)。 |
| 独立验收余项 | 继续跟踪 | Windows 实体触摸板验证延期。见[未完成清单](backlog.md)。 |
| 0.4.2 | [版本登记与候选验收](releases/0.4.2.md) · [正式包](https://github.com/AMindFlow/iPreview/releases/tag/v0.4.2) | 合集单项移除与历史（ALB-007、ALB-008）、媒体元信息写回扩展（META-002）、多工作区和迁移（LIB-004）、侧栏操作（UI-005）及作品播放焦点（PRE-004）。 |
| 0.4.3 | [正式包](https://github.com/AMindFlow/iPreview/releases/tag/v0.4.3) · [版本登记](releases/0.4.3.md) | 本地视频作品与封面、专辑键盘滚动、简洁侧栏添加入口、MKV 多声道下混、内嵌字幕、倍速及快捷键提示。Windows 包使用完整 SDK。 |
| 0.4.4 | [正式包](https://github.com/AMindFlow/iPreview/releases/tag/v0.4.4) · [版本登记](releases/0.4.4.md) | 双端自定义快捷键（UI-009）、搜索筛选取消修复（SRCH-002）和 Windows 组件包瘦身（PLAT-004）。 |
| 0.5.0 | [正式包](https://github.com/AMindFlow/iPreview/releases/tag/v0.5.0) · [版本登记](releases/0.5.0.md) | 照片索引与修正、人物分组、受保护的 JPEG 写回、网页来源和推荐合集（META-003 至 META-006、ALB-009）。 |
| 图库与媒体余项 | 待排期 | 外部样张自动获取。 |
| iOS | 已登记，待排期 | PLAT-001；确认媒体和导入来源后独立构建及触屏验收。 |
| 权限决策 | 待确认 | PLAT-002 浏览器／局域网。确认访问范围和权限边界后排期。 |

后续需求先汇总到[总体需求 #3](https://github.com/AMindFlow/iPreview/issues/3)和[未完成清单](backlog.md)。确定可独立验收的工作包后，沿用已有规格 ID 分别建 Issue、工作树、分支和 PR。平台实现和样例在契约明确后并行。发布用同一最终源码汇总构建与实机验收，不能用分期理由删减需求记录。

实际工作包与 DAG 见[一期分工](phase-1-collaboration.md)、[二期分工](phase-2-collaboration.md)及[0.3.0 分工与依赖](releases/0.3.0.md#分工与依赖)。正式版本遵循[交付流程](../workflow/release.md)。
