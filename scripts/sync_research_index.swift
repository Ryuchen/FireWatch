import Foundation
import CryptoKit

let sources: [(String,String,String,String)] = [
    ("AQR Capital Management", "美国", "https://www.aqr.com/Insights", #"/Insights/Research/[^/]+/[^/]+/?"#),
    ("Oaktree Capital Management", "美国", "https://www.oaktreecapital.com/insights/memos", #"/insights/memo/[^/]+/?"#),
    ("Amundi Investment Institute", "法国", "https://research-center.amundi.com/", #"/article/[^/]+/?"#),
    ("GIC", "新加坡", "https://www.gic.com.sg/thinkspace/", #"/thinkspace/(?:macro-outlook|portfolio-construction|long-term-investing)/[^/]+/?"#),
    ("香港金融管理局", "中国香港", "https://www.hkma.gov.hk/eng/data-publications-and-research/research/research-memorandums/",
     #"/media/eng/publication-and-research/research/research-memorandums/\d{4}/[^/]+\.pdf"#),
    ("Bank for International Settlements", "瑞士", "https://www.bis.org/doclist/bis_fsi_publs.rss", #"/(?:publications/[^/]+|(?:publ|papers|bcbs|cpmi|fsi|statistics)/.+\.htm)"#),
]

// Only collect bibliographic metadata from each institution's listing.
struct Entry: Codable {
    let id, institution, region, title, url, listing: String
    var first_seen: String
    var published: String?
    enum CodingKeys: String, CodingKey { case id, institution, region, title, url, listing, first_seen, published }

    func encode(to encoder: Encoder) throws {
        var record = encoder.container(keyedBy: CodingKeys.self)
        try record.encode(id, forKey: .id)
        try record.encode(institution, forKey: .institution)
        try record.encode(region, forKey: .region)
        try record.encode(title, forKey: .title)
        try record.encode(url, forKey: .url)
        try record.encode(listing, forKey: .listing)
        try record.encode(first_seen, forKey: .first_seen)
        try record.encode(published, forKey: .published)
    }
}

struct Index: Codable {
    let version: Int
    let items: [Entry]
}

func entries(_ source: (String,String,String,String), _ data: Data) throws -> [Entry] {
    let (name,region,listing,pattern) = source
    guard let base = URL(string: listing) else { throw URLError(.badURL) }
    let rss = base.pathExtension == "rss"
    let doc = try XMLDocument(data: data, options: rss ? [.nodeLoadExternalEntitiesNever] : [.nodeLoadExternalEntitiesNever,.documentTidyHTML])
    let nodes = try doc.nodes(forXPath: rss ? "//*[local-name()='item']" : "//*[local-name()='a'][@href]")
    let path = try NSRegularExpression(pattern:"^(?:"+pattern+")$",options:.caseInsensitive)
    var results = [Entry]()
    for case let node as XMLElement in nodes {
        func field(_ key: String) throws -> String? {
            try node.nodes(forXPath:"./*[local-name()='\(key)']").first?.stringValue
        }
        guard let href = rss ? try field("link") : node.attribute(forName:"href")?.stringValue,
              let url = URL(string: href, relativeTo: base)?.absoluteURL,
              url.scheme == "https", url.host == base.host, url.port == nil, url.user == nil, url.password == nil,
              path.firstMatch(in:url.path,range:NSRange(url.path.startIndex...,in:url.path)) != nil,
              var parts = URLComponents(url:url,resolvingAgainstBaseURL:true),
              let label = rss ? try field("title") : node.stringValue else { continue }
        parts.query = nil
        parts.fragment = nil
        let title = label.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        guard let link = parts.string, (5...400).contains(title.count) else { continue }
        if name.hasPrefix("Amundi") {
            func words(_ text:String) -> Set<String> {
                Set(text.lowercased().matches(of: #/[a-z0-9]+/#).map { String($0.output) })
            }
            let slug = words(url.lastPathComponent)
            guard Double(slug.intersection(words(title)).count) >= max(2,Double(slug.count)*0.65),
                  title.split(separator:" ").count <= slug.count+5 else { continue }
        }
        let key = SHA256.hash(data:Data(link.utf8)).prefix(12).map { String(format:"%02x",$0) }.joined()
        let date = rss ? try field("date").map { String($0.prefix(10)) } : nil
        if let date { _ = try Date(date,strategy:Date.ISO8601FormatStyle().year().month().day()) }
        results.append(Entry(id:key,institution:name,region:region,title:title,url:link,listing:listing,
                            first_seen:String(Date().ISO8601Format().prefix(10)),published:date))
    }
    guard !results.isEmpty else { throw URLError(.cannotParseResponse) }
    return results
}

func refresh() async throws -> Bool {
    let index = URL(fileURLWithPath:"research-index/reports.json")
    let archive = try JSONDecoder().decode(Index.self,from:Data(contentsOf:index))
    guard archive.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
    var items = [String:Entry]()
    for row in archive.items {
        guard items.updateValue(row,forKey:row.id) == nil else { throw CocoaError(.fileReadCorruptFile) }
    }
    let session = URLSession(configuration:.ephemeral)
    defer { session.invalidateAndCancel() }
    var failures = 0
    for source in sources {
        do {
            guard let url = URL(string:source.2) else { throw URLError(.badURL) }
            var request = URLRequest(url:url,timeoutInterval:35)
            request.setValue("Mozilla/5.0 (compatible; FireWatch Research Index)",forHTTPHeaderField:"User-Agent")
            let (bytes,response) = try await session.bytes(for:request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == url.host,
                  response.url?.scheme == "https" else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 4_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            let rows = try entries(source,data)
            for var row in rows {
                if let existing = items[row.id] { row.first_seen = existing.first_seen }
                items[row.id] = row
            }
            print(source.0,rows.count)
        } catch {
            failures += 1
            print(source.0,error.localizedDescription)
        }
    }
    if failures == sources.count { return false }
    let ordered = items.values.sorted { ($0.published ?? $0.first_seen,$0.id) > ($1.published ?? $1.first_seen,$1.id) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
    try (encoder.encode(Index(version:1,items:ordered))+Data([10])).write(to:index,options:.atomic)
    return failures == 0
}

if CommandLine.arguments.dropFirst().first == "--self-test" {
    let html = #"<html><body><a href="/Insights/Research/test/item?a=1">Test title</a><a href="https://invalid.test/Insights/Research/a/b">Ignore</a></body></html>"#
    let rss = "<rss><channel><item><link>https://www.bis.org/publ/test.htm</link><title>Annual report</title><date>2025-01-20T00:00:00Z</date></item></channel></rss>"
    let items = try entries(sources[0],Data(html.utf8))+entries(sources[5],Data(rss.utf8))
    guard items.count == 2,items[0].url == "https://www.aqr.com/Insights/Research/test/item",
          items[1].published == "2025-01-20", items[0].id.count == 24 else { throw URLError(.cannotParseResponse) }
    print("Report index verified")
} else if CommandLine.arguments.count != 1 { exit(2) }
else if try await !refresh() { exit(1) }
