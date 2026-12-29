import CoreGraphics
import Foundation
import Testing
@testable import NovrinPhotos
@testable import PhotosCore

struct GridTests {
    /// Three parts of 1, 7 and 5 pictures, four in a row.
    private var plan: GridPlan {
        var s = Shelf()
        s.photos = (0..<13).map { n in var p = Photo(id: Int64(n + 1), folder: 1, path: "\(n).jpg", size: 1, changed: 1, number: 0); p.width = 4; p.height = 3; p.taken = Wall.start(2026, 5, n < 1 ? 3 : n < 8 ? 2 : 1); return p }
        return GridPlan(Shown(s.photos.map(\.id), by: .days, in: s).stretches, width: 412, wish: 100)
    }
    @Test func eachPictureHasItsPlace() {
        let p = plan
        #expect(p.columns == 4 && p.side == 100 && p.parts.map(\.range) == [0..<1, 1..<8, 8..<13])
        for n in 0..<13 { let f = p.frame(n)!; #expect(p.index(at: CGPoint(x: f.midX, y: f.midY)) == n) }
        #expect(p.frame(13) == nil && p.index(at: CGPoint(x: 5, y: 5)) == nil)
        // None over another
        for a in 0..<13 { for b in 0..<a { #expect(!p.frame(a)!.intersects(p.frame(b)!)) } }
    }
    @Test func whatIsSeenIsAllThatIsLaidOut() {
        let p = plan
        for y in stride(from: 0.0, to: p.height, by: 17) {
            let v = p.visible(y, y + 130), ids = Set(v.ids.joined())
            for n in 0..<13 where p.frame(n)!.maxY > y && p.frame(n)!.minY < y + 130 { #expect(ids.contains(n)) }
        }
        #expect(p.visible(-500, -400).ids.isEmpty && p.visible(p.height + 10, p.height + 90).ids.isEmpty)
    }
    @Test func upAndDownCrossTheHeadings() {
        let p = plan
        #expect(p.beside(0, rows: -1) == nil && p.beside(0, rows: 1) == 1 && p.beside(4, rows: 1) == 7 && p.beside(7, rows: 1) == 10 && p.beside(10, rows: -1) == 7 && p.beside(12, rows: 1) == nil)
    }
    @Test func nothingAndVeryNarrow() {
        let e = GridPlan([], width: 0, wish: 170)
        #expect(e.height == 0 && e.columns == 1 && e.visible(0, 900).ids.isEmpty && e.frame(0) == nil && e.index(at: .zero) == nil)
    }
}
@MainActor struct CropTests {
    @Test func theOtherCornerStays() {
        let s = Box01(0.2, 0.2, 0.5, 0.5)
        for (left, top) in [(true, true), (true, false), (false, true), (false, false)] {
            for r in [nil, 1.0, 1.7, 0.4] as [Double?] {
                for (x, y) in [(0.1, 0.05), (-3, -3), (3, 3), (0.9, -0.9)] {
                    let c = CropFrame.pull(s, left, top, x, y, r)
                    #expect(c.x >= -1e-9 && c.y >= -1e-9 && c.x + c.width <= 1 + 1e-9 && c.y + c.height <= 1 + 1e-9 && c.width > 0 && c.height > 0)
                    #expect(abs((left ? c.x + c.width : c.x) - (left ? 0.7 : 0.2)) < 1e-9 && abs((top ? c.y + c.height : c.y) - (top ? 0.7 : 0.2)) < 1e-9)
                    if let r { #expect(abs(c.width / c.height - r) < 1e-6) }
                }
            }
        }
    }
}

@MainActor @Suite struct QuitTests {
    @Test func aCaptionInTheMakingIsKept() async throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photos-quit-\(UUID().uuidString)"), pics = u.appendingPathComponent("pics")
        defer { try? FileManager.default.removeItem(at: u) }
        try FileManager.default.createDirectory(at: pics, withIntermediateDirectories: true)
        try Data("not a picture".utf8).write(to: pics.appendingPathComponent("a.jpg"))
        func engine() throws -> Engine { let e = Engine(place: u.appendingPathComponent("app"), program: URL(fileURLWithPath: "/usr/bin/false"), power: { (false, false, false) }); #expect(try e.claim()); return e }
        let m = PhotosModel(engine: try engine())
        m.start()
        m.add([pics])
        let end = Date.now + 20
        while Date.now < end, m.shelf.photos.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let id = try #require(m.shelf.photos.first?.id)
        m.draft = (id, "Half a sentence")
        m.flush()
        m.engine.stop()
        let n = PhotosModel(engine: try engine())
        n.start()
        while Date.now < end, n.shelf.photos.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(n.shelf.photo(id)?.caption == "Half a sentence")
        n.engine.stop()
    }
}
