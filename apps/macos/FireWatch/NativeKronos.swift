import Foundation

actor NativeKronos {
    static let shared = NativeKronos()
    typealias Vector = KronosWeights.Vector
    private typealias Row = [String: JSONValue]
    private static let fields = ["open","high","low","close","volume","amount"]

    private struct BarInput {
        let time: Date
        let zone: TimeZone
        let values: Vector

        init(_ value: JSONValue, mainland: Bool) throws {
            guard let stamp = value["time"]?.stringValue else { throw KronosWeights.invalid }
            let iso = stamp.count == 10 ? stamp + (mainland ? "T15:00:00+08:00" : "T00:00:00Z") : stamp
            let offset = iso.firstMatch(of: /([+-])(\d\d):(\d\d)$/)
            if let offset, let h = Int(offset.2), let m = Int(offset.3), m < 60,
               let zone = TimeZone(secondsFromGMT: (offset.1 == "-" ? -1 : 1)*(h*3600+m*60)) {
                self.zone = zone
            } else { zone = .gmt }
            let string = offset == nil && !iso.hasSuffix("Z") ? iso + "Z" : iso
            guard let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains("."))) else {
                throw KronosWeights.invalid
            }
            time = date
            func number(_ key: String, optional: Bool = false) throws -> Double {
                if optional && (value[key] == nil || value[key] == .null) { return 0 }
                guard let n = value[key]?.doubleValue ?? value[key]?.stringValue.flatMap(Double.init),
                      n.isFinite, abs(n) <= 1e16 else { throw KronosWeights.invalid }
                return n
            }
            var prices = try NativeKronos.fields.prefix(4).map { try number($0) }
            let volume = try number("volume",optional: true), amount = try number("amount",optional: true)
            let turnover: Double
            if mainland {
                turnover = (value["amount"] ?? .null) == .null ? volume * prices[3] : amount
            } else {
                turnover = (amount == 0 ? volume : amount) * prices[3]
            }
            prices += [volume,turnover]
            values = prices.map(Float.init)
        }
    }

    static func nextCloses(after last:Date,count:Int) throws -> [Date] {
        let trading = try DecisionDay()
        var next = trading.calendar.startOfDay(for:last).addingTimeInterval(15*3600)
        var closes = [Date]()
        while closes.count < count {
            next.addTimeInterval(86400)
            switch trading.phase(next) {
            case .post: closes.append(next)
            case .closed: continue
            default: throw APIError.http(status:422,detail:"交易日历未覆盖预测区间，请先补齐日历或缩短预测期。")
            }
        }
        return closes
    }

    func forecast(_ body: JSONValue?) throws -> JSONValue {
        let invalid = KronosWeights.invalid
        let id = body?["model_id"] ?? .text(KronosWeights.Model.small.id)
        guard let variant = KronosWeights.Model.allCases.first(where:{ id == .text($0.id) }) else { throw KronosWeights.missing }
        let tokenizerID = JSONValue.text("NeoQuasar/Kronos-"+variant.tokenizer)
        guard (body?["tokenizer_id"] ?? tokenizerID) == tokenizerID else { throw invalid }
        let mainland = body?["calendar"] == .text("CN")
        guard mainland || body?["calendar"] == nil,
              let bars = body?["bars"]?.arrayValue, bars.count <= 100_000,
              let length = body?["pred_len"]?.intValue, (1...512).contains(length), bars.count >= (mainland ? 2:length+2),
              let context = (body?["max_context"] ?? .number(512)).intValue, (max(2,length)...variant.context).contains(context),
              let temperature = (body?["T"] ?? .number(1)).doubleValue, temperature.isFinite, temperature > 0,
              let probability = (body?["top_p"] ?? .number(0.9)).doubleValue, (0...1).contains(probability),
              let samples = (body?["sample_count"] ?? .number(1)).intValue, (1...64).contains(samples),
              length*samples <= 512 else { throw invalid }
        let history = try bars.map { try BarInput($0,mainland:mainland) }.sorted { $0.time < $1.time }
        let inputs:ArraySlice<BarInput>,future:[Date]
        var calendar = Calendar(identifier: .gregorian)
        if mainland {
            calendar.timeZone = NativeStrategy.zone
            inputs = history.suffix(context)
            guard let last = inputs.last, Set(inputs.map { calendar.startOfDay(for:$0.time) }).count == inputs.count else { throw invalid }
            future = try Self.nextCloses(after:last.time,count:length)
        } else {
            // Calendar-free requests replay the archived predictor's holdout and timestamp anchor.
            calendar.timeZone = history[0].zone
            inputs = history.prefix(min(history.count-length,context))
            let anchor = inputs.count + length - 2
            let last = history[anchor].time
            let stride = last.timeIntervalSince(history[anchor-1].time)
            guard stride > 0 else { throw invalid }
            future = (1...length).map { last.addingTimeInterval(stride * Double($0)) }
        }
        let lookback = inputs.count
        let stamps = try (inputs.map(\.time) + future).map { date -> [Int] in
            let components = calendar.dateComponents([.minute,.hour,.weekday,.day,.month,.year], from: date)
            guard let m = components.minute, let h = components.hour, let w = components.weekday,
                  let day = components.day, let month = components.month, let year = components.year, (1...9999).contains(year) else { throw invalid }
            return [h,(w+5)%7,day,month,m]
        }
        try Task.checkCancellation()
        let tokenizer = try KronosWeights(variant,tokenizer: true)
        let model = try KronosWeights(variant,tokenizer: false)
        var x = inputs.flatMap(\.values)
        var center = Vector(repeating: 0, count: 6), scale = center
        for i in x.indices { center[i%6] += x[i] }
        for j in center.indices { center[j] /= Float(lookback) }
        for i in x.indices {
            x[i] -= center[i%6]
            scale[i%6] += x[i]*x[i]
        }
        for j in scale.indices { scale[j] = sqrt(scale[j] / Float(lookback)) + 1e-5 }
        guard scale.allSatisfy(\.isFinite) else { throw invalid }
        for i in x.indices { x[i] = max(-5,min(5,x[i]/scale[i%6])) }
        let initial = try tokenizer.encode(x)
        var output = Vector(repeating: 0, count: length*6)
        for _ in 0..<samples {
            var tokens = initial
            for _ in 0..<length {
                let start = max(0,tokens.count-context)
                let next = try model.predict(tokens[start...], stamps: stamps, temperature: temperature, probability: probability)
                tokens.append(next)
            }
            let values = try tokenizer.decode(tokens.suffix(context))
            for i in output.indices { output[i] += values[values.count-output.count+i] / Float(samples) }
        }
        let rows = try future.enumerated().map { i, date -> JSONValue in
            var row: Row = ["source": .text("kronos"), "source_url": .text("https://huggingface.co/"+variant.id),
                            "time": .text(String(date.ISO8601Format().dropLast()) + "+00:00")]
            for j in Self.fields.indices {
                let value = output[i*6+j]*scale[j] + center[j]
                guard value.isFinite else { throw invalid }
                row[Self.fields[j]] = .number(Double(value))
            }
            return .object(row)
        }
        return .object(["forecast":.array(rows)])
    }
}

