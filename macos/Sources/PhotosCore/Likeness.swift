import CoreGraphics
import Foundation

/// What two pictures are compared by. Worked out from the upright picture.
public struct Marks: Codable, Equatable, Sendable {
    /// The coarse pattern, and the steps in brightness.
    var pattern: UInt64 = 0, steps: UInt64 = 0
    /// 32 × 32 in grey, 8 × 8 in red, green and blue.
    var grey = Data(), colour = Data()
    /// How much there is to see in the miniature. A white page has nothing to compare.
    var detail = 0.0
    /// How crisp the edges are, measured after bringing the picture to one size.
    public var sharpness = 0.0

    static let greySide = 32, colourSide = 8, least = 6.0
    var isUsable: Bool { grey.count == Self.greySide * Self.greySide && colour.count == Self.colourSide * Self.colourSide * 3 && detail >= Self.least }
}

enum Likeness {
    /// Draws a picture small. Each dot is the average of what it covers.
    static func small(_ i: CGImage, _ w: Int, _ h: Int, grey: Bool) -> [UInt8]? {
        let space = grey ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)! : CGColorSpace(name: CGColorSpace.sRGB)!
        var b = [UInt8](repeating: 0, count: w * h * (grey ? 1 : 4))
        let ok = b.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * (grey ? 1 : 4), space: space, bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.setFillColor(gray: 0.93, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? b : nil
    }
    /// Averages blocks: Core Graphics alone leaves out dots when it makes a picture very small.
    private static func shrink(_ b: [UInt8], _ side: Int, to n: Int, channels: Int, stride: Int) -> [Double] {
        let k = side / n
        var out = [Double](repeating: 0, count: n * n * channels)
        for y in 0..<n { for x in 0..<n { for c in 0..<channels {
            var sum = 0
            for j in 0..<k { for i in 0..<k { sum += Int(b[((y * k + j) * side + x * k + i) * stride + c]) } }
            out[(y * n + x) * channels + c] = Double(sum) / Double(k * k)
        } } }
        return out
    }
    private static let cosines: [[Double]] = (0..<9).map { u in (0..<32).map { cos((2 * Double($0) + 1) * Double(u) * .pi / 64) } }

    static func marks(_ i: CGImage) -> Marks {
        var m = Marks()
        guard let g = small(i, 256, 256, grey: true), let c = small(i, 256, 256, grey: false) else { return m }
        let grey = shrink(g, 256, to: 32, channels: 1, stride: 1)
        m.grey = Data(grey.map { UInt8($0.rounded()) })
        m.colour = Data(shrink(c, 256, to: 8, channels: 3, stride: 4).map { UInt8($0.rounded()) })
        let mean = grey.reduce(0, +) / 1_024
        m.detail = (grey.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 1_024).squareRoot()
        // The 8 × 8 slowest waves without the average, each against the middle one
        var waves: [Double] = []
        for v in 0..<8 { for u in 0..<8 {
            var s = 0.0
            for y in 0..<32 { let cy = cosines[v][y]; for x in 0..<32 { s += grey[y * 32 + x] * cosines[u][x] * cy } }
            waves.append(s)
        } }
        let middle = waves.dropFirst().sorted()[31]
        for (n, w) in waves.enumerated() where n > 0 && w > middle { m.pattern |= 1 << UInt64(n) }
        // 9 × 8, each against its right neighbour
        guard let t = small(i, 288, 256, grey: true) else { return m }
        var tiny = [Double](repeating: 0, count: 72)
        for y in 0..<256 { for x in 0..<288 { tiny[y / 32 * 9 + x / 32] += Double(t[y * 288 + x]) } }
        for y in 0..<8 { for x in 0..<8 where tiny[y * 9 + x] < tiny[y * 9 + x + 1] { m.steps |= 1 << UInt64(y * 8 + x) } }
        m.sharpness = sharpness(i)
        return m
    }
    /// How strongly neighbouring dots differ, against how much the whole picture differs, at one size for all.
    static func sharpness(_ i: CGImage) -> Double {
        let long = Limits.study, k = Double(long) / Double(max(i.width, i.height)), w = max(8, Int(Double(i.width) * k)), h = max(8, Int(Double(i.height) * k))
        guard let g = small(i, w, h, grey: true) else { return 0 }
        var sum = 0.0, square = 0.0, plain = 0.0, plainSquare = 0.0, n = 0.0
        g.withUnsafeBufferPointer { g in
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                let at = y * w + x, v = Double(g[at]), l = 4 * v - Double(g[at - 1]) - Double(g[at + 1]) - Double(g[at - w]) - Double(g[at + w])
                sum += l; square += l * l; plain += v; plainSquare += v * v; n += 1
            } }
        }
        let edges = square / n - (sum / n) * (sum / n), all = plainSquare / n - (plain / n) * (plain / n)
        return edges / (all + 25)
    }

    static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
    static let patternMost = 10, stepsMost = 14, greyLeast = 0.96, colourMost = 16.0, shapeMost = 0.03
    /// Whether two pictures show nearly the same. Everything has to agree; one measure alone is wrong too often.
    static func isAlike(_ a: Marks, _ b: Marks) -> Bool {
        guard distance(a.pattern, b.pattern) <= patternMost, distance(a.steps, b.steps) <= stepsMost, a.isUsable, b.isUsable else { return false }
        return a.grey.withUnsafeBytes { x in b.grey.withUnsafeBytes { y in correlation(x, y) } } >= greyLeast
            && a.colour.withUnsafeBytes { x in b.colour.withUnsafeBytes { y in colours(x, y) } } <= colourMost
    }
    private static func correlation(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Double {
        var sa = 0, sb = 0, aa = 0, bb = 0, ab = 0
        for n in 0..<a.count { let x = Int(a[n]), y = Int(b[n]); sa += x; sb += y; aa += x * x; bb += y * y; ab += x * y }
        let n = Double(a.count), va = Double(aa) - Double(sa) * Double(sa) / n, vb = Double(bb) - Double(sb) * Double(sb) / n
        guard va > 0, vb > 0 else { return 0 }
        return (Double(ab) - Double(sa) * Double(sb) / n) / (va * vb).squareRoot()
    }
    /// How far the colours are apart when the brightness as a whole is left out.
    private static func colours(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Double {
        var total = 0.0, light = 0.0
        for n in 0..<a.count { light += Double(a[n]) - Double(b[n]) }
        light /= Double(a.count)
        for n in 0..<a.count { total += abs(Double(a[n]) - Double(b[n]) - light) }
        return total / Double(a.count)
    }
}
