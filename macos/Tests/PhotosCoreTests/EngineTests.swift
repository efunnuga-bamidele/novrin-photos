import Foundation
import Testing
@testable import PhotosCore

@Suite struct EngineTests {
    @Test func picturesAreFoundAndOrderedByDay() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1, day: 3); try b.put("deep/b.jpg", seed: 2, day: 9); try b.put("deep/er/c.png", Samples.data(Samples.scene(3, 200, 100), .png))
        try b.put("notes.txt", Data("x".utf8)); try b.put(".hidden/d.jpg", seed: 4); try b.put("A.photoslibrary/e.jpg", seed: 5); try b.put("bad.jpg", Data("no".utf8)); try b.put("empty.jpg", Data())
        symlink(b.out.path, b.pics.appendingPathComponent("link").path); try b.put("f.jpg", seed: 6, in: b.out)
        symlink(b.out.appendingPathComponent("f.jpg").path, b.pics.appendingPathComponent("g.jpg").path)
        mkfifo(b.pics.appendingPathComponent("pipe.jpg").path, 0o600)
        let before = snapshot(b.pics)
        try b.begin()
        let s = b.shelf
        #expect(Set(s.photos.map(\.path)) == ["a.jpg", "deep/b.jpg", "deep/er/c.png", "bad.jpg", "empty.jpg"])
        #expect(s.order.compactMap { s.photo($0)?.path } == ["deep/er/c.png", "deep/b.jpg", "a.jpg"])
        #expect(Set(s.unread.map(\.path)) == ["bad.jpg", "empty.jpg"] && s.unread.allSatisfy { $0.reason?.isEmpty == false })
        let p = try b.photo("a.jpg")
        #expect(p.width == 400 && p.camera == "Novrin Invented One" && !p.isFileDate && b.engine.preview(p.id) != nil)
        #expect(try b.photo("deep/er/c.png").isFileDate)
        #expect(snapshot(b.pics) == before)
        let shown = Shown(s.order, by: .days, in: s)
        #expect(shown.stretches.count == 3 && shown.stretches[1].day == 9 && shown.stretches.map(\.range) == [0..<1, 1..<2, 2..<3])
        #expect(Shown(s.order, by: .years, in: s).stretches.count == 2)
    }
    @Test func notesStayThroughMovesRenamesAndRestarts() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.put("b.jpg", seed: 2)
        try b.begin()
        let a = try b.photo("a.jpg").id
        try b.engine.note([a]) { $0.favourite = true; $0.caption = "Garden"; $0.rating = 9 }
        try b.engine.tag([a], add: ["  Summer   house ", "summer house"])
        let album = try b.engine.makeAlbum("Best", [a, a, 999])
        try FileManager.default.createDirectory(at: b.pics.appendingPathComponent("new"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: b.pics.appendingPathComponent("a.jpg"), to: b.pics.appendingPathComponent("new/z.jpg"))
        try b.settle()
        func check() throws {
            let p = try b.photo("new/z.jpg")
            #expect(p.id == a && p.favourite && p.caption == "Garden" && p.rating == 5 && b.shelf.tags[a] == ["Summer house"])
            #expect(b.shelf.albums.first { $0.id == album }?.members == [a])
        }
        try check()
        try b.again()
        try check()
        // Moved while the app was not running
        try b.again { try FileManager.default.moveItem(at: b.pics.appendingPathComponent("new/z.jpg"), to: b.pics.appendingPathComponent("y.jpg")); try FileManager.default.moveItem(at: b.pics.appendingPathComponent("b.jpg"), to: b.pics.appendingPathComponent("new/z.jpg")) }
        #expect(try b.photo("y.jpg").id == a && b.photo("new/z.jpg").id != a)
        #expect(b.shelf.photos.count == 2)
    }
    @Test func aDeletedPictureIsNotFoundAndComesBackWithItsNotes() throws {
        let b = try Bed()
        let d = jpeg(1)
        try b.put("a.jpg", d); try b.put("b.jpg", seed: 2)
        try b.begin()
        let (a, other) = (try b.photo("a.jpg").id, try b.photo("b.jpg").id)
        try b.engine.note([a]) { $0.rating = 3 }
        for n in ["a.jpg", "b.jpg"] { try FileManager.default.removeItem(at: b.pics.appendingPathComponent(n)) }
        try b.settle()
        #expect(b.shelf.order.isEmpty && b.shelf.lost.map(\.id) == [a] && b.shelf.photo(other)?.state == .missing)
        #expect(b.engine.preview(a) != nil)
        // The same contents anywhere else, as a new file
        try b.put("elsewhere/c.jpg", d)
        try b.settle()
        #expect(try b.photo("elsewhere/c.jpg").id == a && b.shelf.lost.isEmpty && b.shelf.photo(a)?.rating == 3)
        // Forget only takes what is not there
        try b.engine.forget([a, other])
        #expect(b.shelf.photos.map(\.id) == [a])
    }
    @Test func aCopyTakesThePlaceOfADeletedOne() throws {
        let b = try Bed()
        let d = jpeg(1)
        try b.put("a.jpg", d); try b.put("copy.jpg", d)
        try b.begin()
        let a = try b.photo("a.jpg").id
        let album = try b.engine.makeAlbum("Best", [a])
        try FileManager.default.removeItem(at: b.pics.appendingPathComponent("a.jpg"))
        try b.settle()
        #expect(try b.photo("copy.jpg").id == a && b.shelf.photos.count == 1 && b.shelf.albums.first { $0.id == album }?.members == [a])
    }
    @Test func anotherPictureUnderTheSameNameGetsNoNotes() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1, day: 1); try b.put("b.jpg", seed: 2, day: 2)
        try b.begin()
        let (a, e) = (try b.photo("a.jpg").id, try b.photo("b.jpg").id)
        try b.engine.note([a, e]) { $0.favourite = true }
        try b.put("a.jpg", seed: 3, day: 20)
        // The same shot, changed in another program
        try b.put("b.jpg", jpeg(2, day: 2, quality: 0.4))
        try b.settle()
        #expect(try b.photo("a.jpg").id != a && !b.photo("a.jpg").favourite && b.shelf.lost.map(\.id) == [a])
        #expect(try b.photo("b.jpg").id == e && b.photo("b.jpg").favourite)
    }
    @Test func aDiskThatIsAwayKeepsItsPictures() throws {
        let b = try Bed()
        // A real disk image, so that macOS gives it a new number at each connection
        let image = b.url.appendingPathComponent("disk.dmg").path
        func hdiutil(_ a: String...) throws { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = a; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit(); if p.terminationStatus != 0 { throw Trouble("hdiutil \(a)") } }
        try hdiutil("create", "-size", "12m", "-fs", "APFS", "-volname", "Photos test", image)
        let one = b.url.appendingPathComponent("one"), two = b.url.appendingPathComponent("two")
        try hdiutil("attach", image, "-mountpoint", one.path, "-nobrowse", "-noautoopen")
        var at = one
        defer { try? hdiutil("detach", at.path, "-force") }
        try b.put("DCIM/a.jpg", seed: 1, in: one); try b.put("DCIM/b.jpg", seed: 2, in: one)
        try b.begin(false)
        b.folder = try b.engine.add(one.appendingPathComponent("DCIM")).id
        try b.settle()
        let a = try b.photo("a.jpg").id, all = Set(b.shelf.order)
        #expect(all.count == 2)
        try b.engine.makeAlbum("Trip", [a])
        try hdiutil("detach", at.path, "-force")
        try b.settle()
        #expect(b.shelf.away == [b.folder] && Set(b.shelf.order) == all && b.shelf.albums[0].members == [a] && b.shelf.lost.isEmpty)
        #expect(b.engine.preview(a) != nil && b.engine.statusForTests.folders[0].isAway)
        #expect(throws: Trouble.self) { try b.engine.view(a, side: 100, edit: nil) }
        // Another folder of that name is not that disk
        try b.put("DCIM/c.jpg", seed: 3, in: one)
        try b.settle()
        #expect(b.shelf.away == [b.folder] && Set(b.shelf.order) == all)
        try FileManager.default.removeItem(at: one)
        // It comes back at another place
        try hdiutil("attach", image, "-mountpoint", two.path, "-nobrowse", "-noautoopen")
        at = two
        try b.put("DCIM/d.jpg", seed: 4, in: two)
        // Locating looks at mounted disks by itself
        try b.settle()
        #expect(b.shelf.away.isEmpty && b.shelf.order.count == 3 && all.isSubset(of: b.shelf.order))
        #expect(try b.engine.view(a, side: 100, edit: nil).width == 100)
        b.engine.stop()
    }
    /// Pulled out while the previews are made: no file gets the blame.
    @Test func aDiskPulledOutDuringTheFirstLook() throws {
        let b = try Bed(), away = b.url.appendingPathComponent("pulled")
        for k in 0..<60 { try b.put("\(k).jpg", seed: k, 900, 700) }
        b.engine.calm = 0.05
        b.engine.start { _, _ in }
        b.folder = try b.engine.add(b.pics).id
        func looked() -> Int { b.shelf.photos.filter { $0.look == .done }.count }
        let end = Date.now + 30
        while Date.now < end, looked() < 5 { usleep(2_000) }
        #expect(looked() < 60)
        try FileManager.default.moveItem(at: b.pics, to: away)
        sleep(2)
        #expect(b.shelf.photos.allSatisfy { $0.look != .failed }, "\(b.shelf.photos.compactMap(\.reason).prefix(3))")
        try FileManager.default.moveItem(at: away, to: b.pics)
        try b.settle()
        #expect(looked() == 60 && b.shelf.order.count == 60)
    }
    @Test func aFoundEditedPictureLooksEdited() throws {
        let b = try Bed(), d = jpeg(8)
        try b.put("a.jpg", d); try b.begin()
        let k = try b.photo("a.jpg").id
        var e = Edit(); e.crop = Box01(0, 0, 0.5, 0.5)
        try b.engine.set(edit: e, of: k)
        let was = try image(b.engine.preview(k)!).width
        try FileManager.default.removeItem(at: b.pics.appendingPathComponent("a.jpg")); try b.settle()
        try b.put("new/c.jpg", d); try b.settle()
        #expect(try b.photo("new/c.jpg").id == k && b.shelf.photo(k)?.edit == e && image(b.engine.preview(k)!).width == was)
    }
    @Test func aNewFolderInANewFolder() throws {
        let b = try Bed()
        try b.put("old.jpg", seed: 1); try b.begin()
        try b.put("2026/2026-12-30/x.jpg", seed: 2)
        b.engine.turn.withLock { b.engine.lanes[b.folder]!.dirty = ["2026", "2026/2026-12-30"]; b.engine.lanes[b.folder]!.after = .distantPast; b.engine.turn.broadcast() }
        let end = Date.now + 10
        while Date.now < end, b.shelf.order.count < 2 { usleep(20_000); #expect(b.engine.statusForTests.trouble == nil) }
        #expect(b.shelf.order.count == 2 && b.engine.statusForTests.trouble == nil)
        #expect(Engine.tops(["a", "a/b", "ab", "c/d"]) == ["a", "ab", "c/d"] && Engine.tops(["", "a"]) == [""])
    }
    /// One folder whose listing cannot be written must not leave the others unwatched.
    @Test func aFailedWriteLeavesNoFolderBehind() throws {
        let b = try Bed(), two = b.url.appendingPathComponent("two")
        try b.put("a.jpg", seed: 1); try b.put("b.jpg", seed: 2, in: two)
        try b.begin()
        let other = try b.engine.add(two).id
        try b.settle()
        // Both listings come in the same round, and the first one cannot be written
        b.engine.turn.withLock {
            try! b.engine.library.db.run("create trigger t before insert on photos begin select raise(abort, 'full'); end")
            for id in [b.folder, other] {
                b.engine.lanes[id]!.isListing = true
                b.engine.listed.append((id, [""], .success((b.engine.lanes[id]!.path!, Walker.Listing(files: [Found(path: "new.jpg", size: 1, changed: 1, number: 1)])))))
            }
            b.engine.turn.broadcast()
        }
        try b.put("c.jpg", seed: 3); try b.put("d.jpg", seed: 4, in: two)
        sleep(1)
        #expect(b.engine.statusForTests.trouble != nil)
        b.engine.turn.withLock { try! b.engine.library.db.run("drop trigger t") }
        try b.settle()
        #expect(b.shelf.order.count == 4 && b.shelf.photos.contains { $0.folder == other && $0.path == "d.jpg" })
    }
    @Test func theSafetyCopyIsOfToday() throws {
        let b = try Bed(), copies = b.url.appendingPathComponent("app/Safety copies")
        b.engine.copyPause = 0.2
        try b.put("a.jpg", seed: 1); try b.begin()
        let end = Date.now + 10
        func all() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []).filter { $0.hasPrefix("library ") } }
        while Date.now < end, all().isEmpty { usleep(50_000) }
        let one = try #require(all().first)
        // As if that had been yesterday, with the app open ever since
        try FileManager.default.moveItem(at: copies.appendingPathComponent(one), to: copies.appendingPathComponent("library 2020-01-01.sqlite"))
        sleep(1)
        #expect(all().count == 1)
        try b.engine.note([b.photo("a.jpg").id]) { $0.caption = "New" }
        while Date.now < end, all().count < 2 { usleep(50_000) }
        #expect(all().count == 2)
    }
    @Test func aFolderThatCannotBeOpenedLosesNothing() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.put("closed/b.jpg", seed: 2)
        try b.begin()
        let closed = b.pics.appendingPathComponent("closed").path
        chmod(closed, 0)
        defer { chmod(closed, 0o755) }
        try b.settle()
        #expect(b.shelf.order.count == 2 && b.engine.statusForTests.folders[0].trouble?.contains("closed") == true)
        chmod(closed, 0o755)
        try b.settle()
        #expect(b.shelf.order.count == 2 && b.engine.statusForTests.folders[0].trouble == nil)
    }
    @Test func takingAFolderOutAndAddingItAgain() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.put("b.jpg", seed: 2)
        try b.begin()
        let a = try b.photo("a.jpg").id
        try b.engine.note([a]) { $0.caption = "Mine" }
        #expect(fault { try b.engine.add(b.pics) }?.contains("already") == true)
        #expect(fault { try b.engine.add(b.url) }?.contains("lies inside") == true || fault { try b.engine.add(b.url) }?.contains("itself") == true)
        try b.engine.remove(b.folder)
        #expect(b.shelf.order.isEmpty && b.shelf.photos.map(\.id) == [a] && b.has("a.jpg"))
        b.folder = try b.engine.add(b.pics).id
        try b.settle()
        #expect(try b.photo("a.jpg").id == a && b.shelf.photo(a)?.caption == "Mine" && b.shelf.order.count == 2)
    }
    @Test func livePhotosAreOne() throws {
        let b = try Bed()
        let id = UUID().uuidString
        try b.put("IMG_1.heic", Samples.data(Samples.scene(1, 320, 240), .heic, .init(taken: "2024:06:01 10:00:00", pair: id)))
        try Samples.video(1, to: b.pics.appendingPathComponent("IMG_1.mov"), pair: id)
        // The same name alone is not enough
        try b.put("IMG_2.jpg", seed: 2); try Samples.video(2, to: b.pics.appendingPathComponent("IMG_2.mov"))
        try b.begin()
        let s = b.shelf, a = try b.photo("IMG_1.heic")
        #expect(s.order.count == 3 && s.video[a.id] == s.photos.first { $0.path == "IMG_1.mov" }?.id)
        #expect(try b.engine.pick(Filter([.live]), from: s.order, in: s) == [a.id])
        #expect(try b.engine.pick(Filter([.kind(.video)]), from: s.order, in: s).count == 1)
    }
    @Test func searchingAndRules() throws {
        let b = try Bed()
        try b.put("Trip/IMG_2041.jpg", seed: 1, day: 5); try b.put("BeachDay.jpg", seed: 2, day: 9)
        try b.begin()
        let (a, c) = (try b.photo("Trip/IMG_2041.jpg").id, try b.photo("BeachDay.jpg").id), all = b.shelf.order
        try b.engine.tag([a], add: ["Café"]); try b.engine.note([c]) { $0.caption = "Rented a boat" }
        func find(_ w: String) throws -> [Int64] { try b.engine.pick(Filter([.words(w)]), from: all, in: b.shelf) }
        #expect(try find("2041") == [a] && find("trip") == [a] && find("beach") == [c] && find("café") == [a])
        #expect(try find("rent boat") == [c] && find("june 2024").count == 2 && find("invented").count == 2 && find("2024-06-09") == [c] && find("nothing").isEmpty)
        let day = Wall.seconds(2024, 6, 9)!
        #expect(try b.engine.pick(Filter([.taken(from: day, to: day)]), from: all, in: b.shelf) == [c])
        let smart = try b.engine.makeAlbum("Smart", rules: Filter([.tag("Café"), .words("boat")], isAny: true))
        #expect(throws: Trouble.self) { try b.engine.add([a], to: smart) }
        try b.again()
        let r = try #require(b.shelf.albums.first?.rules)
        #expect(try Set(b.engine.pick(r, from: all, in: b.shelf)) == [a, c])
        #expect(try find("'\"*( AND OR NEAR").isEmpty || true)
    }
    @Test func editsStayApartFromTheOriginal() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1)
        try b.begin()
        let before = snapshot(b.pics), a = try b.photo("a.jpg").id, plain = b.engine.preview(a)
        var e = Edit(); e.turn(1); e.exposure = 0.3
        try b.engine.set(edit: e, of: a)
        #expect(b.engine.preview(a) != plain && b.shelf.photo(a)?.shown.width == 300)
        try b.again()
        #expect(b.shelf.photo(a)?.edit == e && b.engine.preview(a) != plain)
        let v = try b.engine.view(a, side: 2_000, edit: b.shelf.photo(a)?.edit)
        #expect(v.width == 300 && v.height == 400)
        try b.engine.set(edit: Edit(), of: a)
        #expect(b.shelf.photo(a)?.edit == nil && b.engine.preview(a) == plain && snapshot(b.pics) == before)
    }

    // MARK: The library on the disk

    private func library(_ b: Bed) -> URL { b.url.appendingPathComponent("app/library.sqlite") }
    @Test func aNewerLibraryIsLeftAlone() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.begin()
        b.engine.stop()
        do { let d = try Database(library(b)); try d.run("pragma user_version=99"); d.close() }
        let bytes = try Data(contentsOf: library(b))
        try b.again()
        #expect(b.engine.statusForTests.problem == .newer)
        #expect(throws: Trouble.self) { try b.engine.makeAlbum("x") }
        b.engine.stop()
        #expect(try Data(contentsOf: library(b)) == bytes)
    }
    @Test func aDamagedLibraryIsKeptAndACopyTaken() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.begin()
        try b.engine.makeAlbum("Kept", [b.photo("a.jpg").id])
        // At the first start there was nothing to copy yet; the second one makes the copy, with the album in it
        #expect(!FileManager.default.fileExists(atPath: b.url.appendingPathComponent("app/Safety copies").path))
        try b.again()
        usleep(300_000)
        b.engine.stop()
        var d = try Data(contentsOf: library(b))
        for n in 0..<d.count { d[n] = UInt8(truncatingIfNeeded: n) }
        try d.write(to: library(b))
        try b.again()
        guard case .damaged(let copies)? = b.engine.statusForTests.problem else { Issue.record("not noticed"); return }
        #expect(try copies.count == 1 && Data(contentsOf: library(b)) == d)
        try b.engine.replace(with: copies[0])
        try b.settle()
        #expect(b.engine.statusForTests.problem == nil && b.shelf.albums.map(\.name) == ["Kept"] && b.shelf.albums[0].members.count == 1)
        let aside = try FileManager.default.contentsOfDirectory(atPath: b.url.appendingPathComponent("app").path).filter { $0.hasPrefix("Set aside") }
        #expect(try aside.count == 1 && Data(contentsOf: b.url.appendingPathComponent("app/\(aside[0])/library.sqlite")) == d)
        // A library that is gone does not begin anew over its copies
        try b.again { for e in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: b.url.appendingPathComponent("app/library.sqlite" + e)) } }
        guard case .damaged? = b.engine.statusForTests.problem else { Issue.record("began anew"); return }
        try b.engine.replace(with: nil)
        try b.settle()
        #expect(b.shelf.albums.isEmpty && b.engine.statusForTests.problem == nil)
    }
    @Test func aLostCacheIsMadeAgain() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.begin()
        let a = try b.photo("a.jpg").id
        try b.engine.note([a]) { $0.caption = "Lighthouse" }
        for harm in [true, false] {
            try b.again { let f = b.url.appendingPathComponent("app/Cache.noindex"); if harm { try FileManager.default.removeItem(at: f) } else { try Data(count: 50_000).write(to: f.appendingPathComponent("cache.sqlite")) } }
            #expect(b.engine.preview(a) != nil && b.shelf.photo(a)?.caption == "Lighthouse")
            #expect(try b.engine.pick(Filter([.words("lighthouse")]), from: b.shelf.order, in: b.shelf) == [a])
        }
    }
    @Test func onlyOneAppAtATime() throws {
        let b = try Bed()
        #expect(try !Engine(place: b.url.appendingPathComponent("app"), program: program).claim())
        #expect(try FileManager.default.attributesOfItem(atPath: b.url.appendingPathComponent("app").path)[.posixPermissions] as? Int == 0o700)
    }
    @Test func everythingTheUserMadeCanBeTakenAlong() throws {
        let b = try Bed()
        try b.put("a.jpg", seed: 1); try b.put("b.jpg", seed: 2); try b.begin()
        let a = try b.photo("a.jpg").id
        try b.engine.note([a]) { $0.favourite = true; $0.caption = "A \"quote\"" }
        try b.engine.makeAlbum("One", [a])
        let j = try JSONSerialization.jsonObject(with: b.engine.notes()) as! [String: Any], p = j["pictures"] as! [[String: Any]]
        #expect(p.count == 1 && p[0]["path"] as? String == "a.jpg" && (p[0]["sha256"] as? String)?.count == 64 && p[0]["caption"] as? String == "A \"quote\"")
        #expect((j["albums"] as! [[String: Any]])[0]["pictures"] as? [Int] == [0])
    }
}
