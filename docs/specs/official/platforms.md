# 平台分发

## PLAT-004 Windows 组件包瘦身

- **要求** 将 `Microsoft.WindowsAppSDK` 2.6.5 元包替换为同版本 `Microsoft.WindowsAppSDK.WinUI` 组件包。保留 `SelfContained=true`、`WindowsAppSDKSelfContained=true` 和 Windows x64 ZIP；保留 WinUI 声明的传递依赖，不做 .NET 裁剪或 Native AOT。解压后无需网络和额外运行时即可运行。
- **来源** [瘦身 #26](https://github.com/AMindFlow/iPreview/issues/26)、[候选 PR #27](https://github.com/AMindFlow/iPreview/pull/27)。
- **验收** 用同一基线构建替换前后的 Release 包，比较 ZIP 和解压后的总字节数及缩减比例。核对 NuGet 依赖、Windows ML、AI、SDK 搜索、Widgets 的去留，以及 XAML、PRI 和图标。在未预装 iPreview 的受支持 Windows 11 x64 标准环境上断网解压运行，无需为 iPreview 安装额外运行时。记录系统版本、预装运行时、断网和进程模块路径，确认 iPreview 从解压目录加载 .NET、Windows App Runtime 和 WinUI。完成导入、搜索、媒体预览、键盘层级导航、文件与目录重命名、合集批量选片和重启后索引与引用恢复。交付实测 ZIP、SHA-256、提交、PR 和结果后合入。
- **范围** 保留系统自带或其他应用依赖的共享运行时。0.4.3 正式包仍为完整 SDK 版本。当前对照与离线实测记录见 [PR #130](https://github.com/AMindFlow/iPreview/pull/130)。

## PLAT-005 首版标准安装包

- **要求** macOS 15+ Apple Silicon 提供 DMG，包含 `iPreview.app`、指向 `/Applications` 的入口及安装说明。Windows 11 x64 提供每用户 EXE 安装器，可选择安装目录，创建开始菜单入口及标准卸载项。保留两端 ZIP，Windows 保留 .NET 和 Windows App SDK 自包含发布，不在安装时联网或下载运行时。
- **要求** 安装和覆盖升级仅替换应用文件。应用数据目录与原始媒体独立，安装、升级和卸载均保留索引、合集与媒体。卸载程序只移除安装器登记的文件，不递归删除自选目录中的其他内容。
- **边界** 首版 Mac 应用使用 ad hoc 签名，DMG 尚未通过 Developer ID 签名和 Apple 公证；Windows EXE 尚无 Authenticode 签名。不将本次实机运行结果表述为已认证的互联网分发。
- **来源** 用户确认一期交付并要求标准 DMG 与 EXE／MSI 安装包；[macOS 安装包 #52](https://github.com/AMindFlow/iPreview/issues/52)、[Windows 安装器 #53](https://github.com/AMindFlow/iPreview/issues/53)。
- **验收** 对最终源码记录提交及产物 SHA-256。验证 DMG 挂载、安装入口和应用签名。确认 Windows 安装、覆盖升级及卸载后保留独立测试数据和非安装文件，核对包内 XAML、PRI、图标及自包含运行时。双端从安装位置启动并核对原索引和合集可读。Windows 首装在未预装 iPreview 的标准 Windows 11 x64 上断网验证，保留系统和其他应用的运行时，确认无需为 iPreview 安装额外组件，并核对进程从安装目录加载运行时。

## 构建与安装

在 macOS 上先用 `scripts/package-macos.sh` 生成 ZIP，再用 `scripts/package-macos-dmg.sh <ZIP绝对路径> <DMG绝对路径>` 生成同一个应用的磁盘映像。安装时将应用拖入 Applications，更新前退出应用，卸载时将应用移入废纸篓。

Windows 安装器构建入口与命令见仓库 `scripts/` 和 CI Windows 构建步骤。通过安装器更新同一安装目录；卸载保留本机资料库，重新安装后继续使用。

苹果分发与签名依据：[软件分发打包](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)、[公证说明](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)。
