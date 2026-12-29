import CoreGraphics
import CoreImage
import Foundation

/// A part of a picture, from its upper left corner, 0 to 1.
public struct Box01: Codable, Equatable, Hashable, Sendable {
    public var x, y, width, height: Double
    public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
    public static let whole = Box01(0, 0, 1, 1)
    /// Inside the picture, and never too small to see.
    public var tidy: Box01 {
        func good(_ v: Double, _ or: Double) -> Double { v.isFinite ? v : or }
        let w = min(1, max(0.02, good(width, 1))), h = min(1, max(0.02, good(height, 1)))
        return Box01(min(1 - w, max(0, good(x, 0))), min(1 - h, max(0, good(y, 0))), w, h)
    }
}

/// What the user changed. Only numbers; the original stays as it is.
public struct Edit: Codable, Equatable, Hashable, Sendable {
    /// Quarter turns to the right.
    public var turns = 0
    /// Degrees to the right, 15 at most.
    public var angle = 0.0
    /// A part of the turned and straightened picture.
    public var crop = Box01.whole
    /// Each from -1 to 1.
    public var exposure = 0.0, contrast = 0.0, highlights = 0.0, shadows = 0.0, warmth = 0.0, tint = 0.0, saturation = 0.0
    public init() {}
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func n(_ k: CodingKeys) throws -> Double { try c.decodeIfPresent(Double.self, forKey: k) ?? 0 }
        turns = try c.decodeIfPresent(Int.self, forKey: .turns) ?? 0
        crop = try c.decodeIfPresent(Box01.self, forKey: .crop) ?? .whole
        (angle, exposure, contrast, highlights, shadows, warmth, tint, saturation) = (try n(.angle), try n(.exposure), try n(.contrast), try n(.highlights), try n(.shadows), try n(.warmth), try n(.tint), try n(.saturation))
        self = tidy
    }
    public var isNothing: Bool { tidy == Edit() }
    public var tidy: Edit {
        var e = self
        func one(_ v: Double) -> Double { v.isFinite ? min(1, max(-1, v)) : 0 }
        e.turns = ((turns % 4) + 4) % 4
        e.angle = angle.isFinite ? min(15, max(-15, angle)) : 0
        e.crop = crop.tidy
        (e.exposure, e.contrast, e.highlights, e.shadows, e.warmth, e.tint, e.saturation) = (one(exposure), one(contrast), one(highlights), one(shadows), one(warmth), one(tint), one(saturation))
        return e
    }
    /// How large a picture is after turning and cropping. Straightening enlarges instead of cutting the size.
    public func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let e = tidy, (w, h) = e.turns % 2 == 0 ? (width, height) : (height, width)
        return (max(1, Int((Double(w) * e.crop.width).rounded())), max(1, Int((Double(h) * e.crop.height).rounded())))
    }
    public mutating func turn(_ by: Int) {
        turns = ((turns + by) % 4 + 4) % 4
        // The same part stays in view
        for _ in 0..<((by % 4 + 4) % 4) { crop = Box01(1 - crop.y - crop.height, crop.x, crop.height, crop.width) }
    }
}

enum Developer {
    static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh.rawValue])

    /// Draws an edit. The result begins at 0.
    static func apply(_ edit: Edit, to picture: CIImage) -> CIImage {
        let e = edit.tidy
        func home(_ i: CIImage) -> CIImage { i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)) }
        var i = home(picture)
        if e.turns > 0 { i = home(i.oriented([.up, .right, .down, .left][e.turns])) }
        let w = i.extent.width, h = i.extent.height
        if e.angle != 0 {
            let a = e.angle * .pi / 180, s = abs(sin(a)), c = cos(a), k = max(c + h / w * s, c + w / h * s)
            i = i.clampedToExtent().transformed(by: CGAffineTransform(translationX: -w / 2, y: -h / 2).concatenating(CGAffineTransform(rotationAngle: -a)).concatenating(CGAffineTransform(scaleX: k, y: k)).concatenating(CGAffineTransform(translationX: w / 2, y: h / 2))).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        if e.crop != .whole {
            let size = Edit.exact(e.crop, w, h)
            i = home(i.cropped(to: CGRect(x: (e.crop.x * w).rounded(), y: h - (e.crop.y * h).rounded() - size.height, width: size.width, height: size.height).intersection(CGRect(x: 0, y: 0, width: w, height: h))))
        }
        if e.exposure != 0 { i = i.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: e.exposure * 2]) }
        if e.highlights != 0 || e.shadows != 0 {
            // A curve: the filter of macOS for this only darkens highlights
            let lo = 0.25 + e.shadows * 0.15, hi = 0.75 + e.highlights * 0.15
            i = i.applyingFilter("CIToneCurve", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: lo), "inputPoint2": CIVector(x: 0.5, y: 0.5 + (e.shadows + e.highlights) * 0.05), "inputPoint3": CIVector(x: 0.75, y: hi), "inputPoint4": CIVector(x: 1, y: 1)])
        }
        if e.contrast != 0 || e.saturation != 0 { i = i.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 + e.contrast * 0.5, kCIInputSaturationKey: 1 + e.saturation, kCIInputBrightnessKey: 0]) }
        if e.warmth != 0 || e.tint != 0 { i = i.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6_500 + e.warmth * 2_500, y: e.tint * 60), "inputTargetNeutral": CIVector(x: 6_500, y: 0)]) }
        return i
    }
}
extension Edit { static func exact(_ c: Box01, _ w: CGFloat, _ h: CGFloat) -> CGSize { CGSize(width: max(1, (c.width * w).rounded()), height: max(1, (c.height * h).rounded())) } }
