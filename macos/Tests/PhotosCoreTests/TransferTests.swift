import Foundation
import Testing
@testable import PhotosCore

@Suite struct TransferTests {
    private func card(_ b: Bed) throws -> URL {
        let c = b.url.appendingPathComponent("card", isDirectory: true)
        try b.put("DCIM/100/IMG_1.jpg", seed: 1, day: 5, in: c); try b.put("DCIM/100/IMG_2.jpg", seed: 2, day: 6, in: c); try b.put("DCIM/101/IMG_1.jpg", seed: 3, day: 5, in: c); try b.put("DCIM/101/twin.jpg", jpeg(1, day: 5), in: c)
        try b.put("DCIM/INDEX.BDM", Data("x".utf8), in: c); try b.put("DCIM/bad.jpg", Data("broken".utf8), in: c); try b.put("DCIM/empty.jpg", Data(), in: c)
        try Samples.video(4, to: c.appendingPathComponent("DCIM/clip.mov"), taken: "2024-06-07T10:00:00+0200")
        return c
    }
    private func run(_ b: Bed, _ c: URL, _ d: DayFolders = .days, stop: @escaping @Sendable () -> Bool = { false }) throws -> Transfer { let t = try b.engine.importAll(from: c, into: b.folder, by: d, isCancelled: stop) { _ in }; try b.settle(); return t }

