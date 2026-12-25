import SwiftUI
import iPreviewCore

struct PhotoSourceSheet: View {
    let photo: ClassifiedPhoto
    @ViewState var address: String
    @ViewState var candidate: PhotoSourcePage?
    let accept: (PhotoSourcePage) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var markup = ""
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
            Text("粘贴该网页的 HTML 源码，在本机提取信息。").foregroundStyle(.secondary)
            TextEditor(text: $markup).font(.body.monospaced())
                .frame(height: 96).border(Color.secondary.opacity(0.4))
                .onChange(of: markup) { candidate = nil; error = nil }
            Button("从源码提取") {
                do {
                    candidate = try PhotoSourcePage.extract(html: markup, url: address.trimmingCharacters(in: .whitespacesAndNewlines))
                } catch { self.error = error.localizedDescription }
            }
            .disabled(markup.isEmpty || address.isEmpty)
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
        .frame(width: 580)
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
