using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace IPreview;

internal sealed record PhotoPage(string Url, string Title, string Author, string Caption, string Published)
{
    public override string ToString() =>
        $"标题　{Show(Title)}\n署名　{Show(Author)}\n图注　{Show(Caption)}\n网页发布日期　{Show(Published)}\n证据　{Url}";
    private static string Show(string value) => value == "" ? "未提供" : value;
    private const int Limit = 2 * 1024 * 1024;

    internal static bool IsPublic(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetwork) return false;
        var b = address.GetAddressBytes();
        return b[0] is not (0 or 10 or 127 or >= 224) && (b[0], b[1], b[2]) is not
            ((100, >= 64 and <= 127, _) or (169, 254, _) or (172, >= 16 and <= 31, _) or
             (192, 168, _) or (192, 0, <= 2) or (192, 88, 99) or (198, 18 or 19, _) or
             (198, 51, 100) or (203, 0, 113));
    }

    public static async Task<PhotoPage> Fetch(string address, CancellationToken token)
    {
        if (!PhotoFields.ValidSource(address) || address.Length > 4096 ||
            new Uri(address) is not { Scheme: "https", Port: 443, HostNameType: UriHostNameType.Dns } uri ||
            !uri.Host.Contains('.') || uri.Host.EndsWith('.') ||
            new[] { ".local", ".localhost", ".internal", ".home.arpa" }.Any(uri.IdnHost.EndsWith))
            throw new IOException("仅支持公开 HTTPS 域名和标准端口。");
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(15));
        IPAddress[] ips;
        try { ips = await Dns.GetHostAddressesAsync(uri.IdnHost, AddressFamily.InterNetwork, timeout.Token); }
        catch (SocketException e) { throw new IOException("域名解析失败，请检查网址与网络，或粘贴源码。", e); }
        if (ips.Length == 0 || !ips.All(IsPublic)) throw new IOException("需要公开 IPv4 地址。");
        using var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            UseProxy = false,
            ConnectCallback = async (_, ct) =>
            {
                var socket = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
                try
                {
                    await socket.ConnectAsync(ips[0], 443, ct);
                    return new NetworkStream(socket, ownsSocket: true);
                }
                catch { socket.Dispose(); throw; }
            }
        };
        using var client = new HttpClient(handler) { MaxResponseContentBufferSize = Limit };
        using var response = await client.GetAsync(uri, timeout.Token);
        if (response.StatusCode != HttpStatusCode.OK ||
            response.Content.Headers.ContentType?.MediaType?.ToLowerInvariant() is not ("text/html" or "application/xhtml+xml"))
            throw new IOException("请输入最终网页地址，不自动跟随跳转。");
        return Extract(address, new UTF8Encoding(false, true).GetString(await response.Content.ReadAsByteArrayAsync(timeout.Token)));
    }

    public static PhotoPage Extract(string address, string html)
    {
        if (!PhotoFields.ValidSource(address) || Encoding.UTF8.GetByteCount(html) > Limit ||
            html.Contains("<!ENTITY", StringComparison.OrdinalIgnoreCase))
            throw new IOException("请核对来源网址和网页源码，限 2 MB。");
        static Regex Pattern(string pattern) => new(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant |
            RegexOptions.Singleline | RegexOptions.NonBacktracking, TimeSpan.FromSeconds(1));
        var attrs = Pattern("""([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))""");
        var markup = Pattern("<[^>]+>");
        string Clean(string s) => WebUtility.HtmlDecode(markup.Replace(s, "")).Trim();
        var meta = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var captions = new List<string>();
        List<(JsonElement Item, bool Story, string Link)> nodes = [];
        var basis = new Uri(address);
        string title = "";
        var parts = Pattern(@"<!--.*?-->|<(meta|base)\b([^>]*)>|<script\b([^>]*)>(.*?)</script\s*>|<title\b[^>]*>(.*?)</title\s*>|<figcaption\b[^>]*>(.*?)</figcaption\s*>");
        foreach (Match part in parts.Matches(html))
        {
            var g = part.Groups;
            if (g[5].Success) title = Clean(g[5].Value);
            if (g[6].Success) captions.Add(Clean(g[6].Value));
            var fields = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (Match attr in attrs.Matches(g[2].Value + g[3].Value))
                fields[attr.Groups[1].Value] = WebUtility.HtmlDecode(attr.Groups[2].Value + attr.Groups[3].Value + attr.Groups[4].Value).Trim();
            if (g[1].Value.Equals("base", StringComparison.OrdinalIgnoreCase) &&
                Uri.TryCreate(new Uri(address), fields.GetValueOrDefault("href"), out var candidate)) basis = candidate;
            var name = fields.GetValueOrDefault("property") ?? fields.GetValueOrDefault("name") ?? fields.GetValueOrDefault("itemprop");
            if (name != null && fields.GetValueOrDefault("content") is { Length: > 0 } value) meta[name] = value;
            if (!g[4].Success || fields.GetValueOrDefault("type") != "application/ld+json") continue;
            JsonElement root;
            try { root = JsonSerializer.Deserialize<JsonElement>(g[4].Value); }
            catch (JsonException) { continue; }
            foreach (var item in Items(root).SelectMany(n => Items(Get(n, "@graph")).Prepend(n)))
            {
                var types = Items(Get(item, "@type")).Select(Text).ToArray();
                bool story = types.Any(t => t.EndsWith("Article", StringComparison.Ordinal) || t == "BlogPosting");
                if (!story && !types.Contains("WebPage") && !types.Contains("ImageObject") &&
                    !(types.Length == 0 && First(item, "headline", "datePublished") != "")) continue;
                var main = Get(item, "mainEntityOfPage");
                nodes.Add((item, story, Pick(Text(main), First(main, "@id"), First(item, "url", "@id"))));
            }
        }
        var matches = nodes.Where(n => n.Link != "" && Uri.TryCreate(basis, n.Link, out var u) && u == new Uri(address)).ToList();
        if (matches.Any(n => n.Story)) matches.RemoveAll(n => !n.Story);
        var node = matches.Count == 1 ? matches[0].Item :
            matches.Count == 0 && nodes.Count == 1 && nodes[0].Link == "" ? nodes[0].Item : default;
        var author = Get(node, "author");
        if (author.ValueKind == JsonValueKind.Undefined) author = Get(node, "creator");
        var byline = string.Join("、", Items(author).Select(a => Pick(Text(a), First(a, "name"))).Where(s => s != ""));
        string M(string key) => meta.GetValueOrDefault(key, "");
        var page = new PhotoPage(address, Pick(M("og:title"), First(node, "headline", "name"), M("headline"), title),
            Pick(M("author"), byline, M("article:author")),
            Pick(captions.Count == 1 ? captions[0] : "", First(node, "caption"), M("caption"), M("og:image:alt"), M("twitter:image:alt")),
            Pick(M("article:published_time"), First(node, "datePublished"), M("datepublished")));
        if (Pick(page.Title, page.Author, page.Caption, page.Published) == "") throw new IOException("未找到可核对的信息，可只保存网址。");
        return page;
    }

    private static string Pick(params string[] values) => values.FirstOrDefault(s => !string.IsNullOrWhiteSpace(s)) ?? "";
    private static string Text(JsonElement e) => e.ValueKind == JsonValueKind.String ? e.GetString()!.Trim() : "";
    private static JsonElement Get(JsonElement e, string key) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var value) ? value : default;
    private static string First(JsonElement e, params string[] keys) => Pick(keys.Select(k => Text(Get(e, k))).ToArray());
    private static IEnumerable<JsonElement> Items(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Array => e.EnumerateArray(),
        JsonValueKind.Undefined => [],
        _ => [e]
    };
}
