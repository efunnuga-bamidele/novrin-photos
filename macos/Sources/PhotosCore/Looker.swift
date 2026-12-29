import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Apple's recognition said nothing at all, not even that there is nothing.
struct NotReady: Error {}

/// What the helper finds out about a file at the first look.
public struct Look: Codable, Equatable, Sendable {
    var kind = Kind.picture, type = "", width = 0, height = 0, frames = 1
    var taken: Int64? = nil, camera: String? = nil, lens: String? = nil, exposure: String? = nil
    var latitude: Double? = nil, longitude: Double? = nil, altitude: Double? = nil
    var duration = 0.0
    /// Joins the two parts of a Live Photo.
    var pair: String?
    var preview = Data(), marks = Marks()
}
/// What the recognition finds.
public struct Seen: Codable, Equatable, Sendable {
    public struct Thing: Codable, Equatable, Sendable { public var name: String; public var sure: Double }
    public var things: [Thing] = [], text = "", faces = 0
    public init() {}
}

/// Bare dots, four bytes each: the app never takes apart what a stranger's file had a hand in.
public struct Drawing: Equatable, Sendable {
    public let width: Int, height: Int
    let dots: Data
    /// A strip of width × 4 bytes for each line, in Display P3.
    static let space = CGColorSpace(name: CGColorSpace.displayP3)!
    init(width: Int, height: Int, dots: Data) { (self.width, self.height, self.dots) = (width, height, dots) }
    init?(wire: Data) {
        guard wire.count > 8 else { return nil }
        func number(_ at: Int) -> Int { wire.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
        let w = number(0), h = number(4)
        guard w > 0, h > 0, w <= Limits.view, h <= Limits.view, w * h <= Limits.view + 100_000, wire.count == 8 + w * h * 4 else { return nil }
        self.init(width: w, height: h, dots: wire.dropFirst(8))
    }
    var head: Data { var d = Data(); for n in [width, height] { for k in [24, 16, 8, 0] { d.append(UInt8(n >> k & 255)) } }; return d }
    public var image: CGImage? {
        CGDataProvider(data: dots as CFData).flatMap { CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
}

/// How a copy is to be written.
public struct Recipe: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case original, jpeg, heic, png, tiff
        public var ending: String { switch self { case .original: ""; case .jpeg: "jpg"; case .heic: "heic"; case .png: "png"; case .tiff: "tif" } }
        var type: UTType { switch self { case .original, .jpeg: .jpeg; case .heic: .heic; case .png: .png; case .tiff: .tiff } }
    }
    public var format = Format.jpeg
    /// The longest side, or 0 for as large as it is.
    public var side = 0
    public var quality = 0.85
    public var keepsCamera = true, keepsPlace = false
    public init() {}
}

/// Works inside the helper: takes files of strangers apart.
enum Looker {
    // MARK: Opening

