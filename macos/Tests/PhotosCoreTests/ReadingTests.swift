import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotosCore

@Suite struct ReadingTests {
    let host = ReaderHost(program: program, quality: .userInitiated)

    @Test(arguments: [UTType.jpeg, .heic, .png, .tiff, .gif]) func everyKindIsRead(_ t: UTType) throws {
        let l = try host.look(Samples.data(Samples.scene(1, 600, 400), t, .init(taken: "2023:02:03 04:05:06", make: "Novrin", model: "Invented One", latitude: -33.5, longitude: 18.25)))
        #expect(l.width == 600 && l.height == 400 && l.kind == .picture)
        #expect(l.preview.count > 1_000)
        guard t != .gif else { return }
        #expect(l.taken == Wall.seconds(2023, 2, 3, 4, 5, 6))
        #expect(l.camera == "Novrin Invented One")
        if t != .png { #expect(abs((l.latitude ?? 0) + 33.5) < 0.001 && abs((l.longitude ?? 0) - 18.25) < 0.001) }
    }
    @Test func rawIsRead() throws {
        let l = try host.look(Samples.dng())
        #expect(l.kind == .raw && l.width > 200 && l.taken == Wall.seconds(2024, 5, 6, 7, 8, 9))
    }
    @Test func turnedPicturesStandUpright() throws {
        let l = try host.look(Samples.data(Samples.scene(1, 600, 400), .jpeg, .init(orientation: 6)))
        #expect(l.width == 400 && l.height == 600)
        let p = try image(l.preview)
        #expect(p.width < p.height)
    }
    @Test func manyPicturesInOneFile() throws { #expect(try host.look(Samples.data(Samples.scene(1, 60, 40), .gif, frames: 5)).frames == 5) }
    @Test func damagedFilesAreRefusedAndTheHelperStays() throws {
        let good = jpeg(3)
        #expect(throws: Trouble.self) { try host.look(Data("no picture at all".utf8)) }
        #expect(throws: Trouble.self) { try host.look(Data(good.prefix(40))) }
        #expect(throws: Trouble.self) { try host.look(Data(count: 4_096)) }
        // Cut off in the middle: macOS shows what there is, or it is refused; both are fine
        _ = try? host.look(Data(good.prefix(good.count / 2)))
        var d = Samples.Dice(7)
        for _ in 0..<60 { var x = good; for _ in 0..<20 { x[Int(d.next() * Double(x.count - 1))] = UInt8(d.next() * 255) }; do { _ = try host.look(x) } catch is Trouble {} }
        #expect(try host.look(good).width == 400)
        #expect(host.starts <= 2)
    }
    /// Quitting must not wait for a disk that does not answer.
    @Test func stoppingDoesNotWaitForTheDisk() {
        let h = ReaderHost(program: program, quality: .utility), begun = DispatchSemaphore(value: 0), d = jpeg(1)
        Thread { _ = try? h.show(key: "a", side: 100, edit: nil) { begun.signal(); sleep(4); return d } }.start()
        begun.wait()
        let t = Date.now
        h.stop()
        #expect(Date.now.timeIntervalSince(t) < 3)
    }
    @Test func tooManyDotsAreRefusedBeforeUnpacking() throws {
        // 256 million grey dots in a file of a few hundred kB
        let c = CGContext(data: nil, width: 16_000, height: 16_000, bitsPerComponent: 8, bytesPerRow: 16_000, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        let d = Samples.data(c.makeImage()!, .png)
        let f = fault { _ = try host.look(d) }
        #expect(f?.contains("too large") == true, "\(f ?? "-")")
    }
    @Test func videosAndLivePhotos() throws {
        let b = try Bed()
        let u = b.out.appendingPathComponent("a.mov"), id = UUID().uuidString
        try Samples.video(2, to: u, seconds: 1, taken: "2024-03-04T05:06:07+0200", pair: id)
        let l = try host.video(u.path)
        #expect(l.kind == .video && l.width == 320 && l.height == 240 && abs(l.duration - 1) < 0.2)
        #expect(l.taken == Wall.seconds(2024, 3, 4, 5, 6, 7) && l.pair == id && l.preview.count > 500)
        #expect(try host.look(Samples.data(Samples.scene(2, 320, 240), .heic, .init(pair: id))).pair == id)
        #expect(throws: (any Error).self) { try host.video(b.put("b.mov", Data(count: 90_000)).path) }
    }
    /// The helper may read the one video it was started for, and nothing else.
    @Test func theHelperIsLockedIn() throws {
        let b = try Bed()
        let secret = b.out.appendingPathComponent("secret.mov"), door = b.out.appendingPathComponent("door.mov")
        try Samples.video(2, to: secret)
        symlink(secret.path, door.path)
        #expect(throws: (any Error).self) { try host.video(door.path) }
        let rules = ReaderHost.rules(program: program.path, caches: [], mayPrepare: false, file: nil)
        func locked(_ tool: String, _ args: [String]) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            p.arguments = ["-p", rules.replacingOccurrences(of: "(deny process-exec)", with: "(deny process-exec)(allow process-exec (literal \"\(tool)\"))"), tool] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }
        #expect(try locked("/bin/echo", ["a"]) == 0)
        #expect(try locked("/bin/cat", [secret.path]) != 0)
        #expect(try locked("/usr/bin/touch", [b.out.appendingPathComponent("new").path]) != 0)
        #expect(try locked("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", "1"]) != 0)
    }
    @Test func fallsAreEnded() throws {
        #expect(throws: ReaderHost.Fall.crashed) { try ReaderHost(program: URL(fileURLWithPath: "/usr/bin/true"), quality: .utility).look(Data(count: 1 << 20)) }
        var p = ReaderHost.Patience()
        p.look = 0
        #expect(throws: ReaderHost.Fall.slow) { try ReaderHost(program: program, quality: .utility, patience: p).look(jpeg(1, 3_000, 2_000)) }
        p = .init(); p.memory = 1
        #expect(throws: ReaderHost.Fall.memory) { try ReaderHost(program: program, quality: .utility, patience: p).look(Samples.data(Samples.scene(1, 5_000, 4_000), .png)) }
        #expect(throws: NoHelper.self) { try ReaderHost(program: URL(fileURLWithPath: "/nowhere"), quality: .utility).look(jpeg(1)) }
    }
    @Test func largeViewsAreKeptBetweenOrders() throws {
        let d = jpeg(4, 1_600, 1_200)
        var reads = 0
        let a = try host.show(key: "a", side: 800, edit: nil) { reads += 1; return d }
        #expect(a.width == 800 && a.height == 600 && a.image != nil)
        var e = Edit(); e.exposure = 0.5
        let b = try host.show(key: "a", side: 800, edit: e) { reads += 1; return d }
        #expect(reads == 1 && b.dots != a.dots)
        let c = try host.show(key: "b", side: 800, edit: nil) { reads += 1; return jpeg(5, 1_600, 1_200) }
        #expect(reads == 2 && c.dots != a.dots)
        #expect(try host.show(key: "a", side: 5_000, edit: nil) { reads += 1; return d }.width == 1_600)
        #expect(reads == 3)
    }

    // MARK: Edits

    /// Four coloured corners tell which way up a picture is.
    static func corners(_ w: Int = 400, _ h: Int = 200) -> CGImage {
        let c = Samples.canvas(w, h)
        for (x, y, k) in [(0, 1, [1.0, 0, 0]), (1, 1, [0, 1, 0]), (0, 0, [0, 0, 1]), (1, 0, [1, 1, 0])] { c.setFillColor(CGColor(srgbRed: k[0], green: k[1], blue: k[2], alpha: 1)); c.fill(CGRect(x: x * w / 2, y: y * h / 2, width: w / 2, height: h / 2)) }
        return c.makeImage()!
    }
    private func names(_ i: CGImage) -> [String] {
        let d = dots(i)
        return [(d.w / 4, d.h / 4), (d.w * 3 / 4, d.h / 4), (d.w / 4, d.h * 3 / 4), (d.w * 3 / 4, d.h * 3 / 4)].map { let c = d.at($0.0, $0.1); return c[0] > 128 ? c[1] > 128 ? "yellow" : "red" : c[1] > 128 ? "green" : "blue" }
    }
    private func made(_ e: Edit?, _ r: Recipe = Recipe(), _ d: Data? = nil) throws -> CGImage { try image(host.make(d ?? Samples.data(Self.corners(), .png), edit: e, r)) }
    @Test func turningAndCropping() throws {
        #expect(names(try made(nil)) == ["red", "green", "blue", "yellow"])
        var e = Edit(); e.turn(1)
        var i = try made(e)
        #expect(names(i) == ["blue", "red", "yellow", "green"] && i.width == 200 && i.height == 400)
        e = Edit(); e.turn(-1)
        #expect(names(try made(e)) == ["green", "yellow", "red", "blue"])
        e = Edit(); e.crop = Box01(0.5, 0, 0.5, 0.5)
        i = try made(e)
        #expect(names(i) == ["green", "green", "green", "green"] && i.width == 200 && i.height == 100)
        // The same part stays in view when it is turned
        e.turn(1)
        #expect(names(try made(e)) == ["green", "green", "green", "green"])
        #expect(e.size(400, 200) == (100, 200))
        for _ in 0..<3 { e.turn(1) }
        #expect(e.crop == Box01(0.5, 0, 0.5, 0.5) && e.turns == 0)
    }
    @Test func straighteningLeavesNoEmptyCorner() throws {
        let c = Samples.canvas(300, 200)
        c.setFillColor(CGColor(srgbRed: 0, green: 0.5, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        for a in [-15.0, -3, 7, 15] {
            var e = Edit(); e.angle = a
            let d = dots(try made(e, Recipe(), Samples.data(c.makeImage()!, .png)))
            #expect(d.w == 300 && d.h == 200)
            for p in [(0, 0), (299, 0), (0, 199), (299, 199), (150, 100)] { let k = d.at(p.0, p.1); #expect(k[0] < 20 && k[2] > 235, "\(a) \(p) \(k)") }
        }
    }
    @Test func lightAndColourGoTheRightWay() throws {
        func mean(_ e: Edit, _ grey: Double = 0.5) throws -> [Int] { let c = Samples.canvas(40, 40); c.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 40, height: 40)); return dots(try made(e, Recipe(), Samples.data(c.makeImage()!, .png))).at(20, 20) }
        let plain = try mean(Edit())
        func with(_ k: WritableKeyPath<Edit, Double>, _ v: Double) -> Edit { var e = Edit(); e[keyPath: k] = v; return e }
        #expect(try mean(with(\.exposure, 0.5))[1] > plain[1] + 20)
        #expect(try mean(with(\.exposure, -0.5))[1] < plain[1] - 20)
        #expect(try mean(with(\.shadows, 1), 0.2)[1] > mean(Edit(), 0.2)[1] + 5)
        #expect(try mean(with(\.highlights, -1), 0.8)[1] < mean(Edit(), 0.8)[1] - 5)
        let warm = try mean(with(\.warmth, 0.8))
        #expect(warm[0] > warm[2] + 10)
        let magenta = try mean(with(\.tint, 0.8))
        #expect(magenta[1] < magenta[0])
        #expect(with(\.saturation, .nan).isNothing)
    }

    // MARK: Copies

    @Test(arguments: [Recipe.Format.jpeg, .heic, .png, .tiff]) func copiesLeaveOutWhatIsPrivate(_ f: Recipe.Format) throws {
        let d = Samples.data(Samples.scene(1, 800, 600), .jpeg, .init(taken: "2023:02:03 04:05:06", make: "Novrin", model: "Invented One", latitude: 48.1, longitude: 11.5, pair: "PAIR-SECRET", secret: "Secret Name 4711"))
        #expect(d.range(of: Data("Secret Name 4711".utf8)) != nil)
        var r = Recipe(); r.format = f; r.side = 400
        let out = try host.make(d, edit: nil, r), p = try Looker.source(out).2
        #expect(out.range(of: Data("Secret Name".utf8)) == nil && out.range(of: Data("PAIR-SECRET".utf8)) == nil)
        #expect(p[kCGImagePropertyGPSDictionary] == nil && p[kCGImagePropertyPixelWidth] as? Int == 400 && p[kCGImagePropertyPixelHeight] as? Int == 300)
        #expect(try host.look(out).taken == Wall.seconds(2023, 2, 3, 4, 5, 6))
        r.keepsPlace = true; r.keepsCamera = false
        let l = try host.look(host.make(d, edit: nil, r))
        if f != .png { #expect(abs((l.latitude ?? 0) - 48.1) < 0.001) }
        #expect(l.taken == nil && l.camera == nil)
    }

    // MARK: Recognition

    @Test func wordsAndThingsAreFound() throws {
        // The first time macOS gets its recognition ready, which takes a while
        if (try? host.ready()) == nil { try host.prepare() }
        let s = try host.study(Samples.data(Samples.page("Garden party\nSaturday 14 June", 1_200, 600, size: 90), .jpeg))
        #expect(s.text.lowercased().contains("garden party") && s.text.contains("14") && s.faces == 0)
        // One of the pictures that come with macOS: drawings are not enough like the world
        let wall = "/System/Library/Desktop Pictures"
        for n in try FileManager.default.contentsOfDirectory(atPath: wall).sorted() where n.hasSuffix(".heic") {
            let d = try Data(contentsOf: URL(fileURLWithPath: wall + "/" + n))
            if d.count > 200_000, try !host.study(d).things.isEmpty { return }
        }
        Issue.record("Nothing was found in any picture of macOS")
    }
}

@Suite struct SmallTests {
    @Test func theCameraClock() {
        #expect(Wall.parse("2024:06:12 14:03:22") == Wall.parse("2024-06-12T14:03:22+0200"))
        #expect(Wall.parse("0000:00:00 00:00:00") == nil && Wall.parse("2024:13:01 00:00:00") == nil && Wall.parse("") == nil)
        for t in [Wall.seconds(1900, 1, 1)!, Wall.seconds(2024, 2, 29, 23, 59, 59)!, Wall.seconds(1969, 12, 31, 23, 59, 59)!, Wall.seconds(2100, 3, 1)!] {
            let c = Wall.calendar.dateComponents([.year, .month, .day], from: Wall.date(t)), d = Wall.day(t)
            #expect(d == (c.year!, c.month!, c.day!))
            #expect(Wall.parse(Wall.stamp(t)) == t)
        }
    }
    @Test func kindsAndRefusals() {
        #expect(Kind(name: "a.JPG") == .picture && Kind(name: "a.b.CR3") == .raw && Kind(name: "x.mov") == .video && Kind(name: "a.txt") == nil && Kind(name: "jpg") == nil)
        let h = "/Users/somebody"
        for p in ["/", "/Users", "/System/x", h + "/Library/x", h + "/Pictures/Photos Library.photoslibrary", h + "/.hidden", "/Applications/A.app"] { #expect(Rules.refusal(p, home: h) != nil, "\(p)") }
        for p in [h + "/Pictures", "/Volumes/Card/DCIM", h + "/Library/CloudStorage/Box/Pictures", h] { #expect(Rules.refusal(p, home: h) == nil, "\(p)") }
    }
    @Test func placesAreGroupedByNearness() {
        var s = Shelf()
        for (n, p) in [(48.137, 11.575), (48.1375, 11.576), (48.2, 11.575), (0.001, 179.9995), (0.001, -179.9995), (-33.9, 18.4)].enumerated() {
            var x = Photo(id: Int64(n + 1), folder: 1, path: "\(n).jpg", size: 1, changed: 1, number: 1)
            (x.latitude, x.longitude) = p
            s.photos.append(x)
        }
        let near = Places.groups([1, 2, 3, 4, 5, 6], in: s, metres: 1_000), far = Places.groups([1, 2, 3, 4, 5, 6], in: s, metres: 25_000)
        #expect(near.map { Set($0.ids) }.contains([1, 2]) && near.map { Set($0.ids) }.contains([4, 5]) && near.count == 4)
        #expect(far.map { Set($0.ids) }.contains([1, 2, 3]) && far.count == 3)
        #expect(Places.text(-33.9, 18.4) == "33.9000° S, 18.4000° E")
    }
    @Test func editsFromAFileAreTidied() throws {
        let e = try JSONDecoder().decode(Edit.self, from: Data(#"{"turns":-1,"angle":400,"crop":{"x":2,"y":-1,"width":9,"height":0},"exposure":7}"#.utf8))
        #expect(e.turns == 3 && e.angle == 15 && e.crop == Box01(0, 0, 1, 0.02) && e.exposure == 1)
    }
    @Test func copiesByName() {
        for n in ["IMG_1 copy.jpg", "IMG_1 (2).jpg", "IMG_1 2.jpg", "Kopie von a.jpg"] { #expect(Twins.looksLikeCopy(n), "\(n)") }
        for n in ["IMG_1.jpg", "2024-05-06.jpg", "DSC0002.jpg"] { #expect(!Twins.looksLikeCopy(n), "\(n)") }
    }
}
