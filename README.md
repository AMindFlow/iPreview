# iPreview

iPreview 是用于本地图片、视频和音乐的原生媒体库。可以从已有创作者目录建立索引，按文件名或目录名搜索，用键盘预览，并把不同来源的媒体加入同一合集。媒体目录由应用读取，索引和合集保存在本机应用数据目录，可从设置备份或恢复。

## 打开应用

- macOS 15+ Apple Silicon：打开 DMG，将 `iPreview.app` 拖入「应用程序」。也可使用 `.app` ZIP。
- Windows 11 x64：运行 EXE 安装器，按向导安装到专用应用目录；也可完整解压自包含 ZIP 后运行 `iPreview.exe`。无需联网或另装 .NET、Windows App SDK。
- 点击侧栏「源」右侧的加号添加媒体目录。选中媒体后按 Space 打开预览，方向键切换。按 Space、Esc 或关闭按钮退出并选中最后查看的媒体。

安装包和校验值见 [GitHub Releases](https://github.com/AMindFlow/iPreview/releases)。库数据独立于安装目录，卸载保留本地库。当前 Mac 包未公证，Windows 安装器未做发行签名。

## 从源码构建

在仓库根目录运行对应命令。Windows 需要 .NET 10 SDK 和面向 WinUI 的 Windows SDK 构建工具；EXE 安装器另需 Inno Setup 6.7.1。macOS 使用 Swift 命令行工具和系统 hdiutil。

```sh
swift run iPreviewCoreChecks
bash scripts/package-macos.sh "$PWD/dist/iPreview-macos-arm64.zip"
bash scripts/package-macos-dmg.sh "$PWD/dist/iPreview-macos-arm64.zip" "$PWD/dist/iPreview-macos-arm64.dmg"
```

```powershell
dotnet run --project apps/windows/CoreChecks/CoreChecks.csproj -c Release
dotnet publish apps/windows/iPreview/iPreview.csproj -c Release -r win-x64 --self-contained true -o dist/iPreview-windows-x64
./scripts/package-windows.ps1 -PublishDirectory dist/iPreview-windows-x64 -OutputDirectory dist
```

[0.4.0 范围与验收](docs/project/releases/0.4.0.md) · [实机验收与样例](docs/project/acceptance.md) · [文档索引](docs/README.md)
