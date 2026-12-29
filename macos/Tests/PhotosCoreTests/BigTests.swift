import Foundation
import Testing
@testable import PhotosCore

/// Many pictures. The numbers are printed for the design; the limits here are wide, because other work may keep the Mac busy.
@Suite(.serialized) struct BigTests {
    @discardableResult static func time<T>(_ n: String, _ body: () throws -> T) rethrows -> (T, Double) { let a = ProcessInfo.processInfo.systemUptime, r = try body(), t = ProcessInfo.processInfo.systemUptime - a; print("MEASURED \(n): \(String(format: "%.0f", t * 1_000)) ms"); return (r, t) }
    /// Entries as after years of taking pictures; one in fifty is there twice, one in fifty looks like another.
    static func many(_ n: Int) -> (Shelf, [Int64: Marks]) {
        var s = Shelf(), m: [Int64: Marks] = [:], d = Samples.Dice(5)
        s.folders = [Folder(id: 1, root: Root(path: "/pics", volume: "x", inside: "pics", number: 1))]
        s.photos.reserveCapacity(n)
        let start = Wall.seconds(2004, 1, 1)!
        for k in 1...n {
            var p = Photo(id: Int64(k), folder: 1, path: "20\(k % 30)/IMG_\(k).jpg", size: Int64(k), changed: Int64(k), number: Int64(k))
            (p.width, p.height, p.look, p.study, p.camera) = (4_032, 3_024, .done, .done, "Novrin Camera \(k % 9)")
            p.taken = start + Int64(d.next() * 20 * 365 * 86_400)
            withUnsafeBytes(of: k % 50 == 1 && k > 1 ? k - 1 : k) { p.print = Data($0) + Data(count: 24) }
            if k % 50 == 1, k > 1 { p.size = Int64(k - 1) }
            var x = Marks()
            func noise(_ n: Int) -> Data { (0..<n / 8).map { _ in _ = d.next(); return d.s }.withUnsafeBytes { Data($0) } }
            func bits() -> UInt64 { UInt64(d.next() * 4_294_967_296) << 32 | UInt64(d.next() * 4_294_967_296) }
            if k % 50 == 3, let o = m[Int64(k - 1)] { x = o; x.pattern ^= 5 } else { (x.pattern, x.steps) = (bits(), bits()); x.grey = noise(1_024); x.colour = noise(192); x.detail = 40 }
            x.sharpness = d.next()
            m[p.id] = x
            s.photos.append(p)
        }
        return (s, m)
    }
    @Test func aHundredThousand() throws {
        let b = try Bed()
        var (s, m) = Self.time("making") { Self.many(100_000) }.0
        let sorted = Self.time("sorting 100,000") { s.arrange() }.1
        #expect(s.order.count == 100_000 && sorted < 2)
        #expect(Self.time("days") { Shown(s.order, by: .days, in: s) }.1 < 2)
        #expect(try Self.time("filter by camera") { _ = try b.engine.cache.open(); _ = try b.engine.pick(Filter([.camera("Novrin Camera 3")]), from: s.order, in: s) }.1 < 2)
        let (t, took) = Self.time("duplicates among 100,000") { Twins.find(s, marks: m, text: { _ in [] }, preview: { _ in nil }) }
        #expect(took < 60 && t.groups.filter { $0.sort == .exact }.count == 1_999 && t.groups.filter { $0.sort == .similar }.count >= 1_990, "\(t.groups.count)")
        // The library with that many, on the disk
        let lib = Library(b.url.appendingPathComponent("many"))
        try FileManager.default.createDirectory(at: lib.place, withIntermediateDirectories: true)
        try lib.open()
        try Self.time("writing 100,000") { try lib.db.whole { _ = try lib.add(Root(path: "/pics", volume: "x", inside: "pics", number: 1)); for p in s.photos { _ = try lib.add(folder: 1, Found(path: p.path, size: p.size, changed: p.changed, number: p.number), kind: .picture); try lib.save(p) } } }
        let (all, load) = try Self.time("loading 100,000") { try lib.load() }
        #expect(all.photos.count == 100_000 && load < 10)
        try Self.time("safety copy") { try lib.keepCopy() }
        _ = Self.time("one change (copying the list)") { var x = s; x.photos[5].favourite = true; return x.photos.count }
        lib.close()
        // Words
        let c = b.engine.cache
        try Self.time("words of 100,000") { try c.whole { w in for p in s.photos { try w.put(p.id, names: Cache.names(p, tags: [], folder: "pics")) } } }
        #expect(try Self.time("searching") { try c.search("camera 2010 june") }.0?.isEmpty == false)
        _ = Self.time("places") { for n in s.photos.indices { s.photos[n].latitude = 40 + Double(n % 997) / 97; s.photos[n].longitude = 5 + Double(n % 1_009) / 97 }; return Places.groups(s.order, in: s, metres: 25_000).count }
    }
    /// Several thousand real small files through the whole app.
    @Test func thousandsOfFiles() throws {
        let b = try Bed(), n = 3_000
        let base = (0..<40).map { Samples.data(Samples.scene($0, 320, 240), .jpeg, .init(taken: String(format: "20%02d:%02d:12 10:20:30", 10 + $0 % 14, $0 % 12 + 1), make: "Novrin", model: "Invented")) }
        for k in 0..<n { var d = base[k % 40]; d.append(contentsOf: withUnsafeBytes(of: k) { Data($0) }); try b.put("\(k % 60)/\(k).jpg", d) }
        try b.begin(false)
        let a = ProcessInfo.processInfo.systemUptime
        b.folder = try b.engine.add(b.pics).id
        try b.settle(300)
        let t = ProcessInfo.processInfo.systemUptime - a
        print("MEASURED \(n) small files, first look: \(String(format: "%.1f", t)) s; previews \(b.engine.cacheSize >> 10) KB")
        #expect(b.shelf.order.count == n && b.shelf.unread.isEmpty)
        let again = try Self.time("listing them again") { try Walker.list(b.pics.path, b.shelf.folders[0].root) }.0
        #expect(again.files.count == n)
        #expect(b.told.turn.withLock { b.told.shelves } < Int(t * 25) + 20)
    }
}
