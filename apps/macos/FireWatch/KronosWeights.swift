import Accelerate
import CryptoKit
import Foundation

// Kronos and KronosTokenizer, MIT, ShiYu (see Resources/Kronos-LICENSE.txt).
struct KronosWeights {
    typealias Vector = [Float]
    private struct Entry: Decodable {
        let dtype: String
        let data_offsets: [Int]
        let shape: [Int]
    }
    static let missing = APIError.http(status: 503, detail: "未找到匹配的 Kronos 模型或分词器权重，请检查本机模型缓存。")
    static let invalid = APIError.http(status: 422, detail: "请核对 Kronos 的行情、时间间隔、预测长度和采样参数。")
    private let tensors: [String: Vector]

    enum Model:String,CaseIterable {
        case small, mini, base
        var id:String { "NeoQuasar/Kronos-" + rawValue }
        var tokenizer:String { self == .mini ? "Tokenizer-2k":"Tokenizer-base" }
        var context:Int { self == .mini ? 2048:512 }
        var width:Int { self == .mini ? 256:self == .small ? 512:832 }
        var layers:Int { self == .mini ? 4:self == .small ? 8:12 }
    }
    let model:Model

    init(_ model:Model, tokenizer:Bool) throws {
        self.model = model
        let env = ProcessInfo.processInfo.environment
        let home = env["HF_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface").path
        let hub = URL(fileURLWithPath: env["HF_HUB_CACHE"] ?? home + "/hub")
        let name = tokenizer ? model.tokenizer:model.rawValue
        let hash:String, size:Int
        switch name {
        case "Tokenizer-base": (hash,size) = ("59d85f6af76a2c3b8240ea06cb21db4213b4eeca053f246b23e29cf832fc6bee",15842368)
        case "Tokenizer-2k": (hash,size) = ("b97ec46b3b72160509e289183eaf7bdf5f0dac5bb9b49522f6d46638a99a8717",15842376)
        case "small": (hash,size) = ("b082dfcbd8e8c142a725c8bbb99781802f38fec81210e13479effb32b3c3e020",98980656)
        case "mini": (hash,size) = ("a7d5f37e2e9fbd9891f7d7d4f72574512dd1f704fee14223e0a8cd0fbf54197c",16440776)
        case "base": (hash,size) = ("abff193acab6db1a0368e9773e75799d11403b6d054ee6d5f0a11aeabc5f4b83",409264008)
        default: throw Self.missing
        }
        let url = hub.appendingPathComponent("models--NeoQuasar--Kronos-\(name)/blobs/" + hash).resolvingSymlinksInPath()
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey]), info.fileSize == size,
              let data = try? Data(contentsOf: url,options:.mappedIfSafe), data.count == size,
              SHA256.hash(data: data).map({ String(format:"%02x", $0) }).joined() == hash else { throw Self.missing }
        // Only decode the pinned F32 layouts above. Never deserialize executable model objects.
        let start = 8 + data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt64.self)) }
        let header = try JSONDecoder().decode([String:Entry].self, from: data[8..<start])
        var result = [String:Vector]()
        for (key, item) in header where item.dtype == "F32" {
            guard item.data_offsets.count == 2 else { throw Self.missing }
            let lower = start + item.data_offsets[0], upper = start + item.data_offsets[1]
            guard lower >= start, upper <= size, upper - lower == 4 * item.shape.reduce(1,*) else { throw Self.missing }
            result[key] = data.withUnsafeBytes { bytes in Array(UnsafeRawBufferPointer(rebasing: bytes[lower..<upper]).bindMemory(to: Float.self)) }
        }
        tensors = result
    }

    func tensor(_ name: String) throws -> Vector {
        guard let value = tensors[name] else { throw Self.missing }
        return value
    }

    func linear(_ x: Vector, _ key: String, _ width: Int, _ output: Int) throws -> Vector {
        let weight = try tensor(key + ".weight")
        let count = x.count / width
        guard count > 0, count * width == x.count, weight.count == width * output else { throw Self.missing }
        var z = Vector(repeating: 0, count: count * output)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(count), Int32(output), Int32(width),
                    1, x, Int32(width), weight, Int32(width), 0, &z, Int32(output))
        if let bias = tensors[key + ".bias"] {
            guard bias.count == output else { throw Self.missing }
            for i in z.indices { z[i] += bias[i % output] }
        }
        return z
    }

    func norm(_ x: Vector, _ key: String, _ width: Int) throws -> Vector {
        let weights = try tensor(key + ".weight")
        guard weights.count == width, x.count % width == 0 else { throw Self.missing }
        var result = x
        for offset in stride(from: 0, to: x.count, by: width) {
            var sum: Float = 0
            for i in offset..<offset+width { sum += x[i] * x[i] }
            let factor = 1 / sqrt(sum / Float(width) + 1e-5)
            for i in 0..<width { result[offset+i] *= factor * weights[i] }
        }
        return result
    }

    func attention(_ x: Vector, _ key: String, _ width: Int, sibling: Vector? = nil) throws -> Vector {
        let n = x.count / width, d = sibling == nil ? (width == 832 ? 52:64) : width/4
        let rows = sibling == nil ? n : 1
        var q = try linear(sibling ?? x,key + ".q_proj",width,width)
        var k = try linear(x,key + ".k_proj",width,width)
        let v = try linear(x,key + ".v_proj",width,width)
        if sibling == nil {
            let frequencies = try tensor(key + ".rotary.inv_freq")
            guard frequencies.count == d/2 else { throw Self.missing }
            for row in 0..<n {
                for j in frequencies.indices {
                    let phase = Float(row) * frequencies[j], c = cos(phase), s = sin(phase)
                    for a in stride(from: row*width+j, to: (row+1)*width, by: d) {
                        let b = a+d/2
                        (q[a],q[b]) = (c*q[a]-s*q[b],s*q[a]+c*q[b])
                        (k[a],k[b]) = (c*k[a]-s*k[b],s*k[a]+c*k[b])
                    }
                }
            }
        }
        var combined = Vector(repeating: 0, count: rows*width)
        let scale = 1 / sqrt(Float(d))
        for column in stride(from: 0, to: width, by: d) {
            var scores = Vector(repeating: 0, count: rows*n)
            q.withUnsafeBufferPointer { query in
                k.withUnsafeBufferPointer { keys in
                    cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,Int32(rows),Int32(n),Int32(d),
                                scale,query.baseAddress?.advanced(by:column),Int32(width),
                                keys.baseAddress?.advanced(by:column),Int32(width),0,&scores,Int32(n))
                }
            }
            for i in 0..<rows {
                let begin = i*n, end = begin + (sibling == nil ? i+1 : n)
                let maximum = scores[begin..<end].max() ?? 0
                var sum: Float = 0
                for j in begin..<end { scores[j] = exp(scores[j]-maximum); sum += scores[j] }
                for j in begin..<end { scores[j] /= sum }
                for j in end..<begin+n { scores[j] = 0 }
            }
            v.withUnsafeBufferPointer { values in
                combined.withUnsafeMutableBufferPointer { result in
                    cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasNoTrans,Int32(rows),Int32(d),Int32(n),
                                1,scores,Int32(n),values.baseAddress?.advanced(by:column),Int32(width),
                                0,result.baseAddress?.advanced(by:column),Int32(width))
                }
            }
        }
        return try linear(combined,key + ".out_proj",width,width)
    }

    func blocks(_ input: Vector, _ kind: String, _ width: Int, _ layers: Int) throws -> Vector {
        let inner = width == 832 ? 2048:width*2
        var x = input
        for index in 0..<layers {
            try Task.checkCancellation()
            let key = "\(kind).\(index)"
            let projected = try attention(norm(x,key + ".norm1",width),key + ".self_attn",width)
            for i in x.indices { x[i] += projected[i] }
            let y = try norm(x,key + ".norm2",width)
            var gate = try linear(y,key + ".ffn.w1",width,inner)
            let values = try linear(y,key + ".ffn.w3",width,inner)
            for i in gate.indices { gate[i] = gate[i] / (1 + exp(-gate[i])) * values[i] }
            let output = try linear(gate,key + ".ffn.w2",inner,width)
            for i in x.indices { x[i] += output[i] }
        }
        return x
    }
}
