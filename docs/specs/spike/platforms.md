# 平台与分发后续需求

## PLAT-001 iOS 原生体验

- **要求** iOS 保留在路线图，平台基础见[项目概览](../../project/overview.md)。纳入哪些媒体、导入来源和触屏预览交互随 iOS 规格确认。
- **来源** [总体需求 #3](https://github.com/AMindFlow/iPreview/issues/3)，已确认的首版分期计划
- **验收** 明确覆盖范围后，在 iOS 实机从可安装构建验证首批流程。

## PLAT-002 旧版浏览器与局域网工作流

- **要求** 旧版浏览器默认只在本机访问。面向受信局域网场景可显式开放，局域网客户端无须账号即可浏览和编辑应用内组织数据，例如使用 iPhone Safari。主机配置和源文件操作限本机。新版是否承接浏览器入口，以及是否需要鉴权和如何限制编辑，待确认。
- **来源** [总体需求 #3](https://github.com/AMindFlow/iPreview/issues/3)，旧版安全文件操作与局域网访问规格
- **验收** 先确认访问模式、授权边界和关闭行为。若保留，用受信和未授权设备验证访问限制及移动端流程。

## PLAT-004 Windows 组件包瘦身

- **要求** 将 `Microsoft.WindowsAppSDK` 2.6.5 元包替换为同版本 `Microsoft.WindowsAppSDK.WinUI` 组件包。保留 `SelfContained=true`、`WindowsAppSDKSelfContained=true` 和 Windows x64 ZIP；保留 WinUI 声明的传递依赖，不做 .NET 裁剪或 Native AOT。解压后无需网络和额外运行时即可运行。
- **来源** [瘦身 #26](https://github.com/AMindFlow/iPreview/issues/26)、[候选 PR #27](https://github.com/AMindFlow/iPreview/pull/27)。
- **验收** 用同一基线构建替换前后的 Release 包，比较 ZIP 和解压后的总字节数及缩减比例。核对 NuGet 依赖、Windows ML、AI、SDK 搜索、Widgets 的去留，以及 XAML、PRI 和图标。在未预装 iPreview 的受支持 Windows 11 x64 标准环境上断网解压运行，无需为 iPreview 安装额外运行时。记录系统版本、预装运行时、断网和进程模块路径，确认 iPreview 从解压目录加载 .NET、Windows App Runtime 和 WinUI。完成导入、搜索、媒体预览、键盘层级导航、文件与目录重命名、合集批量选片和重启后索引与引用恢复。交付实测 ZIP、SHA-256、提交、PR 和结果后合入。
- **范围** Windows 自带组件和其他应用依赖的共享运行时属于系统基线。清除系统 Windows App Runtime 的验收项已关闭。瘦身候选已有构建与依赖对照，完整离线流程待在独立候选中验证。0.4.3 沿用完整 SDK 自包含发布。[系统包卸载说明](https://learn.microsoft.com/en-us/troubleshoot/windows-client/shell-experience/modern-inbox-store-apps-troubleshooting-guidance#use-powershell-to-remove-an-appx-package)
