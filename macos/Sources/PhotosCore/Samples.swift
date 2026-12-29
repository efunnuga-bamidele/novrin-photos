import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures drawn by code: for getting the recognition ready, for the tests, and for the app's own demonstration. Never one of the user.
public enum Samples {
    /// The same numbers for the same seed.
    struct Dice { var s: UInt64; init(_ seed: Int) { s = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s % 1_000_000) / 1_000_000 }
        mutating func from(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
    }
    public struct Facts: Sendable {
        public var taken: String?, make: String?, model: String?, lens: String?, latitude: Double?, longitude: Double?, pair: String?, orientation = 1
        /// Things an export has to leave out.
        public var secret: String?
        public init(taken: String? = nil, make: String? = nil, model: String? = nil, lens: String? = nil, latitude: Double? = nil, longitude: Double? = nil, pair: String? = nil, orientation: Int = 1, secret: String? = nil) { (self.taken, self.make, self.model, self.lens, self.latitude, self.longitude, self.pair, self.orientation, self.secret) = (taken, make, model, lens, latitude, longitude, pair, orientation, secret) }
    }

    static let tiny: Data = data(scene(1, 64, 48), .jpeg)
    static let words: Data = data(page("Hello, Grüße, bonjour 2026", 900, 300), .jpeg)

