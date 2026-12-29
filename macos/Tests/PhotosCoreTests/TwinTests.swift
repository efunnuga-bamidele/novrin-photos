import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import PhotosCore

@Suite struct TwinTests {
    private func names(_ g: Twins.Group, _ s: Shelf) -> [String] { g.ids.compactMap { s.photo($0)?.path } }

    @Test func exactCopiesAndWhichToKeep() throws {
        let b = try Bed()
        let d = jpeg(1), e = jpeg(2)
        try b.put("x/IMG_1 copy.jpg", d); try b.put("IMG_1.jpg", d); try b.put("IMG_1 (2).jpg", d)
        try b.put("p.jpg", e); try b.put("q.jpg", e); try b.put("alone.jpg", seed: 4)
        try b.begin()
        try b.engine.note([b.photo("q.jpg").id]) { $0.rating = 2 }
        let t = try b.twins(), s = b.shelf
        #expect(t.groups.count == 2 && t.groups.allSatisfy { $0.sort == .exact })
        let one = try #require(t.groups.first { $0.ids.count == 3 }), two = try #require(t.groups.first { $0.ids.count == 2 })
        #expect(names(one, s)[0] == "IMG_1.jpg" && names(two, s)[0] == "q.jpg" && two.why.contains("notes"))
    }
    @Test func theSamePictureSavedDifferently() throws {
        let b = try Bed()
        for k in 0..<5 {
            let big = Samples.scene(k, 1_600, 1_200)
            try b.put("\(k) large.jpg", Samples.data(big, .jpeg, quality: 0.95))
            let c = Samples.canvas(640, 480); c.interpolationQuality = .high; c.draw(big, in: CGRect(x: 0, y: 0, width: 640, height: 480))
            try b.put("\(k) small.jpg", Samples.data(c.makeImage()!, .jpeg, quality: 0.5))
            try b.put("\(k) other.heic", Samples.data(big, .heic, quality: 0.6))
        }
        try b.begin()
        let t = try b.twins(), s = b.shelf
        #expect(t.groups.count == 5 && t.groups.allSatisfy { $0.sort == .saved && $0.ids.count == 3 }, "\(t.groups.map { names($0, s) })")
        // Never the small one
        #expect(t.groups.allSatisfy { !names($0, s)[0].contains("small") })
    }
    @Test func differentPicturesAreNotAlike() throws {
        let b = try Bed()
        for k in 0..<60 { try b.put("\(k).jpg", seed: k * 5 + k % 5, 480, 360) }
        // Pages: much white, other words
        for (k, w) in ["Invoice 4711\nGarden chairs\n320 euros", "Invoice 4712\nWinter tyres\n480 euros", "Recipe\nFlour, eggs, milk\nBake for one hour", "Timetable\nMonday 8:00 Maths\nTuesday 9:00 Music"].enumerated() { try b.put("page\(k).jpg", Samples.data(Samples.page(w, 1_000, 700, size: 60), .jpeg)) }
        for g in 0..<4 { let c = Samples.canvas(300, 200); c.setFillColor(gray: 1 - Double(g) * 0.01, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 300, height: 200)); try b.put("white\(g).png", Samples.data(c.makeImage()!, .png)) }
        try b.begin()
        let t = try b.twins()
        #expect(t.groups.filter { $0.sort != .similar }.isEmpty, "\(t.groups.map { "\($0.sort) \(names($0, b.shelf))" })")
        #expect(t.groups.count <= 1, "\(t.groups.map { names($0, b.shelf) })")
    }
    @Test func secondShotsAreOnlySimilar() throws {
        let b = try Bed()
        try b.put("a.jpg", Samples.data(Samples.scene(3, 1_200, 900), .jpeg)); try b.put("b.jpg", Samples.data(Samples.scene(3, 1_200, 900, shift: 0.012), .jpeg))
        try b.begin()
        let g = try b.twins().groups
        #expect(g.count == 1 && g[0].sort == .similar, "\(g)")
    }
    /// The same scene out of focus and enlarged must not win.
    @Test func theSharperOneIsKept() throws {
        let b = try Bed()
        let good = Samples.scene(3, 1_200, 900), tiny = Samples.canvas(300, 225), blown = Samples.canvas(2_400, 1_800)
        tiny.interpolationQuality = .high; tiny.draw(good, in: CGRect(x: 0, y: 0, width: 300, height: 225))
        blown.interpolationQuality = .high; blown.draw(tiny.makeImage()!, in: CGRect(x: 0, y: 0, width: 2_400, height: 1_800))
        try b.put("good.jpg", Samples.data(good, .jpeg)); try b.put("blown up.jpg", Samples.data(blown.makeImage()!, .jpeg))
        try b.begin()
        let g = try #require(try b.twins().groups.first)
        #expect(names(g, b.shelf) == ["good.jpg", "blown up.jpg"] && g.why.contains("sharp"), "\(g.why)")
    }
    @Test func rawAndItsJpegBelongTogether() {
        func p(_ id: Int64, _ path: String, _ k: Kind) -> Photo { var x = Photo(id: id, folder: 1, path: path, size: 1, changed: 1, number: 1); x.kind = k; return x }
        #expect(Twins.isOneShot(p(1, "a/DSC1.NEF", .raw), p(2, "a/DSC1.jpg", .picture)))
        #expect(!Twins.isOneShot(p(1, "a/DSC1.jpg", .picture), p(2, "a/DSC1.png", .picture)) && !Twins.isOneShot(p(1, "a/DSC1.NEF", .raw), p(2, "b/DSC1.jpg", .picture)))
    }

    // MARK: The Trash

    /// Three equal files and one that only looks alike.
    private func three() throws -> (Bed, Twins.Group) {
        let b = try Bed(), d = jpeg(1)
        for n in ["a.jpg", "b.jpg", "c.jpg"] { try b.put(n, d) }
        try b.begin()
        return (b, try #require(try b.twins().groups.first))
    }
    @Test func theOthersGoToTheTrashAndComeBack() throws {
        let (b, g) = try three()
        let before = snapshot(b.pics), gone = Set(g.ids.dropFirst())
        try b.engine.tag([g.ids[1]], add: ["Sea"]); let album = try b.engine.makeAlbum("A", [g.ids[2]])
        try b.engine.note([g.ids[1]]) { $0.favourite = true; $0.caption = "Words" }
        let r = try b.engine.trash(gone, of: [g])
        #expect(r.done == 2 && r.files == 2 && r.failed.isEmpty && b.shelf.order == [g.ids[0]])
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.trash.folder).count == 2)
        let k = try #require(b.shelf.photo(g.ids[0]))
        #expect(k.favourite && k.caption == "Words" && b.shelf.tags[k.id] == ["Sea"] && b.shelf.albums[0].members.contains(k.id))
        try b.settle()
        #expect(b.shelf.order == [k.id])
        // Also after a restart
        try b.again()
        let list = try b.engine.batches()
        #expect(list.count == 1 && list[0].count == 2)
        let u = try b.engine.putBack(list[0].id)
        #expect(u.done == 2 && u.failed.isEmpty)
        try b.settle()
        #expect(snapshot(b.pics) == before && Set(b.shelf.order) == Set(g.ids))
        let n = try #require(b.shelf.photo(g.ids[0]))
        #expect(!n.favourite && n.caption.isEmpty && b.shelf.tags[n.id] == nil && b.shelf.albums.first { $0.id == album }?.members == [g.ids[2]])
        #expect(b.shelf.photo(g.ids[1])?.favourite == true && b.shelf.tags[g.ids[1]] == ["Sea"])
        #expect(try b.engine.batches().isEmpty)
    }
    @Test func neverTheLastOne() throws {
        let (b, g) = try three()
        let r = try b.engine.trash(Set(g.ids), of: [g])
        #expect(r.done == 0 && r.failed.count == 3 && b.trash.puts == 0)
        // The kept one was deleted a moment ago, and the app does not know yet
        try FileManager.default.removeItem(at: b.pics.appendingPathComponent(b.shelf.photo(g.ids[0])!.path))
        let q = try b.engine.trash(Set(g.ids.dropFirst()), of: [g])
        #expect(q.done == 0 && b.trash.puts == 0)
    }
    @Test func aChangedFileStays() throws {
        let (b, g) = try three()
        let kept = b.pics.appendingPathComponent(b.shelf.photo(g.ids[0])!.path)
        // Other contents, but the same size and date: only reading tells
        var d = try Data(contentsOf: kept), s = stat()
        lstat(kept.path, &s)
        d[d.count / 2] ^= 1
        let f = open(kept.path, O_WRONLY); d.withUnsafeBytes { _ = write(f, $0.baseAddress!, $0.count) }
        var t = [s.st_mtimespec, s.st_mtimespec]; futimens(f, &t); close(f)
        let r = try b.engine.trash(Set(g.ids.dropFirst()), of: [g])
        #expect(r.done == 0 && b.trash.puts == 0 && r.failed.count == 2)
        // The third one can still vouch for the second
        #expect(try b.engine.trash([g.ids[1]], of: [g]).done == 1)
    }
    @Test func hardLinksAreOneFile() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1)
        link(b.pics.appendingPathComponent("a.jpg").path, b.pics.appendingPathComponent("b.jpg").path)
        try b.begin()
        let g = try #require(try b.twins().groups.first)
        let r = try b.engine.trash([g.ids[1]], of: [g])
        #expect(r.done == 0 && b.trash.puts == 0 && r.failed[0].reason.contains("two names"))
    }
    @Test func theKeptOneGoesTooAndItComesBack() throws {
        let (b, g) = try three()
        let kept = b.pics.appendingPathComponent(b.shelf.photo(g.ids[0])!.path)
        b.trash.before = { _ in try FileManager.default.moveItem(at: kept, to: b.out.appendingPathComponent("away.jpg")) }
        let r = try b.engine.trash(Set(g.ids.dropFirst()), of: [g])
        #expect(r.done == 0 && b.trash.puts == 1 && b.has(b.shelf.photo(g.ids[1])!.path) && b.has(b.shelf.photo(g.ids[2])!.path))
        #expect(try b.engine.batches().isEmpty && b.shelf.photo(g.ids[1])?.state == .there)
    }
    @Test func aFileSwappedAtTheLastMomentComesBack() throws {
        let (b, g) = try three()
        let other = jpeg(9)
        b.trash.before = { p in try FileManager.default.removeItem(atPath: p); try other.write(to: URL(fileURLWithPath: p)) }
        let r = try b.engine.trash([g.ids[1]], of: [g])
        #expect(try r.done == 0 && (Data(contentsOf: b.pics.appendingPathComponent(b.shelf.photo(g.ids[1])!.path))) == other)
    }
    @Test func aDiskWithoutATrashKeepsEverything() throws {
        let (b, g) = try three()
        b.trash.before = { _ in throw Trouble("This disk has no Trash.") }
        let r = try b.engine.trash(Set(g.ids.dropFirst()), of: [g])
        #expect(r.done == 0 && r.failed.count == 2 && b.has("a.jpg") && b.has("b.jpg") && b.has("c.jpg") && b.shelf.order.count == 3)
        #expect(try b.engine.batches().isEmpty)
    }
    @Test func undoOverwritesNothing() throws {
        let (b, g) = try three()
        let path = b.shelf.photo(g.ids[1])!.path, other = jpeg(8)
        let r = try b.engine.trash([g.ids[1]], of: [g])
        try b.put(path, other)
        let u = try b.engine.putBack(r.batch)
        try b.settle()
        #expect(try u.done == 1 && (Data(contentsOf: b.pics.appendingPathComponent(path))) == other)
        #expect(b.shelf.photo(g.ids[1])?.path == Paths.stem(path) + " 2.jpg" && b.shelf.photo(g.ids[1])?.state == .there && b.shelf.order.count == 4)
        // Another file in its place in the Trash is not taken for it
        let q = try b.engine.trash([g.ids[1]], of: [g])
        let bin = try FileManager.default.contentsOfDirectory(atPath: b.trash.folder)
        try other.write(to: URL(fileURLWithPath: b.trash.folder + "/" + bin[0]))
        let v = try b.engine.putBack(q.batch)
        #expect(v.done == 0 && v.failed.count == 1)
        try b.engine.forget(batch: q.batch)
        #expect(try b.engine.batches().isEmpty && b.shelf.photo(g.ids[1]) == nil)
    }
    @Test func theOnlyLiveVideoStays() throws {
        let b = try Bed()
        let id = UUID().uuidString, d = Samples.data(Samples.scene(1, 320, 240), .jpeg, .init(pair: id))
        try b.put("a/IMG.jpg", d); try b.put("b/IMG.jpg", d); try b.put("c/IMG.jpg", d)
        try Samples.video(1, to: b.pics.appendingPathComponent("b/IMG.mov"), pair: id)
        try FileManager.default.copyItem(at: b.pics.appendingPathComponent("b/IMG.mov"), to: b.pics.appendingPathComponent("c/IMG.mov"))
        try b.begin()
        let g = try #require(try b.twins().groups.first), s = b.shelf
        let still = Dictionary(uniqueKeysWithValues: g.ids.map { (s.photo($0)!.path, $0) }), plain = still["a/IMG.jpg"]!, one = still["b/IMG.jpg"]!, two = still["c/IMG.jpg"]!
        #expect(g.ids.last == plain && Engine.files([one, plain], in: s) == 3)
        // Only the one without a video would stay
        #expect(try b.engine.trash([one, two], of: [g]).done == 0 && b.trash.puts == 0)
        let r = try b.engine.trash([two], of: [g])
        #expect(r.done == 1 && r.files == 2 && !b.has("c/IMG.jpg") && !b.has("c/IMG.mov") && b.has("b/IMG.mov"))
        #expect(try b.engine.putBack(r.batch).done == 2 && b.has("c/IMG.mov") && b.has("c/IMG.jpg"))
    }
    /// A picture may be in two groups; one has to stay in each.
    @Test func eachGroupKeepsOne() throws {
        let b = try Bed()
        let big = Samples.scene(3, 1_600, 1_200), d = Samples.data(big, .jpeg, quality: 0.95)
        try b.put("a.jpg", d); try b.put("b.jpg", d); try b.put("c.heic", Samples.data(big, .heic, quality: 0.6))
        try b.begin()
        let g = try b.twins().groups
        #expect(g.map(\.sort) == [.exact, .saved])
        // a and b go, only c would stay: right for the second group, not for the first
        let r = try b.engine.trash(Set(g[0].ids), of: g)
        #expect(r.done == 0 && b.trash.puts == 0)
    }
    @Test func aRealTrashAndBack() throws {
        // One invented file of this test, and it is put back
        let b = try Bed(), u = try b.put("Novrin Photos test \(UUID().uuidString.prefix(8)).jpg", seed: 1)
        let at = try #require(try MacTrash().put(u.path))
        #expect(!FileManager.default.fileExists(atPath: u.path) && at.contains(".Trash"))
        try Landing.rename(at, to: u.path)
        #expect(FileManager.default.fileExists(atPath: u.path) && !FileManager.default.fileExists(atPath: at))
    }
}
