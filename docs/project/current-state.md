# 当前状态

iPreview 在 macOS 15+ Apple Silicon 与 Windows 11 x64 提供原生本地图片、视频与音乐资料库。图库索引与合集保存在本机应用数据目录。原始媒体日常由应用只读访问，真实重命名遵循 [LIB-011](../specs/official/library.md#lib-011-重命名真实目录和媒体)。

[0.1.0 验收登记册](releases/0.1.0.md)记录已交付的图库、合集、搜索和预览基线。[0.2.0 发布与验收登记](releases/0.2.0.md)记录已交付的预览与列表改进、合集删除、主题与侧栏以及搜索分类标记。[二期分工与 DAG](phase-2-collaboration.md)记录并行合流及验证边界。

## 0.5.0 已发布

[版本范围及人工核验](releases/0.5.0.md)覆盖照片时间与地点、人物自动分组、按人物搜索与预览、本地可编辑标签、JPEG 原件写回与恢复、网页来源提取、浏览器手动搜图、批量库内修正与结果合集。[双端正式版](https://github.com/AMindFlow/iPreview/releases/tag/v0.5.0)已从发布页回装。未整理照片从侧栏「合集 → 推荐合集」进入，区县边界由用户另行导入和启用。

## 0.4.4 已发布

[0.4.4 正式版](https://github.com/AMindFlow/iPreview/releases/tag/v0.4.4)支持按动作、场景和现用键位查找快捷键，可改键、查看冲突和恢复默认。当前范围与全局搜索中，再按已选的筛选键可恢复全部结果。Windows 从 0.4.3 的完整 SDK 元包切换为 WinUI 组件包，继续自包含发布。双端回装结果和断网验证范围见[0.4.4 版本登记](releases/0.4.4.md#验收记录)。

## 0.4.2 范围与验收

0.4.2 支持移除当前合集中的单项引用、macOS 合集撤销与重做、双端多工作区与迁移，以及 M4A、FLAC、WAV、MP4、MOV 的标题和艺人写回。侧栏增加简洁模式与贴边唤出，视频作品进入播放时保留所选区域。按平台与提交记录的实测和待补证项见 [0.4.2 版本登记](releases/0.4.2.md#候选验收结果)。

## 0.4.0 范围与验收

0.4.0 完成默认资料库的旧库升级、备份和恢复，加入漫画双页与独立图片自动播放，支持视频元信息只读查看、本地样张影碟盒封面及视频取帧回退。音乐按文件夹组织 MP3、M4A、FLAC、WAV，提供唱片机、歌词、播放列表和后台播放。画廊切图及视频定位闪动同步修复。用户已确认候选功能。双端状态见 [0.4.0 范围与验收](releases/0.4.0.md#验收状态)。

## 0.3.1 已发布

0.3.1 改进视频作品目录识别、双区沉浸预览、收藏标签、搜索和来源侧滑，修复 LibVLC 单声道转双声道播放问题。双端正式包的安装、启动与升级见[0.3.1 交付记录](https://github.com/AMindFlow/iPreview/releases/download/v0.3.1/delivery.md)，发布后复验见[版本登记](releases/0.3.1.md)。

## 0.3.0 范围与验收

0.3.0 包含来源操作、文件排序、专辑组织、分组与标签搜索、两种本地作品索引及分层预览，以及带 LibVLC 本地回退的格式扩展。合集删除与主题选择延续 0.2.0 行为。工作包合入状态、候选证据和双端正式发布验收见 [0.3.0 发布与验收登记](releases/0.3.0.md)。

## 安装与交付

- macOS 使用 DMG 或应用 ZIP。macOS 26+ 采用原生液态玻璃，15 使用系统材质。
- Windows 使用每用户 EXE 或完整自包含 ZIP。安装、覆盖升级和卸载按 [PLAT-005](../specs/official/platforms.md#plat-005-首版标准安装包)保留本地资料库。Mac 包采用 ad hoc 签名且未公证，Windows 安装器尚无 Authenticode 签名。
- 正式包、最终提交、校验值和实机记录由 [GitHub Releases](https://github.com/AMindFlow/iPreview/releases) 提供。操作参照[版本发布流程](../workflow/release.md)。

## 后续工作

外部样张自动获取待确认。Windows 实体触摸板验证延期。后续需求与各版复验记录汇总于[总体需求 #3](https://github.com/AMindFlow/iPreview/issues/3)。详见[未完成清单](backlog.md)、[路线图](roadmap.md)与[完整需求](requirements.md)。
