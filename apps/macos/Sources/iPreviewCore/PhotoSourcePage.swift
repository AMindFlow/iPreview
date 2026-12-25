import Foundation

public struct PhotoSourcePage: Codable, Equatable, Sendable {
    public let url: String
    public let title: String
    public let author: String
    public let caption: String
    public let published: String

    public static func extract(html: String, url: String) throws -> Self {
        guard PhotoFields.validSource(url), html.utf8.count <= 2_097_152,
              !html.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw PhotoEditError(message: "无法解析来源网页，请检查网址、大小和页面内容。")
        }
        // Tidy drops HTML5 figcaption wrappers. Preserve them as ordinary block elements.
        let markup = html.replacing(/<figcaption\b[^>]*>/.ignoresCase(), with: #"<div class="ipreview-caption">"#)
            .replacing(/<\/figcaption\s*>/.ignoresCase(), with: "</div>")
        let doc = try XMLDocument(xmlString: markup, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.isEmpty ? nil : String(text.prefix(1024))
        }
        var meta: [String: String] = [:]
        for case let tag as XMLElement in try doc.nodes(forXPath: "//meta") {
            guard let key = (tag.attribute(forName: "property") ?? tag.attribute(forName: "name")
                             ?? tag.attribute(forName: "itemprop"))?.stringValue?.lowercased(),
                  let content = clean(tag.attribute(forName: "content")?.stringValue) else { continue }
            if meta[key] == nil { meta[key] = content }
        }
        typealias Object = [String: Any]
        for script in try doc.nodes(forXPath: "//script[@type='application/ld+json']") {
            guard let raw = script.stringValue,
                  let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { continue }
            let items = json as? [Object] ?? (json as? Object).map { [$0] } ?? []
            for node in items + items.flatMap({ $0["@graph"] as? [Object] ?? [] }) {
                let author = node["author"] ?? node["creator"]
                let names = (author as? [Object] ?? []).compactMap { $0["name"] as? String }
                meta["ld-author"] = meta["ld-author"] ?? clean(author as? String ?? (author as? Object)?["name"] as? String
                    ?? names.joined(separator: "、"))
                for key in ["headline", "datePublished", "caption"] where meta[key] == nil {
                    meta[key] = clean(node[key] as? String)
                }
            }
        }
        let title = clean(try doc.nodes(forXPath: "//title").first?.stringValue)
        let captions = try doc.nodes(forXPath: "//div[@class='ipreview-caption']")
        let caption = captions.count == 1 ? clean(captions[0].stringValue) : nil
        let page = Self(url: url, title: meta["og:title"] ?? meta["headline"] ?? title ?? "",
                        author: meta["author"] ?? meta["ld-author"] ?? meta["article:author"] ?? "",
                        caption: caption ?? meta["caption"] ?? meta["og:image:alt"] ?? meta["twitter:image:alt"] ?? "",
                        published: meta["article:published_time"] ?? meta["datePublished"] ?? meta["datepublished"] ?? "")
        guard ![page.title, page.author, page.caption, page.published].allSatisfy(\.isEmpty) else {
            throw PhotoEditError(message: "未找到可核对的网页信息，仍可只保存网址。")
        }
        return page
    }
}