    @Test func aCardIsCopiedByDayAndChecked() throws {
        let b = try Bed(), c = try card(b)
        try b.put("old/have.jpg", jpeg(2, day: 6))
        try b.begin()
        let before = snapshot(c), t = try run(b, c)
        #expect(t.copied == 4 && t.already == 2 && t.failed.map(\.name) == ["DCIM/empty.jpg"] && t.others == 1 && !t.isComplete, "\(t)")
        #expect(b.has("2024/2024-06-05/IMG_1.jpg") && b.has("2024/2024-06-05/IMG_1 2.jpg") && b.has("2024/2024-06-07/clip.mov"))
        #expect(snapshot(c) == before)
        #expect(try Data(contentsOf: b.pics.appendingPathComponent("2024/2024-06-07/clip.mov")) == Data(contentsOf: c.appendingPathComponent("DCIM/clip.mov")))
        let a = try FileManager.default.attributesOfItem(atPath: c.appendingPathComponent("DCIM/clip.mov").path)[.modificationDate] as? Date, z = try FileManager.default.attributesOfItem(atPath: b.pics.appendingPathComponent("2024/2024-06-07/clip.mov").path)[.modificationDate] as? Date
        #expect(a == z)
        #expect(!snapshot(b.pics).keys.contains { $0.contains(Landing.suffix) })
        // A second time nothing is copied; the broken one is there by its contents
        let again = try run(b, c)
        #expect(again.copied == 0 && again.already == 6, "\(again)")
        // What was deleted since is copied again: that it was there once is not enough
        try FileManager.default.removeItem(at: b.pics.appendingPathComponent("2024/2024-06-07/clip.mov"))
        #expect(try run(b, c).copied == 1)
    }
    /// What is left out has to be said, or somebody erases the disk.
    @Test func whatIsLeftOutIsSaid() throws {
        let b = try Bed(), c = b.url.appendingPathComponent("disk")
        try b.begin()
        try b.put("a.jpg", seed: 1, in: c)
        try b.put(".Trashes/x.jpg", seed: 3, in: c); try b.put("._a.jpg", Data("x".utf8), in: c)
        #expect(try b.engine.importAll(from: c, into: b.folder, by: .none, isCancelled: { false }, progress: { _ in }).isComplete)
        try b.put("Old.photoslibrary/originals/b.jpg", seed: 2, in: c); try b.put(".secret/c.jpg", seed: 4, in: c); try b.put(".d.jpg", seed: 5, in: c)
        let t = try b.engine.importAll(from: c, into: b.folder, by: .none, isCancelled: { false }, progress: { _ in })
        #expect(!t.isComplete && Set(t.skipped) == ["Old.photoslibrary", ".secret", ".d.jpg"], "\(t.skipped)")
    }
    @Test func aChangedFileInTheLibraryDoesNotCount() throws {
        let b = try Bed(), c = b.url.appendingPathComponent("card", isDirectory: true), d = jpeg(2, day: 6)
        try b.put("a.jpg", d, in: c)
        let have = try b.put("have.jpg", d)
        try b.begin()
        // Damaged on the disk, with the same size and date
        var s = stat(), x = d
        lstat(have.path, &s); x[x.count / 2] ^= 1
        let f = open(have.path, O_WRONLY); x.withUnsafeBytes { _ = write(f, $0.baseAddress!, $0.count) }
        var t = [s.st_mtimespec, s.st_mtimespec]; futimens(f, &t); close(f)
        #expect(try run(b, c, .none).copied == 1 && Data(contentsOf: b.pics.appendingPathComponent("a.jpg")) == d)
    }
    @Test func sourcesInsideTheLibraryAreRefused() throws {
        let b = try Bed()
        try b.put("sub/a.jpg", seed: 1)
        try b.begin()
        for u in [b.pics, b.pics.appendingPathComponent("sub"), b.url] { #expect(throws: Trouble.self) { try b.engine.importAll(from: u, into: b.folder, by: .days, isCancelled: { false }) { _ in } } }
    }
    @Test func stoppingLeavesNothingHalf() throws {
        let b = try Bed(), c = try card(b)
        try b.begin()
        let n = Flag()
        let t = try b.engine.importAll(from: c, into: b.folder, by: .none, isCancelled: { n.isSet }) { if $0.done == 2 { n.set() } }
        #expect(t.wasStopped && !t.isComplete && t.copied + t.already + t.failed.count == 2)
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: b.pics.path)).contains { $0.hasPrefix(".") })
    }
    @Test func aFullDiskIsSaidAndNothingHalfStays() throws {
        let b = try Bed(), image = b.url.appendingPathComponent("s.dmg").path, at = b.url.appendingPathComponent("small")
        func hdiutil(_ a: String...) throws { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = a; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit() }
        // Such as cards and sticks have, which cannot rename without a chance of overwriting
        try hdiutil("create", "-size", "6m", "-fs", "ExFAT", "-volname", "Small test", image)
        try hdiutil("attach", image, "-mountpoint", at.path, "-nobrowse", "-noautoopen")
        defer { try? hdiutil("detach", at.path, "-force") }
        try b.begin(false)
        b.folder = try b.engine.add(at).id
        try b.settle()
        let c = b.url.appendingPathComponent("card", isDirectory: true)
        try b.put("1.jpg", seed: 1, in: c); try b.put("1x/1.jpg", seed: 2, in: c)
        try b.put("2.jpg", jpeg(3) + Data((0..<8_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }), in: c)
        let t = try run(b, c, .none)
        #expect(t.copied == 2 && t.failed.count == 1 && t.failed[0].reason.contains("full"), "\(t)")
        #expect(b.shelf.order.count == 2 && Set(b.shelf.photos.map(\.path)) == ["1.jpg", "1 2.jpg"])
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: at.path)).contains { $0.hasPrefix(Landing.prefix) })
        b.engine.stop()
    }
    @Test func oldHalfFilesAreSweptAndNothingElse() throws {
        let b = try Bed()
        let old = Landing.prefix + UUID().uuidString + Landing.suffix, new = Landing.prefix + UUID().uuidString + Landing.suffix, mine = Landing.prefix + "my notes" + Landing.suffix
        for n in [old, new, mine] { try b.put(n, Data("x".utf8)) }
        // The time of the last change to a file cannot be set back, so only the young one's rule can be tried here
        Landing.sweep(b.pics.path)
        #expect(b.has(old) && b.has(new) && b.has(mine))
    }
    @Test func copiesGoOutAndOverwriteNothing() throws {
        let b = try Bed(), id = UUID().uuidString
        try b.put("a.jpg", Samples.data(Samples.scene(1, 800, 600), .jpeg, .init(taken: "2024:06:01 10:00:00", latitude: 48, longitude: 11, pair: id, secret: "Secret Name")))
        try Samples.video(1, to: b.pics.appendingPathComponent("a.mov"), pair: id)
        try b.put("a.png", Samples.data(Samples.scene(2, 300, 200), .png))
        try b.begin()
        let before = snapshot(b.pics), a = try b.photo("a.jpg").id, p = try b.photo("a.png").id
        try b.put("a.jpg", Data("mine".utf8), in: b.out)
        var r = Recipe(); r.side = 200
        var t = try b.engine.export([a, p], to: b.out, r)
        #expect(t.copied == 2 && t.isComplete)
        #expect(try Data(contentsOf: b.out.appendingPathComponent("a.jpg")) == Data("mine".utf8))
        let d = try Data(contentsOf: b.out.appendingPathComponent("a 2.jpg"))
        #expect(try image(d).width == 200 && d.range(of: Data("Secret Name".utf8)) == nil && FileManager.default.fileExists(atPath: b.out.appendingPathComponent("a 3.jpg").path))
        r.format = .original
        t = try b.engine.export([a], to: b.out, r)
        #expect(try t.copied == 1 && Data(contentsOf: b.out.appendingPathComponent("a 4.jpg")) == Data(contentsOf: b.pics.appendingPathComponent("a.jpg")) && FileManager.default.fileExists(atPath: b.out.appendingPathComponent("a.mov").path))
        #expect(snapshot(b.pics) == before)
    }
}
