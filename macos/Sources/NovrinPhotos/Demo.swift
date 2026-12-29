#if DEBUG
import AppKit
import NovrinKit
import PhotosCore

/// `NOVRIN_DEMO=1`, a picture or the self-test: invented pictures in a folder of their own. Nothing real is read.
@MainActor enum Demo {
    private static let e = ProcessInfo.processInfo.environment
    private static let base: URL? = {
        if let own = SelfTest.folder { return own }
        guard e["NOVRIN_DEMO"] != nil || e["NOVRIN_SNAPSHOT"] != nil else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent("novrin-photos-demo-\(getpid())", isDirectory: true)
    }()
    static let folder: AppFolder? = base.map { AppFolder(url: $0.appendingPathComponent("data", isDirectory: true)) }
    static var pictures: URL { base!.appendingPathComponent("Pictures", isDirectory: true) }
    static var card: URL { base!.appendingPathComponent("Card", isDirectory: true) }
    /// Only ever the folder made above.
    static func cleanUp() { if SelfTest.folder == nil, let b = base, b.lastPathComponent.hasPrefix("novrin-photos-demo-") { try? FileManager.default.removeItem(at: b) } }
    /// Where a test's Trash is, so that the real one stays out of it.
    static var trash: (any TrashCan)? { base.map { let b = $0.appendingPathComponent("Trash", isDirectory: true); try? FileManager.default.createDirectory(at: b, withIntermediateDirectories: true); return Bin(folder: b) } }
    struct Bin: TrashCan { let folder: URL; func holds(_ p: String) -> Bool { p.contains("/Trash/") }; func put(_ path: String) throws -> String? { let to = folder.appendingPathComponent("\(UUID().uuidString.prefix(6)) \((path as NSString).lastPathComponent)").path; try FileManager.default.moveItem(atPath: path, toPath: to); return to } }
    nonisolated static func write(_ u: URL, _ d: Data) {
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! d.write(to: u)
    }
    nonisolated static let towns: [(Double, Double)] = [(47.55, 10.75), (43.70, 7.27), (52.52, 13.40), (-33.92, 18.42), (64.14, -21.94)]
    static func makeFiles(_ count: Int = 90) {
        let all = pictures, c = card
        // As many at a time as the Mac has room for
        DispatchQueue.concurrentPerform(iterations: count) { n in
            let g = n / 7, month = 12 - (g * 5) % 12, year = 2025 - g / 4, day = 3 + g * 7 % 24, tall = n % 6 == 4, t = towns[n / 8 % 5]
            let i = Samples.scene(n, tall ? 900 : 1_200, tall ? 1_200 : 900)
            let d = Samples.data(i, n % 4 == 1 ? .heic : .jpeg, .init(taken: String(format: "%04d:%02d:%02d %02d:%02d:00", year, month, day, 8 + n % 7, n * 13 % 60), make: "Novrin", model: ["Invented One", "Invented Pocket", "Invented Mirrorless"][n / 30 % 3], lens: "35 mm", latitude: n % 3 == 0 ? nil : t.0 + Double(n % 5) * 0.002, longitude: n % 3 == 0 ? nil : t.1))
            write(all.appendingPathComponent("\(year)/IMG_\(2_000 + n).\(n % 4 == 1 ? "heic" : "jpg")"), d)
        }
        func jpeg(_ s: Int, _ w: Int, _ h: Int, _ q: Double, _ t: String) -> Data { Samples.data(Samples.scene(s, w, h), .jpeg, .init(taken: t, make: "Novrin", model: "Invented One"), quality: q) }
        // Twins of three sorts
        let lake = jpeg(100, 1_600, 1_200, 0.9, "2025:07:12 18:20:00")
        write(all.appendingPathComponent("Holiday/Lake.jpg"), lake); write(all.appendingPathComponent("Holiday/Lake copy.jpg"), lake); write(all.appendingPathComponent("Old computer/Lake.jpg"), lake)
        let boat = jpeg(101, 1_600, 1_200, 0.9, "2025:07:13 11:05:00")
        write(all.appendingPathComponent("Holiday/Boat.jpg"), boat); write(all.appendingPathComponent("Old computer/Boat (2).jpg"), boat)
        write(all.appendingPathComponent("Holiday/Flowers.jpg"), jpeg(103, 1_600, 1_200, 0.92, "2025:07:14 09:12:00")); write(all.appendingPathComponent("From messages/Flowers small.jpg"), jpeg(103, 640, 480, 0.5, "2025:07:14 09:12:00"))
        write(all.appendingPathComponent("Holiday/Garden 1.jpg"), jpeg(108, 1_200, 900, 0.9, "2025:07:15 10:00:00")); write(all.appendingPathComponent("Holiday/Garden 2.jpg"), Samples.data(Samples.scene(108, 1_200, 900, shift: 0.012), .jpeg, .init(taken: "2025:07:15 10:00:02", make: "Novrin", model: "Invented One")))
        write(all.appendingPathComponent("Papers/Ticket.png"), Samples.data(Samples.page("Train ticket\nHarbour Station to Hill Valley\nCarriage 7, Seat 42", 1_400, 700, size: 74), .png))
        write(all.appendingPathComponent("Papers/Torn.jpg"), Data("this is no picture".utf8))
        let pair = "5E0C3B2A-0000-4000-8000-000000000001"
        write(all.appendingPathComponent("Holiday/Sail.heic"), Samples.data(Samples.scene(106, 960, 720), .heic, .init(taken: "2025:07:16 15:00:00", make: "Novrin", model: "Invented One", latitude: 43.70, longitude: 7.27, pair: pair)))
        try? Samples.video(106, to: all.appendingPathComponent("Holiday/Sail.mov"), 960, 720, seconds: 2, pair: pair)
        try? Samples.video(110, to: all.appendingPathComponent("Holiday/Film.mov"), 960, 720, seconds: 3, taken: "2025-07-17T12:00:00+0200")
        for n in 0..<6 { write(c.appendingPathComponent("DCIM/100NOVRN/DSC_\(n + 1).jpg"), jpeg(200 + n, 1_200, 900, 0.85, "2026:0\(n % 3 + 1):1\(n) 12:00:00")) }
        write(c.appendingPathComponent("DCIM/100NOVRN/DSC_7.jpg"), lake)
    }
    /// Albums, tags and so on, as after some use.
    static func notes(_ m: PhotosModel) {
        let s = m.shelf, ids = s.order
        let lake = s.photos.first { $0.path.hasSuffix("Holiday/Lake.jpg") }?.id
        let trip = ids.filter { s.photo($0)?.path.hasPrefix("Holiday/") == true }
        m.act { e in
            try e.makeAlbum("Summer by the lake", trip)
            try e.makeAlbum("For the calendar", Array(ids.enumerated().filter { $0.offset % 9 == 2 }.map(\.element)))
            try e.makeAlbum("Best of the lake", rules: Filter([.favourite, .tag("Lake")], isAny: true))
            try e.note(ids.enumerated().filter { $0.offset % 7 == 3 }.map(\.element)) { $0.favourite = true }
            try e.note(ids.enumerated().filter { $0.offset % 11 == 5 }.map(\.element)) { $0.rating = 4 }
            try e.tag(Array(trip.prefix(5)), add: ["Lake", "Family"])
            if let l = lake { try e.note([l]) { $0.caption = "The evening after the storm" } }
        }
    }
    static func fill(_ model: PhotosModel) {
        guard base != nil else { return }
        makeFiles(e["NOVRIN_MANY"].flatMap(Int.init) ?? 90)
        if SelfTest.folder == nil { model.hand = { u, _ in print("would open \(u.map(\.lastPathComponent))") }; if e["NOVRIN_SCENE"] != "first" { model.add([pictures]) } }
    }
}

