# 当前状态

iPreview 在 macOS 15+ Apple Silicon 与 Windows 11 x64 提供原生本地图片、视频与音乐资料库。图库索引与合集保存在本机应用数据目录。原始媒体日常由应用只读访问，真实重命名遵循 [LIB-011](../specs/official/library.md#lib-011-重命名真实目录和媒体)。

[0.1.0 验收登记册](releases/0.1.0.md)记录已交付的图库、合集、搜索和预览基线。[0.2.0 发布与验收登记](releases/0.2.0.md)记录已交付的预览与列表改进、合集删除、主题与侧栏以及搜索分类标记。[二期分工与 DAG](phase-2-collaboration.md)记录并行合流及验证边界。

## 0.4.2 范围与验收

0.4.2 支持移除当前合集中的单项引用、macOS 合集撤销与重做、双端多工作区与迁移，以及 M4A、FLAC、WAV、MP4、MOV 的标题和艺人写回。侧栏增加简洁模式与贴边唤出，视频作品进入播放时保留所选区域。按平台与提交记录的实测和待补证项见 [0.4.2 版本登记](releases/0.4.2.md#候选验收结果)。

## 0.4.0 范围与验收

0.4.0 完成默认资料库的旧库升级、备份和恢复，加入漫画双页与独立图片自动播放，支持视频元信息只读查看、本地样张影碟盒封面及视频取帧回退。音乐按文件夹组织 MP3、M4A、FLAC、WAV，提供唱片机、歌词、播放列表和后台播放。画廊切图及视频定位闪动同步修复。用户已确认候选功能。双端状态见 [0.4.0 范围与验收](releases/0.4.0.md#验收状态)。

## 0.3.0 范围与验收

0.3.0 包含来源操作、文件排序、专辑组织、分组与标签搜索、两种本地作品索引及分层预览，以及带 LibVLC 本地回退的格式扩展。合集删除与主题选择延续 0.2.0 行为。工作包合入状态、候选证据和双端正式发布验收见 [0.3.0 发布与验收登记](releases/0.3.0.md)。

## 安装与交付

- macOS 使用 DMG 或应用 ZIP。macOS 26+ 采用原生液态玻璃，15 使用系统材质。
- Windows 使用每用户 EXE 或完整自包含 ZIP。安装、覆盖升级和卸载按 [PLAT-005](../specs/official/platforms.md#plat-005-首版标准安装包)保留本地资料库。Mac 包采用 ad hoc 签名且未公证，Windows 安装器尚无 Authenticode 签名。
- 正式包、最终提交、校验值和实机记录由 [GitHub Releases](https://github.com/AMindFlow/iPreview/releases) 提供。操作参照[版本发布流程](../workflow/release.md)。

## 后续工作

外部样张自动获取待确认。Windows 实体触摸板验证延期。Windows 自包含构建采用 [PLAT-004 的 WinUI 组件包](../specs/official/platforms.md#plat-004-windows-组件包瘦身)，0.4.3 发布包仍使用完整 SDK。详见[未完成清单](backlog.md)、[路线图](roadmap.md)与[完整需求](requirements.md)。
