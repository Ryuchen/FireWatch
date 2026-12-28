import Foundation

struct StatementFile {
    let records: [JSONValue]
    let source: String

    init(_ data: Data, csv: Bool) throws {
        guard data.count <= 24000 else { throw APIError.http(status:413,detail:"台账文件不能超过 24,000 字节。") }
        if csv {
            records = try Self.rows(data)
            source = "statement"
        } else {
            let payload = try JSONDecoder().decode(JSONValue.self,from:data)
            guard let list = payload["records"]?.arrayValue ?? payload.arrayValue,
                  let kind = (payload["source"] ?? .text("statement")).stringValue, kind.unicodeScalars.count <= 64 else { throw NativeLedger.invalid }
            records = list
            source = kind
        }
        guard !records.isEmpty, records.allSatisfy({ $0.objectValue != nil }) else { throw NativeLedger.invalid }
    }

    var body: JSONValue { .object(["source":.text(source),"records":.array(records)]) }

    static func occurrence(_ raw: JSONValue?) throws -> Date? {
        guard let raw, raw != .null else { return nil }
        guard let text = raw.stringValue,
              text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,6})?(?:Z|[+-](?:0[0-9]|1[0-3]):[0-5][0-9]|[+-]14:00)/) != nil,
              !text.hasSuffix("-00:00"), (try? PortfolioHistory.parseDay(String(text.prefix(10)))) != nil,
              let value = try? ResearchDataset.time(raw), value <= Date() else {
            throw APIError.http(status:422,detail:"发生时间必须是已发生的日期和时刻，含 Z 或明确时区偏移。")
        }
        return value
    }

    private static func rows(_ data:Data) throws -> [JSONValue] {
        let invalid = APIError.http(status:422,detail:"请检查 CSV 编码、列名、引号与数据格式。")
        guard var text = String(data:data,encoding:.utf8) else { throw invalid }
        if text.first == "\u{feff}" { text.removeFirst() }
        var headers = [String](), values = [String](), output = [JSONValue]()
        var field = "", quoted = false, closed = false
        func emit() throws {
            if headers.isEmpty {
                guard values.contains("request_id"), !values.contains(""), Set(values).count == values.count else { throw invalid }
                headers = values
            } else {
                guard headers.count == values.count else { throw invalid }
                var row = [String:JSONValue]()
                for (key,raw) in zip(headers,values) {
                    let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
                    if value.isEmpty { continue }
                    if key == "quantity" {
                        guard let number = Int(value), let n = Double(exactly:number) else { throw invalid }
                        row[key] = .number(n)
                    } else { row[key] = .text(value) }
                }
                output.append(.object(row))
            }
            values.removeAll(keepingCapacity:true)
        }
        for char in text {
            if quoted {
                if char == "\"" { closed = true; quoted = false }
                else { field.append(char) }
            } else if char == "\"" && (closed || field.isEmpty) {
                if closed { field.append(char) }
                quoted = true
                closed = false
            } else if char == "," || char.isNewline {
                if char.isNewline && !closed && field.isEmpty && values.isEmpty { continue }
                values.append(field)
                field = ""
                closed = false
                if char.isNewline { try emit() }
            } else {
                guard !closed else { throw invalid }
                field.append(char)
            }
        }
        guard !quoted else { throw invalid }
        if !values.isEmpty || !field.isEmpty || closed {
            values.append(field)
            try emit()
        }
        return output
    }
}
