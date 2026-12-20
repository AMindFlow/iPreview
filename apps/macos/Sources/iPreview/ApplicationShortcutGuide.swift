import SwiftUI

struct ApplicationShortcutGuide: View {
    private static let groups: [(title: String, keys: String)] = [
        ("应用与媒体库",
         "⌘, 设置 · ⌘O 导入文件夹 · ⇧⌘S 开合侧栏 · ⌘I 查看所选媒体元信息\n⌘1 列表 · ⌘2 画廊 · ⌘3 图标 · ⌘↩ 打开所选视频作品的沉浸模式\n⌘Z 撤销库操作 · ⇧⌘Z 重做 · ⌘⌫ 将所选文件移到废纸篓／从当前合集移除"),
        ("搜索",
         "⌘F 当前范围 · ⇧⌘F 全局 · ⌘0 切换范围 · ⌘1 仅文件 · ⌘2 仅目录，再按恢复全部\n↑ / ↓ 选择结果或标签 · ↩ 前往或应用标签 · 结果区空格预览文件、Tab 回输入框 · Esc 逐步关闭"),
        ("浏览、侧栏与合集",
         "方向键按布局选择 · 空格打开所选目录、作品或媒体 · Esc 返回上一级\n简洁侧栏 ↩ / 空格 / → 展开列表，↑ / ↓ 选择，← / Esc 收起 · 批量移除时空格标选，Esc 退出"),
        ("独立预览",
         "Esc 退出 · 未锁定时空格退出、方向键按布局切换媒体 · 漫画 ← / → 翻页\n⌘P 图片或漫画自动播放／暂停 · ↩ 锁定或解锁视频、音频 · 锁定后空格播放／暂停，← / → 跳转 15 秒\n视频 Tab / ⇧Tab 回画布 · 音频锁定后 ↑ / ↓ 切曲 · 音频和后台音乐在时间轴焦点下用 ← / → 微调"),
        ("视频作品沉浸模式",
         "总览空格进入播放 · 有图册时 Tab / ⇧Tab 切换视频和照片 · Esc 逐层返回\n总览照片堆 ← / → 翻图，↑ / ↓ 切图册 · 照片侧 ← / → 翻图，↑ 聚焦图片组，↓ 聚焦排序\n视频侧空格播放／暂停，← / → 跳转 15 秒"),
        ("编辑、对话框与工作区",
         "媒体库 ↩ 重命名所选真实文件或目录 · 编辑名称时 ↩ 提交、Esc 取消\n评分 ↩ 打开或应用，↑ / ↓ 选择，Esc 关闭 · 标签 ↑ / ↓ 选建议，↩ 添加，Esc 完成\n↩ 打开最近列表中所选工作区 · 对话框 ↩ 执行默认动作，Esc 关闭或取消 · Tab / ⇧Tab 移动控件焦点"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("全部快捷键")
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Self.groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title)
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                                .accessibilityAddTraits(.isHeader)
                            Text(group.keys)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .frame(height: 111)
            .accessibilityLabel("iPreview 全部快捷键")
            .accessibilityIdentifier("application-shortcut-guide")
        }
        .padding(.leading, 4)
    }
}
