# 键盘媒体预览后续需求

首版键盘及播放契约见 [PRE-001](../official/preview.md#pre-001-图片与视频预览)。

## PRE-002 常规图片预览与旧版兼容

见[已撤回的 PRE-002](../superseded/preview.md#pre-002-常规图片预览与旧版兼容)。

## PRE-004 保留作品双区入口的焦点

见 [PRE-004](../official/preview.md#pre-004-视频作品的沉浸模式)。

## PRE-005 音频专辑封面与 CD 机

见[现行 PRE-005](../official/preview.md#pre-005-音频专辑封面与-cd-机)。

## PRE-006 常见视频格式扩展

本期扫描后缀、回退播放器及验收见[现行 PRE-006](../official/preview.md#pre-006-常见视频格式与本地回退)。后续按真实容器和编码样例确定新增覆盖。

### MKV 双声道人声

- **要求** MKV 多声道音轨通过包内 LibVLC 输出到双声道设备时，前中置声道应混入左右输出，保留背景声与左右声场。复验立体声及单声道音轨。
- **来源** [MKV 人声音量 #128](https://github.com/AMindFlow/iPreview/issues/128)。
- **验收** 对合成 AC-3 5.1 和 TrueHD 7.1 使用分声道可测信号，检查中置在两路输出、左右和环绕成分以及峰值。以用户提供的本地 MKV 在实际双声道端点复听。记录音轨、实测播放路径、切换及重播结果。

## PRE-008 长按方向键连续切换

- **要求** 沿用[现行 PRE-008](../official/preview.md#pre-008-按原布局预览)的方向和边界。长按方向键连续切换时，图片加载期间显示当前项缩略图或上一张可用画面。单文件解码失败沿用 [PRE-001](../official/preview.md#pre-001-图片与视频预览)的提示和导航行为。
- **来源** [预览体验 #57](https://github.com/AMindFlow/iPreview/issues/57)。
- **验收** 在 macOS、Windows 的列表、画廊和多行图标网格分别长按有效方向键，核对一次按住连续切换多项。用不同尺寸的图片覆盖初次解码与重复切换，逐帧核对画面连续性及松键后的目标。另穿插损坏图片验证错误提示和恢复导航。现行行为见 PRE-008，测试矩阵见 [PR #67](https://github.com/AMindFlow/iPreview/pull/67)，完整矩阵待实机验证。