    static func canvas(_ w: Int, _ h: Int) -> CGContext { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)! }
    public static func page(_ text: String, _ w: Int, _ h: Int, size: Double = 56) -> CGImage {
        let c = canvas(w, h)
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (n, l) in text.split(separator: "\n").enumerated() {
            c.textPosition = CGPoint(x: Double(w) * 0.06, y: Double(h) - Double(n + 1) * size * 1.6 - size * 0.4)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: String(l), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil)])), c)
        }
        return c.makeImage()!
    }
    private static func colour(_ h: Double, _ s: Double, _ v: Double, _ a: Double = 1) -> CGColor {
        let x = (h - h.rounded(.down)) * 6, i = Int(x), f = x - Double(i), p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        let (r, g, b) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][min(5, i)]
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
    /// A landscape, the sea, a town at night, flowers or a table, depending on the seed. `shift` moves things a little, as in a second shot.
    public static func scene(_ seed: Int, _ w: Int, _ h: Int, shift: Double = 0) -> CGImage {
        var d = Dice(seed)
        let c = canvas(w, h), W = Double(w), H = Double(h), kind = seed % 5, hue = d.next()
        func sky(_ a: CGColor, _ b: CGColor) { c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [a, b] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: H * 0.25), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
        func ball(_ x: Double, _ y: Double, _ r: Double, _ k: CGColor) { c.setFillColor(k); c.fillEllipse(in: CGRect(x: x * W + shift * W - r * H, y: y * H - r * H, width: 2 * r * H, height: 2 * r * H)) }
        func hills(_ base: Double, _ high: Double, _ k: CGColor) {
            let p = CGMutablePath(), a = d.from(1, 3), b = d.from(3, 8), s = d.from(0, 6), t = d.from(0, 6)
            p.move(to: .zero)
            for n in 0...120 { let x = Double(n) / 120, z = x - shift; p.addLine(to: CGPoint(x: x * W, y: H * (base + high * (sin(z * a * 3 + s) * 0.6 + sin(z * b * 3 + t) * 0.3 + sin(z * 47 + s * 3) * 0.03)))) }
            p.addLine(to: CGPoint(x: W, y: 0)); p.closeSubpath()
            c.setFillColor(k); c.addPath(p); c.fillPath()
        }
        switch kind {
        case 0:
            let warm = d.next() > 0.5
            sky(warm ? colour(0.62 + hue * 0.08, 0.5, 0.75) : colour(0.56, 0.55, 0.9), warm ? colour(0.05 + hue * 0.05, 0.55, 1) : colour(0.55, 0.12, 1))
            ball(d.from(0.2, 0.8), d.from(0.6, 0.85), 0.06, colour(0.12, 0.35, 1))
            for n in 0..<4 { let k = Double(n); hills(0.52 - k * 0.12, 0.13 - k * 0.015, colour((warm ? 0.7 : 0.4) + hue * 0.1 - k * 0.03, 0.3 + k * 0.1, 0.62 - k * 0.14)) }
        case 1:
            sky(colour(0.57, 0.6, 0.85), colour(0.54 + hue * 0.04, 0.2, 1))
            c.setFillColor(colour(0.52 + hue * 0.05, 0.7, 0.62)); c.fill(CGRect(x: 0, y: 0, width: W, height: H * 0.48))
            for n in 0..<60 { c.setFillColor(colour(0.52, 0.25, 0.98, 0.35)); let y = d.next() * 0.46; c.fill(CGRect(x: (d.next() + shift) * W, y: y * H, width: W * (0.02 + 0.1 * (0.5 - y)), height: max(1, H * 0.004 * (1 + Double(n % 3))))) }
            let x = d.from(0.25, 0.7) + shift, p = CGMutablePath()
            p.addLines(between: [CGPoint(x: x * W, y: 0.44 * H), CGPoint(x: x * W, y: 0.78 * H), CGPoint(x: (x + 0.12) * W, y: 0.47 * H)]); p.closeSubpath()
            c.setFillColor(colour(hue, 0.5, 1)); c.addPath(p); c.fillPath()
            c.setFillColor(colour(hue + 0.5, 0.6, 0.45)); c.fill(CGRect(x: (x - 0.07) * W, y: 0.4 * H, width: 0.2 * W, height: 0.04 * H))
            hills(0.08, 0.05, colour(0.12, 0.3, 0.93))
        case 2:
            sky(colour(0.66 + hue * 0.1, 0.8, 0.16), colour(0.75 + hue * 0.15, 0.6, 0.45))
            for _ in 0..<40 { ball(d.next(), d.from(0.6, 1), 0.002 + d.next() * 0.002, colour(0.15, 0.1, 1)) }
            var x = -0.02
            while x < 1 {
                let wide = d.from(0.06, 0.13), high = d.from(0.25, 0.68)
                c.setFillColor(colour(0.68 + hue * 0.1, 0.45, d.from(0.12, 0.24))); c.fill(CGRect(x: (x + shift) * W, y: 0, width: wide * W + 1, height: high * H))
                for r in stride(from: 0.06, to: high - 0.05, by: 0.055) { for q in stride(from: 0.012, to: wide - 0.015, by: 0.022) where d.next() > 0.45 { c.setFillColor(colour(0.11 + d.next() * 0.04, 0.55, 1)); c.fill(CGRect(x: (x + shift + q) * W, y: r * H, width: 0.01 * W, height: 0.025 * H)) } }
                x += wide
            }
        case 3:
            sky(colour(0.3, 0.35, 0.55), colour(0.27, 0.5, 0.35))
            for _ in 0..<14 {
                let x = d.from(0.05, 0.95), y = d.from(0.15, 0.85), r = d.from(0.05, 0.13), k = hue + d.from(-0.06, 0.06)
                c.setStrokeColor(colour(0.32, 0.6, 0.4)); c.setLineWidth(H * 0.012); c.move(to: CGPoint(x: (x + shift) * W, y: y * H)); c.addLine(to: CGPoint(x: (x + shift + 0.03) * W, y: 0)); c.strokePath()
                for n in 0..<8 { let a = Double(n) * .pi / 4 + x; ball(x + cos(a) * r * H / W, y + sin(a) * r, r * 0.55, colour(k, 0.55, 0.98)) }
                ball(x, y, r * 0.5, colour(0.13, 0.75, 1))
            }
        default:
            sky(colour(0.08, 0.25, 0.92), colour(0.07, 0.35, 0.75))
            for n in 0..<12 { c.setFillColor(colour(0.07, 0.45, 0.55 + 0.05 * Double(n % 3))); c.fill(CGRect(x: Double(n) / 12 * W, y: 0, width: W / 12 - 1, height: H * 0.55)) }
            for _ in 0..<5 { let x = d.from(0.12, 0.88), y = d.from(0.15, 0.55), r = d.from(0.09, 0.17); ball(x, y - 0.01, r * 1.08, colour(0.07, 0.6, 0.3, 0.5)); ball(x, y, r, colour(0.1, 0.04, 0.98)); ball(x, y, r * 0.72, colour(hue + d.next() * 0.3, 0.6, 0.85)); ball(x - 0.02, y + 0.03, r * 0.2, colour(0.3, 0.6, 0.7)) }
        }
        return c.makeImage()!
    }
    public static func data(_ i: CGImage, _ type: UTType, _ f: Facts = Facts(), quality: Double = 0.85, frames: Int = 1) -> Data {
        var p: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: f.orientation]
        var exif: [CFString: Any] = [:], tiff: [CFString: Any] = [:]
        if let t = f.taken { exif[kCGImagePropertyExifDateTimeOriginal] = t; exif[kCGImagePropertyExifDateTimeDigitized] = t; tiff[kCGImagePropertyTIFFDateTime] = t }
        if let m = f.make { tiff[kCGImagePropertyTIFFMake] = m }
        if let m = f.model { tiff[kCGImagePropertyTIFFModel] = m; exif[kCGImagePropertyExifFNumber] = 1.8; exif[kCGImagePropertyExifExposureTime] = 1.0 / 120; exif[kCGImagePropertyExifISOSpeedRatings] = [64]; exif[kCGImagePropertyExifFocalLength] = 26 }
        if let l = f.lens { exif[kCGImagePropertyExifLensModel] = l }
        if let s = f.secret { exif[kCGImagePropertyExifBodySerialNumber] = s; exif[kCGImagePropertyExifUserComment] = s; exif[kCGImagePropertyExifCameraOwnerName] = s; tiff[kCGImagePropertyTIFFArtist] = s; p[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCaptionAbstract: s] }
        if !exif.isEmpty { p[kCGImagePropertyExifDictionary] = exif }
        if !tiff.isEmpty { p[kCGImagePropertyTIFFDictionary] = tiff }
        if let a = f.latitude, let o = f.longitude { p[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: abs(a), kCGImagePropertyGPSLatitudeRef: a < 0 ? "S" : "N", kCGImagePropertyGPSLongitude: abs(o), kCGImagePropertyGPSLongitudeRef: o < 0 ? "W" : "E"] as [CFString: Any] }
        if let x = f.pair { p[kCGImagePropertyMakerAppleDictionary] = ["17": x] }
        let out = NSMutableData(), d = CGImageDestinationCreateWithData(out, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames { CGImageDestinationAddImage(d, i, p as CFDictionary) }
        guard CGImageDestinationFinalize(d) else { return Data() }
        return out as Data
    }
    /// A short film of a moving scene.
    public static func video(_ seed: Int, to url: URL, _ w: Int = 320, _ h: Int = 240, seconds: Double = 1, taken: String? = nil, pair: String? = nil) throws {
        let a = try AVAssetWriter(outputURL: url, fileType: .mov)
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let to = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        func item(_ k: AVMetadataIdentifier, _ v: String) -> AVMetadataItem { let m = AVMutableMetadataItem(); m.identifier = k; m.value = v as NSString; m.dataType = kCMMetadataBaseDataType_UTF8 as String; return m }
        a.metadata = (taken.map { [item(.quickTimeMetadataCreationDate, $0)] } ?? []) + (pair.map { [item(.quickTimeMetadataContentIdentifier, $0)] } ?? [])
        a.add(i)
        guard a.startWriting() else { throw a.error ?? Trouble("The film could not be made.") }
        a.startSession(atSourceTime: .zero)
        let all = max(2, Int(seconds * 10))
        for n in 0..<all {
            while !i.isReadyForMoreMediaData { if a.status != .writing { throw a.error ?? Trouble("The film could not be made.") }; usleep(2_000) }
            var b: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32ARGB, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            let c = CGContext(data: CVPixelBufferGetBaseAddress(b!), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
            c.draw(scene(seed, w, h, shift: Double(n) / Double(all) * 0.1), in: CGRect(x: 0, y: 0, width: w, height: h))
            CVPixelBufferUnlockBaseAddress(b!, [])
            to.append(b!, withPresentationTime: CMTime(value: Int64(n), timescale: 10))
        }
        i.markAsFinished()
        a.endSession(atSourceTime: CMTime(value: Int64(all), timescale: 10))
        let done = DispatchSemaphore(value: 0)
        a.finishWriting { done.signal() }
        done.wait()
        guard a.status == .completed else { throw a.error ?? Trouble("The film could not be made.") }
    }
    /// The smallest RAW file: a TIFF with bare sensor dots, red, green and blue in turn.
    static func dng(_ w: Int = 1_024, _ h: Int = 768) -> Data {
        var tags: [(UInt16, UInt16, UInt32, Data)] = []
        func s(_ v: [UInt16]) -> Data { v.reduce(into: Data()) { d, x in withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } } }
        func l(_ v: [UInt32]) -> Data { v.reduce(into: Data()) { d, x in withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } } }
        func short(_ t: UInt16, _ v: UInt16...) { tags.append((t, 3, UInt32(v.count), s(v))) }
        func long(_ t: UInt16, _ v: UInt32) { tags.append((t, 4, 1, l([v]))) }
        func text(_ t: UInt16, _ v: String) { let d = Data(v.utf8) + [0]; tags.append((t, 2, UInt32(d.count), d)) }
        func bytes(_ t: UInt16, _ v: UInt8...) { tags.append((t, 1, UInt32(v.count), Data(v))) }
        func ratios(_ t: UInt16, _ v: [Int32], signed: Bool) { tags.append((t, signed ? 10 : 5, UInt32(v.count), l(v.flatMap { [UInt32(bitPattern: $0), 10_000] }))) }
        long(254, 0); long(256, UInt32(w)); long(257, UInt32(h)); short(258, 16); short(259, 1); short(262, 32_803); text(271, "Novrin"); text(272, "Invented"); long(273, 0); short(274, 1); short(277, 1); long(278, UInt32(h)); long(279, UInt32(w * h * 2)); short(284, 1); text(306, "2024:05:06 07:08:09")
        short(33_421, 2, 2); bytes(33_422, 0, 1, 1, 2); bytes(50_706, 1, 4, 0, 0); bytes(50_707, 1, 1, 0, 0); text(50_708, "Novrin Invented"); bytes(50_710, 0, 1, 2); short(50_711, 1); short(50_714, 0); long(50_717, 65_535); tags.append((50_719, 4, 2, l([0, 0]))); tags.append((50_720, 4, 2, l([UInt32(w), UInt32(h)])))
        ratios(50_721, [6_722, -635, -963, -4_287, 12_460, 2_028, -908, 2_162, 5_668], signed: true); ratios(50_728, [5_000, 10_000, 6_000], signed: false); short(50_778, 21); tags.append((50_829, 4, 4, l([0, 0, UInt32(h), UInt32(w)])))
        var body = Data(), at = 8 + 2 + tags.count * 12 + 4, dir = Data()
        let start = at + tags.reduce(0) { $0 + ($1.3.count > 4 ? ($1.3.count + 1) / 2 * 2 : 0) }
        for (t, k, n, d) in tags {
            dir += s([t, k]) + l([n])
            let v = t == 273 ? l([UInt32(start)]) : d
            if v.count > 4 { dir += l([UInt32(at)]); body += v; if v.count % 2 == 1 { body.append(0) }; at += (v.count + 1) / 2 * 2 } else { dir += v + Data(count: 4 - v.count) }
        }
        let i = scene(0, w, h), c = canvas(w, h)
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = c.data!.assumingMemoryBound(to: UInt8.self), row = c.bytesPerRow
        var dots = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { let v = Double(p[y * row + x * 4 + (y % 2) + (x % 2)]) / 255; dots[y * w + x] = UInt16(v * v * 60_000) } }
        return Data("II".utf8) + s([42]) + l([8]) + s([UInt16(tags.count)]) + dir + l([0]) + body + s(dots)
    }
}
