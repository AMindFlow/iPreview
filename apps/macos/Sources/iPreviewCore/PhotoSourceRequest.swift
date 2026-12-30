import Darwin
import Foundation

extension PhotoSourcePage {
    public static func fetch(_ address: String) async throws -> Self {
        guard address.utf8.count <= 4096, PhotoFields.validSource(address),
              let url = URL(string: address, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              address.lowercased().hasPrefix("https://"),
              address.dropFirst(8).prefix(while: { !"/?#".contains($0) }).lowercased() == host + (url.port == nil ? "" : ":443"),
              host.wholeMatch(of: /(?:[a-z0-9][a-z0-9-]*\.)+[a-z][a-z0-9-]*/) != nil,
              ![".local", ".localhost", ".internal", ".home.arpa"].contains(where: host.hasSuffix),
              !address.contains("\\"), !address.contains("\""), !address.contains("%00"),
              !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PhotoEditError(message: "请输入公开 HTTPS 网页地址，仅支持标准端口，不含账户信息。")
        }
        // Pin a public IPv4 address for this one request. Do not resolve the hostname again on connection.
        let ip = try publicAddress(host)
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.environment = [:]
        process.arguments = ["--disable", "--silent", "--fail", "--globoff", "--proto", "=https",
                             "--connect-timeout", "6", "--max-time", "15", "--max-filesize", "2097152",
                             "--resolve", "\(host):443:\(ip)", "--write-out", "\n%{http_code} %{content_type}", "--config", "-"]
        // Keep paths and query strings out of command-line arguments. No shell, redirects, cookies or user config.
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: Data("url = \"\(url.absoluteString)\"\n".utf8))
        try input.fileHandleForWriting.close()
        var bytes = Data()
        while let part = try output.fileHandleForReading.read(upToCount: 65536), !part.isEmpty {
            try Task.checkCancellation()
            guard bytes.count + part.count <= 2_098_176 else { throw PhotoEditError(message: "网页内容超过 2 MB。") }
            bytes.append(part)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, let split = bytes.lastIndex(of: 10),
              let status = String(data: bytes.suffix(from: split+1), encoding: .utf8)?.lowercased(),
              let type = status.split(separator: ";").first,
              ["200 text/html", "200 application/xhtml+xml"].contains(String(type)),
              let html = String(data: bytes.prefix(split), encoding: .utf8) else {
            throw PhotoEditError(message: "未能读取公开网页。请检查网络，或粘贴最终网址或 UTF-8 源码。不自动跟随跳转。")
        }
        return try extract(html: html, url: address)
    }

    private static func publicAddress(_ host: String) throws -> String {
        let error = PhotoEditError(message: "无法解析为公开 IPv4 地址，未请求网页。")
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let list else { throw error }
        defer { freeaddrinfo(list) }
        var current: UnsafeMutablePointer<addrinfo>? = list
        var result: String?
        while let entry = current {
            let address = entry.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let ip = UInt32(bigEndian: address.s_addr)
            let a = ip >> 24, b = (ip >> 16) & 255, c = (ip >> 8) & 255
            guard a != 0, a != 10, a != 127, a < 224,
                  !(a == 100 && (64...127).contains(b)), !(a == 169 && b == 254),
                  !(a == 172 && (16...31).contains(b)), !(a == 192 && (b == 168 || (b == 0 && c <= 2) || (b == 88 && c == 99))),
                  !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))),
                  !(a == 203 && b == 0 && c == 113) else { throw error }
            if result == nil { result = "\(a).\(b).\(c).\(ip & 255)" }
            current = entry.pointee.ai_next
        }
        guard let result else { throw error }
        return result
    }
}