    static func source(_ d: Data) throws -> (CGImageSource, Int, [CFString: Any]) {
        guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(s) > 0 else { throw Trouble(Reason.damaged) }
        let first = CGImageSourceGetPrimaryImageIndex(s), n = first < CGImageSourceGetCount(s) ? first : 0
        guard let p = CGImageSourceCopyPropertiesAtIndex(s, n, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { throw Trouble(Reason.damaged) }
        guard w <= Limits.side, h <= Limits.side, w * h <= Limits.dots else { throw Trouble("The picture is too large: \(w) × \(h) dots.") }
        return (s, n, p)
    }
    static func isRaw(_ s: CGImageSource) -> Bool { (CGImageSourceGetType(s) as String?).flatMap { UTType($0) }?.conforms(to: .rawImage) == true }
    /// Upright, and not larger than `side`.
    static func small(_ s: CGImageSource, _ n: Int, _ p: [CFString: Any], side: Int) throws -> CGImage {
        let long = max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0), want = max(1, min(side, long))
        func make(always: Bool) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(s, n, [(always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent): true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: want, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        // Cameras put a finished picture into a RAW file; developing it anew takes seconds
        if isRaw(s), let i = make(always: false), max(i.width, i.height) >= want * 9 / 10 { return i }
        guard let i = make(always: true) else { throw Trouble(Reason.damaged) }
        return i
    }
    static func jpeg(_ i: CGImage, side: Int, quality: Double = 0.62) throws -> Data {
        let k = min(1, Double(side) / Double(max(i.width, i.height))), w = max(1, Int((Double(i.width) * k).rounded())), h = max(1, Int((Double(i.height) * k).rounded()))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Trouble(Reason.damaged) }
        c.interpolationQuality = .high
        c.setFillColor(gray: 0.93, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        let out = NSMutableData()
        guard let small = c.makeImage(), let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw Trouble(Reason.damaged) }
        CGImageDestinationAddImage(d, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw Trouble(Reason.damaged) }
        return out as Data
    }
    /// Text from a file, short and without signs that change how a line is read.
    static func clean(_ s: Any?) -> String? {
        guard let s = s as? String else { return nil }
        let t = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) }).prefix(80)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
    static func camera(_ make: String?, _ model: String?) -> String? {
        guard let model else { return make }
        guard let make, let first = make.split(separator: " ").first, !model.lowercased().hasPrefix(first.lowercased()) else { return model }
        return "\(make) \(model)"
    }

    // MARK: The first look

