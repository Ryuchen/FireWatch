import Foundation

/// Only explicit selections and public market fields can be sent as research material.
struct ResearchSnapshot: Sendable {
    let symbols: [String]
    let title: String
    let value: JSONValue

    init(page:WorkspaceSection,scope:[String],quotes:[String:Quote]) throws {
        symbols = Array(scope.prefix(6))
        guard !symbols.isEmpty,Set(symbols).count == symbols.count else { throw APIError.invalidResponse }
        let rows = try symbols.map { symbol -> String in
            guard try MarketSymbol.normalize(symbol) == symbol else { throw APIError.invalidResponse }
            guard let quote = quotes[symbol],let price = quote.price else { return symbol+" · 暂无报价" }
            return "\(symbol) · \(quote.name.prefix(80)) · \(price) \(quote.currency) · \(quote.asOf) · \(quote.source)"+(quote.stale ? " · 过期":"")
        }
        title = page.title+" · \(symbols.count) 只行情"
        value = .object(["kind":.text(page == .overview ? "station":"watchlist"),"title":.text(title),
                         "symbols":.array(symbols.map(JSONValue.text)),"text":.text(String(rows.joined(separator:"\n").prefix(3000)))])
    }

    private struct Point {
        let index:Int,price:Double,top:Bool
        var position:Int
    }
    private typealias Move = (from:Point,to:Point)

    private static func chain(_ points:[Point],connect:(Int,Int)->Bool) -> [Move] {
        var pivots = [Point]()
        for point in points {
            guard let last = pivots.last else { pivots.append(point); continue }
            guard point.top ? point.price > last.price : point.price < last.price else { continue }
            if point.top == last.top {
                if pivots.count == 1 || connect(pivots[pivots.count-2].position,point.position) { pivots[pivots.count-1] = point }
            } else if connect(last.position,point.position) { pivots.append(point) }
        }
        return Array(zip(pivots,pivots.dropFirst()))
    }

    static func layers(_ rows:[Bar]) -> JSONValue {
        typealias RangeBar = (high:Double,low:Double,h:Int,l:Int)
        func contains(_ a:RangeBar,_ b:RangeBar) -> Bool {
            a.high >= b.high && a.low <= b.low || b.high >= a.high && b.low <= a.low
        }
        let raw = rows.enumerated().map { i,bar -> RangeBar in (bar.high,bar.low,i,i) }
        var rising = zip(raw,raw.dropFirst()).first(where: { !contains($0,$1) }).map { $1.high > $0.high } ?? true
        var merged = [RangeBar]()
        for bar in raw {
            guard var last = merged.last else { merged.append(bar); continue }
            if !contains(last,bar) { rising = bar.high > last.high; merged.append(bar); continue }
            if rising ? bar.high > last.high : bar.high < last.high { last.high = bar.high; last.h = bar.h }
            if rising ? bar.low > last.low : bar.low < last.low { last.low = bar.low; last.l = bar.l }
            merged[merged.count-1] = last
        }
        var points = [Point]()
        for i in merged.indices.dropFirst().dropLast(2) {
            let a = merged[i-1],b = merged[i],c = merged[i+1]
            let up = b.high > max(a.high,c.high) && b.low > max(a.low,c.low)
            let down = b.high < min(a.high,c.high) && b.low < min(a.low,c.low)
            if up || down { points.append(Point(index:up ? b.h:b.l,price:up ? b.high:b.low,top:up,position:i)) }
        }
        let strokes = chain(points) { $1-$0 >= 4 }
        func overlap(_ i:Int) -> (Double,Double) {
            var low = -Double.infinity,high = Double.infinity
            for move in strokes[i..<(i+3)] {
                low = max(low,min(move.from.price,move.to.price))
                high = min(high,max(move.from.price,move.to.price))
            }
            return (low,high)
        }
        var zones = [JSONValue](),i = 0
        while i+2 < strokes.count {
            let (low,high) = overlap(i)
            guard low < high else { i += 1;continue }
            var end = i+2
            while end+1 < strokes.count {
                let next = strokes[end+1]
                if max(next.from.price,next.to.price) <= low || min(next.from.price,next.to.price) >= high { break }
                end += 1
            }
            zones.append(.object(["low":.number(low),"high":.number(high),"start":.text(rows[strokes[i].from.index].time),
                                  "end":.text(rows[strokes[end].to.index].time)]))
            i = end+1
        }
        var candidates = [Point]()
        if strokes.count >= 5 {
            let pivots = [strokes[0].from]+strokes.map(\.to)
            for n in pivots.indices {
                var p = pivots[n]
                p.position = n
                if n == 0 { candidates.append(p); continue }
                guard n>=2,n+2<pivots.count else { continue }
                let left = pivots[n-2].price,right = pivots[n+2].price
                if p.top ? p.price > max(left,right):p.price < min(left,right) { candidates.append(p) }
            }
        }
        let segments = chain(candidates) { a,b in
            guard b-a >= 3 else { return false }
            let (low,high) = overlap(a)
            return low < high
        }
        func point(_ p:Point,kind:Bool = false) -> JSONValue {
            var fields:[String:JSONValue] = ["time":.text(rows[p.index].time),"price":.number(p.price)]
            if kind { fields["kind"] = .text(p.top ? "top":"bottom") }
            return .object(fields)
        }
        func layer<T>(_ list:[T],_ entry:(T)->JSONValue) -> JSONValue {
            .object(["count":.number(Double(list.count)),"items":.array(list.suffix(5).map(entry))])
        }
        func move(_ m:Move) -> JSONValue { .object(["from":point(m.from),"to":point(m.to)]) }
        return .object(["fractals":layer(points) { point($0,kind:true) },"strokes":layer(strokes,move),
                        "zones":layer(zones) { $0 },"segments":layer(segments,move)])
    }

    init(chart:JSONValue, symbol:String,period:String,basis:String) throws {
        guard chart["symbol"] == .text(symbol),chart["period"] == .text(period),chart["adjustment"] == .text(basis),
              ["day","week","month","m15","m30","m60"].contains(period),["raw","qfq"].contains(basis),
              let values = chart["rows"]?.arrayValue,chart["stale"] != .bool(true) else { throw APIError.invalidResponse }
        let bars = values.suffix(1500).compactMap(Bar.init(value:))
        guard let first = bars.first,let last = bars.last,bars.count == min(values.count,1500),
              bars.allSatisfy({ $0.low>0 && $0.low<=min($0.open,$0.close) && $0.high>=max($0.open,$0.close) && $0.high<=1e12 }),
              zip(bars,bars.dropFirst()).allSatisfy({ $0.time<$1.time }) else { throw APIError.invalidResponse }
        symbols = [symbol]
        title = "\(symbol) · \(period) · \(bars.count) 根 K 线"
        value = .object(["symbol":.text(symbol),"period":.text(period),"adjustment":.text(basis),"start":.text(first.time),
                         "end":.text(last.time),"candle_count":.number(Double(bars.count)),"last_close":.number(last.close),"layers":Self.layers(bars)])
    }
}