private extension KronosWeights {
    func encode(_ x: Vector) throws -> [Int] {
        let hidden = try blocks(linear(x,"embed",6,256),"encoder",256,3)
        let values = try linear(hidden,"quant_embed",256,20)
        var tokens = [Int](repeating: 0,count: values.count/20)
        for i in values.indices where values[i] > 0 { tokens[i/20] |= 1 << (i%20) }
        return tokens
    }

    func decode(_ tokens: ArraySlice<Int>) throws -> Vector {
        let scale: Float = 1 / sqrt(20)
        let input = tokens.flatMap { token in (0..<20).map { token & (1 << $0) == 0 ? -scale : scale } }
        let hidden = try blocks(linear(input,"post_quant_embed",20,256),"decoder",256,3)
        return try linear(hidden,"head",256,6)
    }

    func predict(_ tokens: ArraySlice<Int>, stamps: [[Int]], temperature: Double, probability: Double) throws -> Int {
        let first = try tensor("embedding.emb_s1.weight")
        let second = try tensor("embedding.emb_s2.weight")
        let fields = try ["hour","weekday","day","month","minute"].map { try tensor("time_emb." + $0 + "_embed.weight") }
        let width = model.width
        let scale = sqrt(Float(width))
        var raw = Vector()
        for code in tokens {
            raw += first[((code & 1023)*width)...].prefix(width)
            raw += second[((code >> 10)*width)...].prefix(width)
        }
        for i in raw.indices { raw[i] *= scale }
        var input = try linear(raw,"embedding.fusion_proj",width*2,width)
        for (row,index) in tokens.indices.enumerated() {
            for j in 0..<width {
                var time: Float = 0
                for k in fields.indices { time += fields[k][stamps[index][k]*width+j] }
                input[row*width+j] += time
            }
        }
        let hidden = try norm(blocks(input,"transformer",width,model.layers),"norm",width)
        let last = Array(hidden.suffix(width))
        func sample(_ features: Vector, head: String) throws -> Int {
            let logits = try linear(features,"head.proj_" + head,width,1024)
            guard let peak = logits.max(), peak.isFinite else { throw Self.invalid }
            let probabilities = logits.map { exp(Double($0-peak)/temperature) }
            let indices = probabilities.indices.sorted { probabilities[$0] > probabilities[$1] }
            let cutoff = probabilities.reduce(0,+) * probability
            var sum = 0.0
            for i in indices {
                sum += probabilities[i]
                if probability > 0 && sum > cutoff { break }
            }
            guard sum.isFinite, sum > 0 else { throw Self.invalid }
            var draw = Double.random(in: 0..<sum)
            for i in indices {
                draw -= probabilities[i]
                if draw < 0 { return i }
            }
            throw Self.invalid
        }
        let a = try sample(last, head:"s1")
        let sibling = Array(first[(a*width)...].prefix(width))
        let cross = try attention(hidden,"dep_layer.cross_attn",width,sibling:sibling)
        let residual = zip(last,cross).map(+)
        let b = try sample(norm(residual,"dep_layer.norm",width),head:"s2")
        return a | (b << 10)
    }
}