    static func look(_ d: Data) throws -> Look {
        let (s, n, p) = try source(d)
        var l = Look()
        l.kind = isRaw(s) ? .raw : .picture
        l.type = CGImageSourceGetType(s) as String? ?? ""
        l.frames = min(100_000, CGImageSourceGetCount(s))
        let image = try small(s, n, p, side: Limits.study)
        let turned = (5...8).contains(p[kCGImagePropertyOrientation] as? Int ?? 1), w = p[kCGImagePropertyPixelWidth] as! Int, h = p[kCGImagePropertyPixelHeight] as! Int
        (l.width, l.height) = turned ? (h, w) : (w, h)
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], png = p[kCGImagePropertyPNGDictionary] as? [CFString: Any] ?? [:]
        for t in [exif[kCGImagePropertyExifDateTimeOriginal], exif[kCGImagePropertyExifDateTimeDigitized], png[kCGImagePropertyPNGCreationTime], tiff[kCGImagePropertyTIFFDateTime]] { if l.taken == nil, let t = t as? String { l.taken = good(Wall.parse(t)) } }
        l.camera = camera(clean(tiff[kCGImagePropertyTIFFMake]), clean(tiff[kCGImagePropertyTIFFModel]))
        l.lens = clean(exif[kCGImagePropertyExifLensModel])
        l.exposure = exposure(exif)
        if let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any], let a = g[kCGImagePropertyGPSLatitude] as? Double, let o = g[kCGImagePropertyGPSLongitude] as? Double {
            place(&l, (g[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -a : a, (g[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -o : o)
            if let h = g[kCGImagePropertyGPSAltitude] as? Double, h.isFinite, abs(h) < 20_000 { l.altitude = (g[kCGImagePropertyGPSAltitudeRef] as? Int) == 1 ? -h : h }
        }
        if let m = p[kCGImagePropertyMakerAppleDictionary] as? [String: Any] { l.pair = clean(m["17"]) }
        l.preview = try jpeg(image, side: Limits.preview)
        l.marks = Likeness.marks(image)
        return l
    }
    private static func place(_ l: inout Look, _ a: Double, _ o: Double) {
        // 0, 0 is in the sea; it means that the camera did not know
        guard a.isFinite, o.isFinite, abs(a) <= 90, abs(o) <= 180, a != 0 || o != 0 else { return }
        (l.latitude, l.longitude) = (a, o)
    }
    /// A clock that was never set, or a day that is still to come, is no date.
    private static func good(_ t: Int64?) -> Int64? { t.flatMap { $0 < Wall.local(Int64(Date.now.timeIntervalSince1970)) + 2 * 86_400 ? $0 : nil } }
    private static func exposure(_ e: [CFString: Any]) -> String? {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        func real(_ k: CFString, _ r: ClosedRange<Double>) -> Double? { (e[k] as? Double).flatMap { $0.isFinite && r.contains($0) ? $0 : nil } }
        var out: [String] = []
        if let t = real(kCGImagePropertyExifExposureTime, 0.000_001...100_000) { out.append(t >= 0.4 ? "\(n(t)) s" : "1/\(Int((1 / t).rounded())) s") }
        if let f = real(kCGImagePropertyExifFNumber, 0.1...1_000) { out.append("f/\(n(f))") }
        if let i = (e[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first, (1...10_000_000).contains(i) { out.append("ISO \(i)") }
        if let f = real(kCGImagePropertyExifFocalLength, 0.1...10_000) { out.append("\(n(f)) mm") }
        return out.isEmpty ? nil : out.joined(separator: " · ")
    }

    /// Waits for what AVFoundation only gives later. Only in the helper, which does one thing at a time.
    private static func wait<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var r: Result<T, any Error>?
        Task.detached { do { r = .success(try await body()) } catch { r = .failure(error) }; done.signal() }
        done.wait()
        return try r!.get()
    }
    static func video(_ path: String) throws -> Look {
        let a = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        struct Facts: @unchecked Sendable { var l = Look(); var image: CGImage? }
        let f: Facts = try wait {
            var f = Facts()
            guard let t = try await a.loadTracks(withMediaType: .video).first else { throw Trouble("There is no picture in this video, or macOS cannot read its kind.") }
            let (size, turn) = try await t.load(.naturalSize, .preferredTransform), r = CGRect(origin: .zero, size: size).applying(turn)
            guard r.width.isFinite, r.height.isFinite, abs(r.width) >= 1, abs(r.height) >= 1, abs(r.width) <= 65_000, abs(r.height) <= 65_000 else { throw Trouble(Reason.damaged) }
            (f.l.width, f.l.height) = (Int(abs(r.width)), Int(abs(r.height)))
            let d = try await a.load(.duration).seconds
            f.l.duration = d.isFinite && d > 0 && d < 1e7 ? d : 0
            let all = ((try? await a.load(.metadata)) ?? []) + ((try? await a.load(.commonMetadata)) ?? [])
            func text(_ i: AVMetadataIdentifier) async -> String? { for m in all where m.identifier == i { if let s = try? await m.load(.stringValue) { return s } }; return nil }
            if let s = await text(.quickTimeMetadataCreationDate) { f.l.taken = good(Wall.parse(s)) }
            // The other date in videos is the time in Greenwich
            if f.l.taken == nil, let m = try? await a.load(.creationDate), let x = try? await m.load(.dateValue) { f.l.taken = Wall.parse(Wall.stamp(Wall.local(Int64(x.timeIntervalSince1970)))).flatMap { $0 > 0 ? good($0) : nil } }
            f.l.camera = camera(clean(await text(.quickTimeMetadataMake)), clean(await text(.quickTimeMetadataModel)))
            f.l.pair = clean(await text(.quickTimeMetadataContentIdentifier))
            if let s = await text(.quickTimeMetadataLocationISO6709) { let n = numbers(s); if n.count >= 2 { place(&f.l, n[0], n[1]) } }
            let g = AVAssetImageGenerator(asset: a)
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: Limits.study, height: Limits.study)
            g.requestedTimeToleranceBefore = .positiveInfinity; g.requestedTimeToleranceAfter = .positiveInfinity
            // Many videos begin black
            f.image = try? await g.image(at: CMTime(seconds: min(1, f.l.duration / 3), preferredTimescale: 600)).image
            if f.image == nil { f.image = try? await g.image(at: .zero).image }
            return f
        }
        guard let i = f.image else { throw Trouble("macOS cannot read this kind of video.") }
        var l = f.l
        l.kind = .video
        l.type = "video"
        l.preview = try jpeg(i, side: Limits.preview)
        l.marks = Likeness.marks(i)
        return l
    }
    /// `+52.5200+013.4050+034.000/`
    static func numbers(_ s: String) -> [Double] {
        var out: [String] = []
        for c in s { if c == "+" || c == "-" { out.append(String(c)) } else if c == "/" { break } else if !out.isEmpty { out[out.count - 1].append(c) } }
        return out.compactMap { Double($0) }
    }

    // MARK: Recognition

    static func study(_ d: Data, isSample: Bool = false) throws -> Seen {
        let (s, n, p) = try source(d), i = try small(s, n, p, side: Limits.reading)
        var out = Seen()
        guard i.width >= 32, i.height >= 32 else { return out }
        let h = VNImageRequestHandler(cgImage: i), things = VNClassifyImageRequest(), faces = VNDetectFaceRectanglesRequest(), lines = VNDetectTextRectanglesRequest()
        do { try h.perform([things, faces, lines]) } catch { throw NotReady() }
        guard let found = things.results, !found.isEmpty else { throw NotReady() }
        out.things = found.filter { $0.confidence >= 0.1 && $0.hasMinimumRecall(0.01, forPrecision: 0.9) }.sorted { $0.confidence > $1.confidence }.prefix(12).map { Seen.Thing(name: $0.identifier.replacingOccurrences(of: "_", with: " "), sure: Double($0.confidence)) }
        out.faces = min(999, (faces.results ?? []).filter { $0.confidence >= 0.5 }.count)
        // Reading letters takes ten times as long as everything else, so only where there seem to be some
        if isSample || lines.results?.isEmpty == false {
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            r.automaticallyDetectsLanguage = true
            do { try h.perform([r]) } catch { throw NotReady() }
            out.text = String((r.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.4 }.map(\.string).joined(separator: "\n").prefix(20_000))
        }
        return out
    }

    // MARK: Large views and copies

    /// The picture kept from the last order, so that moving a slider does not read it again.
    private struct Kept { var key: String, side: Int, image: CIImage, isWide: Bool }
    nonisolated(unsafe) private static var kept: Kept?
    static func holds(_ key: String, _ side: Int) -> Bool { kept.map { $0.key == key && $0.side >= side } ?? false }

    private static func open(_ d: Data, key: String, side: Int) throws -> Kept {
        if let k = kept, k.key == key, k.side >= side { return k }
        let (s, n, p) = try source(d), long = max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let i: CGImage
        if side < long || !isRaw(s) { i = try small(s, n, p, side: side) } else {
            guard let whole = CGImageSourceCreateThumbnailAtIndex(s, n, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: long] as CFDictionary) else { throw Trouble(Reason.damaged) }
            i = whole
        }
        let k = Kept(key: key, side: side >= long ? .max : side, image: CIImage(cgImage: i), isWide: i.colorSpace?.isWideGamutRGB == true)
        kept = k
        return k
    }
    static func show(_ d: Data, key: String, side: Int, edit: Edit?) throws -> Drawing {
        // A crop shows a part only, so more is read than is shown
        let part = edit.map { max(0.05, max($0.tidy.crop.width, $0.tidy.crop.height)) } ?? 1, k = try open(d, key: key, side: Int(min(Double(Limits.side), Double(side) / part)))
        var i = edit.map { Developer.apply($0, to: k.image) } ?? k.image
        let long = max(i.extent.width, i.extent.height), scale = min(1, Double(side) / long, (Double(Limits.view) / (i.extent.width * i.extent.height)).squareRoot())
        if scale < 0.999 { i = i.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1]) }
        let w = max(1, Int(i.extent.width.rounded(.down))), h = max(1, Int(i.extent.height.rounded(.down)))
        var dots = Data(count: w * h * 4)
        dots.withUnsafeMutableBytes { Developer.context.render(i, toBitmap: $0.baseAddress!, rowBytes: w * 4, bounds: CGRect(x: i.extent.minX, y: i.extent.minY, width: CGFloat(w), height: CGFloat(h)), format: .RGBA8, colorSpace: Drawing.space) }
        return Drawing(width: w, height: h, dots: dots)
    }
    /// A finished file for an export.
    static func make(_ d: Data, edit: Edit?, _ r: Recipe) throws -> Data {
        let k = try open(d, key: UUID().uuidString, side: Limits.side)
        defer { kept = nil }
        var i = edit.map { Developer.apply($0, to: k.image) } ?? k.image
        let long = max(i.extent.width, i.extent.height)
        if r.side > 0, Double(r.side) < long { i = i.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(r.side) / long, kCIInputAspectRatioKey: 1]) }
        // The scaling can leave a part of a dot over
        let box = CGRect(x: i.extent.minX.rounded(.up), y: i.extent.minY.rounded(.up), width: max(1, (i.extent.width + 0.01).rounded(.down)), height: max(1, (i.extent.height + 0.01).rounded(.down)))
        let space = CGColorSpace(name: k.isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        // A JPEG has no clear parts; without this they turn black
        if r.format == .jpeg { i = i.composited(over: CIImage(color: .white).cropped(to: i.extent)) }
        guard let image = Developer.context.createCGImage(i, from: box, format: .RGBA8, colorSpace: space) else { throw Trouble("There is not enough memory for this picture.") }
        let out = NSMutableData()
        guard let w = CGImageDestinationCreateWithData(out, r.format.type.identifier as CFString, 1, nil) else { throw Trouble("macOS cannot write this kind of file.") }
        var p = try details(d, camera: r.keepsCamera, place: r.keepsPlace)
        p[kCGImageDestinationLossyCompressionQuality] = min(1, max(0.1, r.quality.isFinite ? r.quality : 0.85))
        p[kCGImagePropertyOrientation] = 1
        CGImageDestinationAddImage(w, image, p as CFDictionary)
        guard CGImageDestinationFinalize(w) else { throw Trouble("The copy could not be written.") }
        return out as Data
    }
    /// Only known fields, and only what was asked for. Never serial numbers, names, comments or the maker's own notes.
    static func details(_ d: Data, camera: Bool, place: Bool) throws -> [CFString: Any] {
        let p = try source(d).2
        func pick(_ from: CFString, _ keys: [CFString]) -> [CFString: Any]? { (p[from] as? [CFString: Any]).map { $0.filter { keys.contains($0.key) } }.flatMap { $0.isEmpty ? nil : $0 } }
        var r: [CFString: Any] = [:]
        if camera {
            r[kCGImagePropertyTIFFDictionary] = pick(kCGImagePropertyTIFFDictionary, [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime])
            r[kCGImagePropertyExifDictionary] = pick(kCGImagePropertyExifDictionary, [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyExifFocalLength, kCGImagePropertyExifFocalLenIn35mmFilm, kCGImagePropertyExifLensModel])
        }
        if place { r[kCGImagePropertyGPSDictionary] = pick(kCGImagePropertyGPSDictionary, [kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef, kCGImagePropertyGPSAltitude, kCGImagePropertyGPSAltitudeRef]) }
        return r
    }
}
extension Wall {
    /// `2024:06:12 14:03:22`
    static func stamp(_ s: Int64) -> String { let d = day(s), t = ((s % 86_400) + 86_400) % 86_400; return String(format: "%04d:%02d:%02d %02d:%02d:%02d", d.year, d.month, d.day, t / 3_600, t / 60 % 60, t % 60) }
}
