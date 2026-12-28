import Foundation
import os

enum ExchangeCalendar {
    static let address = "https://www.sse.com.cn/disclosure/dealinstruc/closed/"
    private static let supplements = OSAllocatedUnfairLock(initialState: [String:JSONValue]())

    static func merged(_ bundled: [String:JSONValue]) -> JSONValue {
        .object(supplements.withLock { bundled.merging($0) { original,_ in original } })
    }

    static func install(_ notice: (year:String, days:[String])) {
        supplements.withLock { $0[notice.year] = .array(notice.days.map(JSONValue.text)) }
    }

    static func restore(from directory: URL, receive: ((year:String, days:[String])) -> Void = install) throws {
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
        for file in files where file.lastPathComponent.wholeMatch(of:/sse-20[0-9]{2}\.notice/) != nil {
            let values = try file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= 2_097_152 else { throw APIError.invalidResponse }
            let result = try parse(Data(contentsOf:file))
            guard file.lastPathComponent == "sse-\(result.year).notice" else { throw APIError.invalidResponse }
            receive(result)
        }
    }

    static func parse(_ data: Data) throws -> (year:String, days:[String]) {
        let invalid = APIError.http(status:502,detail:"未取得可核验的上交所休市安排。")
        guard data.count <= 2_097_152, let html = String(data:data,encoding:.utf8),
              let table = html.firstMatch(of:/<strong[^>]*>\s*(20[0-9]{2})年休市安排\s*<\/strong>[\s\S]*?<table\b[^>]*>([\s\S]*?)<\/table>/) else { throw invalid }
        let year = String(table.1)
        let holidays:Set = ["元旦","春节","清明节","劳动节","端午节","中秋节","国庆节"]
        var labels = Set<String>(), closures = Set<String>()
        func date(_ month: Substring, _ day: Substring) throws -> Date {
            guard let m = Int(month), let d = Int(day) else { throw invalid }
            let text = year+String(format:"-%02d-%02d",m,d)
            let result = try PortfolioHistory.parseDay(text)
            guard result.ISO8601Format(PortfolioHistory.dayFormat) == text else { throw invalid }
            return result
        }
        for row in table.2.matches(of:/<tr\b[^>]*>([\s\S]*?)<\/tr>/) {
            let cells = row.1.matches(of:/<td\b[^>]*>([\s\S]*?)<\/td>/).map {
                String($0.1).replacing(/<[^>]+>/,with:"").replacingOccurrences(of:"&nbsp;",with:" ")
            }
            guard cells.count == 2 else { continue }
            let group = holidays.filter { cells[0].contains($0) }
            if group.isEmpty { continue }
            let spans = cells[1].matches(of:/([0-9]{1,2})月([0-9]{1,2})日(?:（[^）]*）)?(?:\s*(?:至|—|－|-)\s*([0-9]{1,2})月([0-9]{1,2})日(?:（[^）]*）)?)?\s*休市/)
            guard !spans.isEmpty else { throw invalid }
            labels.formUnion(group)
            for span in spans {
                var start = try date(span.1,span.2)
                let end = try date(span.3 ?? span.1,span.4 ?? span.2)
                guard (0...14*86400).contains(end.timeIntervalSince(start)) else { throw invalid }
                while start <= end {
                    closures.insert(start.ISO8601Format(PortfolioHistory.dayFormat))
                    start.addTimeInterval(86400)
                }
            }
        }
        guard labels == holidays else { throw invalid }
        return (year,closures.sorted())
    }
}
