import Foundation
import QuartzCore
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let args = CommandLine.arguments.dropFirst()
guard args.count <= 1 else { fatalError("Usage: swift icon.swift [iconset-directory]") }
let catalog = args.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? root.appendingPathComponent("macos/Runner/Assets.xcassets/AppIcon.appiconset")
let source = root.appendingPathComponent("../../docs/brand/firewatch.png")
guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(input, 0, nil),
      image.width == image.height, image.width >= 1024 else {
    fatalError("Expected a square PNG of at least 1024 px at \(source.path)")
}

func png(_ size: Int, inset: CGFloat = 0, opaque: Bool = false) -> Data {
    let bitmap = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                           bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.interpolationQuality = .high
    let bounds = CGRect(x: 0, y: 0, width: size, height: size)
    if opaque {
        bitmap.setFillColor(red: 0.035, green: 0.12, blue: 0.45, alpha: 1)
        bitmap.fill(bounds)
    }
    let padding = (bounds.width * inset).rounded()
    bitmap.draw(image, in: bounds.insetBy(dx: padding, dy: padding))
    return encodePNG(bitmap)
}

func encodePNG(_ bitmap: CGContext) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, bitmap.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

// A regular, opaque tile inside a continuous silhouette prevents a second
// backing plate in the Dock. Coordinates refer to the 1254 px source artwork.
func macIcon(_ size: Int) -> Data {
    let scale = CGFloat(image.width) / 1254
    let artwork = CGRect(x: 51, y: 69, width: 1140, height: 1123)
        .applying(CGAffineTransform(scaleX: scale, y: scale))
    let inset = CGFloat(size) * 100 / 1024
    let width = CGFloat(size) - 2 * inset
    let tile = CALayer()
    tile.frame = CGRect(x: 0, y: 0, width: width, height: width)
    tile.cornerCurve = .continuous
    tile.cornerRadius = width * 0.223
    tile.masksToBounds = true
    tile.backgroundColor = CGColor(red: 0.03, green: 0.15, blue: 0.68, alpha: 1)
    tile.contents = image.cropping(to: artwork)!
    tile.contentsGravity = .resize
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: inset, y: inset)
    tile.render(in: context)
    return encodePNG(context)
}

// ICO permits embedded PNG frames. A zero width/height byte denotes 256 px.
func ico(_ sizes: [Int]) -> Data {
    var header = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
    var payload = Data()
    for size in sizes {
        let frame = png(size)
        let side = UInt8(truncatingIfNeeded: size)
        header.append(contentsOf: [side, side, 0, 0, 1, 0, 32, 0])
        for value in [frame.count, 6 + 16 * sizes.count + payload.count] {
            withUnsafeBytes(of: UInt32(value).littleEndian) { header.append(contentsOf: $0) }
        }
        payload.append(frame)
    }
    return header + payload
}

try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
for size in [16, 32, 64, 128, 256, 512, 1024] {
    try macIcon(size).write(to: catalog.appendingPathComponent("app_icon_\(size).png"))
}
if !args.isEmpty { exit(0) }

func write(_ data: Data, _ path: String) throws {
    try data.write(to: root.appendingPathComponent(path), options: .atomic)
}

try write(ico([16, 24, 32, 48, 64, 128, 256]), "windows/runner/resources/app_icon.ico")

// Embed the badge so GitHub and browsers can display the wordmark in isolation.
func refreshBadge(_ path: String, size: Int = 160) throws {
    let url = root.appendingPathComponent(path)
    let svg = try String(contentsOf: url, encoding: .utf8)
    let prefix = "data:image/png;base64,"
    guard let start = svg.range(of: prefix)?.upperBound,
          let end = svg[start...].firstIndex(of: "\"") else { fatalError("Missing badge in \(path)") }
    let updated = svg.replacingCharacters(in: start..<end, with: png(size).base64EncodedString())
    try updated.write(to: url, atomically: true, encoding: .utf8)
}
try write(png(192), "assets/brand/firewatcher.png")
try write(png(64), "web/favicon.png")
for size in [192, 512] {
    try write(png(size), "web/icons/Icon-\(size).png")
    try write(png(size, inset: 0.08, opaque: true), "web/icons/Icon-maskable-\(size).png")
}
try write(ico([16, 32, 48]), "../web/public/favicon.ico")
try write(png(180, opaque: true), "../web/public/assets/brand/apple-touch-icon.png")
try refreshBadge("../web/public/assets/brand/firewatcher.svg", size: 96)
try refreshBadge("../web/public/assets/brand/firewatcher-lockup.svg")
for variant in ["light", "dark", "mark"] {
    try refreshBadge("../../docs/brand/firewatch-\(variant).svg")
}
