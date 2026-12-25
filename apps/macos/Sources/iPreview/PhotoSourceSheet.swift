import SwiftUI
import iPreviewCore

struct PhotoSourceSheet: View {
    let photo: ClassifiedPhoto
    @ViewState var address: String
    @ViewState var candidate: PhotoSourcePage?
    let accept: (PhotoSourcePage) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var markup = ""
    @ViewState private var confirmSearch = false
    @ViewState private var confirmRead = false
    @ViewState private var loading = false
    @ViewState private var showHTML = false
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                MediaThumbnail(media: photo.media).frame(width: 74, height: 64).clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 5) {
                    Text("核对网页来源").font(.title2.bold())
                    Text(photo.media.name).lineLimit(1).truncationMode(.middle)
                }
            }
            TextField("证据网址（HTTP 或 HTTPS）", text: $address)
                .textFieldStyle(.roundedBorder)
                .onChange(of: address) { candidate = nil; error = nil }
            HStack {
                Button("提取网页信息") { confirmRead = true }.disabled(address.isEmpty)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("查找图片来源…") { confirmSearch = true }
            }
            Text("搜图需在浏览器中手动上传。将候选网页链接粘贴到上方，提取并核对后再采纳。")
                .font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("离线粘贴网页 HTML 源码", isExpanded: $showHTML) {
                TextEditor(text: $markup).font(.body.monospaced())
                    .frame(height: 68).border(Color.secondary.opacity(0.4))
                    .onChange(of: markup) { candidate = nil; error = nil }
                Button("从源码提取") {
                    error = nil
                    candidate = nil
                    do {
                        candidate = try PhotoSourcePage.extract(html: markup, url: address.trimmingCharacters(in: .whitespacesAndNewlines))
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(markup.isEmpty || address.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
            if let candidate {
                ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        row("网页标题", candidate.title)
                        row("署名", candidate.author)
                        row("图注", candidate.caption)
                        row("网页发布日期", candidate.published)
                        row("证据链接", candidate.url)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }.frame(height: 140)
            }
            Text("采纳后仍需预览并保存。发布日期只用于说明来源。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("采纳候选来源") {
                    if let candidate { accept(candidate); dismiss() }
                }
                .disabled(candidate == nil)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 610)
        .disabled(loading)
        .interactiveDismissDisabled(loading)
        .alert("读取这个网页？", isPresented: $confirmRead) {
            Button("取消", role: .cancel) {}
            Button("读取网页") { loadPage() }
        } message: {
            Text("仅请求下方公开 HTTPS 页面，不发送照片，不跟随跳转。网址中的查询参数会发送给该网站。\n\(address)")
        }
        .alert("用 Google Lens 查找这张照片？", isPresented: $confirmSearch) {
            Button("取消", role: .cancel) {}
            Button("打开 Google 图片") {
                if !NSWorkspace.shared.open(URL(string: "https://images.google.com/")!) {
                    error = "无法打开系统浏览器。"
                }
            }
        } message: {
            Text("当前照片为「\(photo.media.name)」。iPreview 只打开 Google 图片首页。点击相机图标并手动选择这一张后，图片会发送给 Google，可能包含位置等隐私信息。请仅上传允许分享的图片。")
        }
    }

    private func loadPage() {
        loading = true
        error = nil
        candidate = nil
        let link = address.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { loading = false }
            do { candidate = try await PhotoSourcePage.fetch(link) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value.isEmpty ? "未提供" : value)
        }
    }
}

extension PhotoSourcePage {
    var summary: String {
        [title, author, caption, published.isEmpty ? "" : "网页发布 " + published]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
