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
        var articles: [(node: Object, story: Bool)] = []
        for script in try doc.nodes(forXPath: "//script[@type='application/ld+json']") {
            guard let raw = script.stringValue,
                  let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { continue }
            let items = json as? [Object] ?? (json as? Object).map { [$0] } ?? []
            for node in items + items.flatMap({ $0["@graph"] as? [Object] ?? [] }) {
                let types = node["@type"] as? [String] ?? (node["@type"] as? String).map { [$0] } ?? []
                let story = types.contains { $0.hasSuffix("Article") || $0 == "BlogPosting" }
                if story || types.contains("WebPage") || types.contains("ImageObject")
                    || (types.isEmpty && (node["headline"] != nil || node["datePublished"] != nil)) {
                    articles.append((node, story))
                }
            }
        }
        // Never borrow bylines or publication dates from a WebSite, a publisher or another story.
        func address(_ node: Object) -> String? {
            let main = node["mainEntityOfPage"]
            return main as? String ?? (main as? Object)?["@id"] as? String ?? node["url"] as? String ?? node["@id"] as? String
        }
        let document = URL(string: url)
        let href = try doc.nodes(forXPath: "//base/@href").first?.stringValue
        let base = href.flatMap { URL(string: $0, relativeTo: document)?.absoluteURL } ?? document
        let matching = articles.filter { item in
            guard let link = address(item.node), let target = URL(string: link, relativeTo: base) else { return false }
            return target.absoluteString.split(separator: "#", maxSplits: 1).first == url.split(separator: "#", maxSplits: 1).first
        }
        let stories = matching.filter(\.story)
        let candidates = !stories.isEmpty ? stories : matching.isEmpty ? articles : matching
        if candidates.count == 1, let node = candidates.first?.node, !matching.isEmpty || address(node) == nil {
            let author = node["author"] ?? node["creator"]
            let names = (author as? [Object] ?? []).compactMap { $0["name"] as? String }
            meta["ld-author"] = clean(author as? String ?? (author as? Object)?["name"] as? String
                ?? names.joined(separator: "、"))
            meta["headline"] = clean(node["headline"] as? String ?? node["name"] as? String) ?? meta["headline"]
            meta["datePublished"] = clean(node["datePublished"] as? String)
            meta["caption"] = clean(node["caption"] as? String) ?? meta["caption"]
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