/// `NOVRIN_SNAPSHOT=folder` writes pictures of the app's own window, one for each scene, and quits. `NOVRIN_SCENES=grid,years,...`, `NOVRIN_SIZE=1200x760`, `NOVRIN_LOOK=light|dark`.
@MainActor enum Snapshot {
    static func runIfAsked(_ app: AppDelegate) -> Bool {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["NOVRIN_SNAPSHOT"] else { return false }
        Task {
            let m = app.model, w = app.window, look = e["NOVRIN_LOOK"] ?? "dark"
            w.setFrameAutosaveName("")
            let size = (e["NOVRIN_SIZE"] ?? "1240x780").split(separator: "x").compactMap { Double($0) }
            w.setContentSize(NSSize(width: size[0], height: size[1]))
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.orderFrontRegardless()
            @MainActor func wait(_ s: Double, _ check: @MainActor () -> Bool) async { let end = Date.now + s; while Date.now < end, !check() { try? await Task.sleep(for: .milliseconds(50)) } }
            m.set { $0.waitsOnBattery = false }
            await wait(40) { m.status.toLook == 0 && m.shelf.order.count > 90 && m.status.doing != .looking }
            Demo.notes(m)
            await wait(5) { m.shelf.albums.count == 3 && !m.shelf.tags.isEmpty }
            @MainActor func named(_ n: String) -> Int64 { m.shelf.photos.first { $0.path.hasSuffix(n) }!.id }
            for scene in (e["NOVRIN_SCENES"] ?? "grid,months,years,filter,viewer,video,editor,crop,albums,album,places,duplicates,similar,trashbar,folders,settings,export,import,rules,tags,empty,small").split(separator: ",").map(String.init) {
                (m.sheet, m.viewing, m.album, m.area, m.section, m.span, m.rules, m.question, m.selection) = (nil, nil, nil, nil, .photos, .days, [], "", [])
                w.setContentSize(NSSize(width: size[0], height: size[1]))
                await wait(3) { w.attachedSheet == nil && !m.isListing && !m.shown.ids.isEmpty }
                switch scene {
                case "grid": m.selection = Set(m.shown.ids[3...5]); m.focus = m.shown.ids[3]
                case "months": m.span = .months
                case "years": m.span = .years
                case "filter": m.rules = [.camera("Novrin Invented One"), .place(true)]
                case "viewer": m.open(named("Holiday/Lake.jpg"))
                case "video": m.open(named("Film.mov"))
                case "editor", "crop": m.viewing = named("Garden 1.jpg"); await wait(5) { m.large != nil }; m.crops = scene == "crop"; m.isEditing = true
                case "albums": m.section = .albums
                case "album": m.section = .albums; m.album = .album(m.shelf.albums[0].id)
                case "places": m.section = .places
                case "duplicates", "similar", "trashbar":
                    m.section = .duplicates; m.sort = scene == "similar" ? .saved : .exact; m.lookForTwins(); await wait(20) { m.twins != nil && m.twinProgress == nil }
                    if scene == "trashbar", let g = m.twins?.groups.first { m.markOthers([g]) }
                case "folders": m.section = .folders
                case "settings": m.section = .settings
                case "export": m.sheet = .export(Array(m.shown.ids.prefix(4)))
                case "import": m.sheet = .importing(Demo.card)
                case "rules": m.sheet = .rules(nil, Filter([.favourite, .rating(3), .words("lake")]))
                case "tags": m.sheet = .tags(Array(m.shown.ids.prefix(3)))
                case "first": m.section = .folders; m.shelf.folders.forEach { f in m.act { try $0.remove(f.id) } }; await wait(5) { m.shelf.folders.isEmpty }; m.section = .photos
                case "slides": m.open(named("Holiday/Lake.jpg")); await wait(5) { m.large != nil }; m.slides()
                case "empty": m.question = "xylophone"
                case "small": w.setContentSize(w.contentMinSize)
                default: print("no scene \(scene)")
                }
                try? await Task.sleep(for: .seconds(scene == "viewer" || scene == "video" || scene == "editor" ? 1.8 : 1.1))
                write(w.attachedSheet ?? w, to: "\(path)/\(scene)-\(look).png")
            }
            m.engine.stop()
            Demo.cleanUp()
            exit(0)
        }
        return true
    }
    static func write(_ window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
