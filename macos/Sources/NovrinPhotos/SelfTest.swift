#if DEBUG
import AppKit
import PhotosCore
import SwiftUI

/// `NOVRIN_SELFTEST=<empty folder>` drives the real window through its own field, buttons, menus and keys with invented pictures, and quits. Exit code 0 when everything was right.
/// The windows are transparent, and nothing outside the folder is read or touched.
@MainActor enum SelfTest {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private static var bad = 0, checks = 0, started = Date.now, mayEnd = false

    static func runIfAsked(_ app: AppDelegate) -> Bool {
        guard let folder else { return false }
        if ProcessInfo.processInfo.environment["NOVRIN_CRASH"] != nil { crash(app); return true }
        started = .now
        // Not on the main thread: it also ends an app that hangs. Getting the text recognition ready takes a minute with a new build
        DispatchQueue.global().asyncAfter(deadline: .now() + 170) { print("BAD  done within 170 s"); fflush(stdout); _exit(1) }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { n in
                let w = n.object as? NSWindow
                MainActor.assumeIsolated { if let w, w.alphaValue > 0 { w.alphaValue = 0; w.ignoresMouseEvents = true } }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { say("the app quits when asked", mayEnd); sum() } }
        Task { await run(app, folder); say("the app ends by itself", false); sum() }
        return true
    }
    private static func sum() -> Never {
        print(bad == 0 ? "ok   all \(checks) checks" : "BAD  \(bad) of \(checks) wrong", String(format: "in %.1f s", Date.now.timeIntervalSince(started)))
        fflush(stdout)
        exit(bad == 0 ? 0 : 1)
    }
    private static var more: () -> String = { "" }
    private static func say(_ what: String, _ ok: Bool) { checks += 1; if !ok { bad += 1 }; print(ok ? "ok  " : "BAD ", what, String(format: "(%.1f)", Date.now.timeIntervalSince(started)), ok ? "" : more()); fflush(stdout) }
    @discardableResult private static func wait(_ check: () -> Bool) async -> Bool { await wait(6, check) }
    @discardableResult private static func wait(_ s: Double, _ check: () -> Bool) async -> Bool {
        let end = Date.now + s
        while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return check()
    }
    private static func expect(_ what: String, _ check: () -> Bool) async { await expect(what, 8, check) }
    private static func expect(_ what: String, _ s: Double, _ check: () -> Bool) async { say(what, await wait(s, check)) }

    // MARK: The window, as VoiceOver reads it

    private static func children(_ e: AnyObject) -> [AnyObject] { (e.accessibilityChildren?() ?? []).map { $0 as AnyObject } }
    private static func strings(_ e: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { n in
            let s = NSSelectorFromString(n)
            return e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() as? String : nil
        }
    }
    private static func all(_ e: AnyObject) -> [AnyObject] { [e] + children(e).flatMap(all) }
    private static func shows(_ s: String, _ w: NSWindow) -> Bool { w.contentView.map { all($0).flatMap(strings).contains { $0.contains(s) } } ?? false }
    private static func control(_ name: String, _ w: NSWindow, prefix: Bool = false) -> AnyObject? {
        w.contentView.flatMap { all($0).first { let r = $0.accessibilityRole?() ?? nil; return (r == .button || r == .checkBox || r == .radioButton) && strings($0).contains { prefix ? $0.hasPrefix(name) : $0 == name } } }
    }
    private static func press(_ name: String, _ w: NSWindow, prefix: Bool = false) async {
        guard await wait(5, { control(name, w, prefix: prefix) != nil }) else { return say("there is “\(name)” to press", false) }
        // From the run loop, as a click comes
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = control(name, w, prefix: prefix)?.accessibilityPerformPress?() } }
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func views<T: NSView>(_ v: NSView?, _ type: T.Type) -> [T] { v.map { [($0 as? T)].compactMap(\.self) + $0.subviews.flatMap { views($0, type) } } ?? [] }
    private static func top(_ w: NSWindow) -> NSWindow { w.attachedSheet ?? w }

    // MARK: Field and keys

    private static func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        // Built as the keyboard's own; it is not sent to the system
        let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        c.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        return NSEvent(cgEvent: c)!
    }
    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) async {
        if NSApp.mainMenu?.performKeyEquivalent(with: event(code, flags)) != true { say("the menu has the key \(code)", false) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    private static func type(_ text: String, _ w: NSWindow) async {
        func find() -> NSTextField? { views(w.contentView, NSTextField.self).first(where: \.isEditable) }
        guard await wait(5, { find() != nil }), let f = find() else { return say("there is a search field", false) }
        w.makeFirstResponder(f)
        let e = f.currentEditor() as? NSTextView
        e?.selectAll(nil)
        if text.isEmpty { e?.delete(nil) }
        for c in text { e?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)); try? await Task.sleep(for: .milliseconds(4)) }
        try? await Task.sleep(for: .milliseconds(200))
    }
    private static func choose(_ title: String, _ w: NSWindow) async {
        func find() -> (NSPopUpButton, Int)? { for p in views(w.contentView, NSPopUpButton.self) { p.menu?.update(); if let n = p.menu?.items.firstIndex(where: { $0.title == title }) { return (p, n) } }; return nil }
        guard await wait(4, { find() != nil }), let (p, n) = find() else { return say("a menu has “\(title)”", false) }
        p.menu?.performActionForItem(at: n)
        try? await Task.sleep(for: .milliseconds(120))
    }

    /// A key as the view in front gets it.
    private static func plain(_ code: UInt16, _ w: NSWindow, _ flags: NSEvent.ModifierFlags = []) async { w.firstResponder?.keyDown(with: event(code, flags)); try? await Task.sleep(for: .milliseconds(120)) }
    private static func isOn(_ name: String, _ w: NSWindow) -> Bool { control(name, w)?.isAccessibilityEnabled?() == true }

    // MARK: Other apps, and the disk

    /// A second app that is killed while it looks at pictures.
    private static func crash(_ app: AppDelegate) {
        let m = app.model
        m.add([Demo.pictures])
        Task { while !(m.shelf.order.count > 20 && m.status.toLook > 10) { try? await Task.sleep(for: .milliseconds(3)) }; kill(getpid(), SIGKILL) }
    }
    private static func second(_ folder: URL, _ more: [String: String] = [:]) -> Process {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.environment = ProcessInfo.processInfo.environment.merging(["NOVRIN_SELFTEST": folder.path].merging(more) { $1 }) { $1 }
        p.standardOutput = FileHandle.nullDevice
        try! p.run()
        return p
    }
    private static func list(_ u: URL) -> [URL] { ((FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.allObjects ?? []) as! [URL]).filter { !$0.hasDirectoryPath && $0.lastPathComponent != ".DS_Store" } }
    /// Name, size, dates and content of every file. `isFull` also has the moment anything about it changed.
    private static func stamps(_ u: URL, isFull: Bool = true) -> [String] {
        list(u).map { x in var s = stat(); lstat(x.path, &s); return "\(x.path.dropFirst(u.path.count)) \(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(isFull ? "\(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec)" : "") \((try? Data(contentsOf: x))?.hashValue ?? 0)" }.sorted()
    }

    private static func run(_ app: AppDelegate, _ root: URL) async {
        let m = app.model, w = app.window, place = m.engine.place
        var shown: [([String], Bool)] = []
        m.hand = { shown.append(($0.map(\.lastPathComponent), $1)) }
        say("nothing real is touched", place.path.hasPrefix(root.path) && Demo.pictures.path.hasPrefix(root.path))
        w.setFrameAutosaveName("")
        more = { "viewing \(m.viewing ?? 0), question “\(m.question)”, shown \(m.shown.ids.count), sheet \(w.attachedSheet.map { all($0.contentView!).flatMap(strings).joined(separator: "|") } ?? "none"), tags \(m.shelf.tags), marked \(m.marked.count), messages \(m.messages), doing \(m.status.doing) \(m.status.toStudy), field \(views(w.contentView, NSTextField.self).filter(\.isEditable).map { ($0.placeholderString ?? "-") + "=" + $0.stringValue }), result \(String(describing: m.result))" }
        // SwiftUI fills its tree for VoiceOver only when asked; this is for this app alone
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        w.alphaValue = 0
        w.setContentSize(NSSize(width: 1_240, height: 800))
        w.makeKeyAndOrderFront(nil)
        let before = stamps(Demo.pictures), card = stamps(Demo.card)
        func named(_ n: String) -> Photo? { m.shelf.photos.first { $0.path.hasSuffix(n) } }

        // First start
        await expect("the first page asks for a folder") { control("Pick a Folder", w) != nil }
        say("and nothing is read before", m.shelf.photos.isEmpty)
        m.set { $0.waitsOnBattery = false }
        m.add([Demo.pictures])
        await expect("all pictures and the video show up", 30) { m.shown.ids.count == 102 && m.status.toLook == 0 }
        let grid = views(w.contentView, GridView.self)[0]
        await expect("VoiceOver reads the ones that can be seen") { (grid.accessibilityChildren()?.count ?? 0) > 5 && shows("Picture, ", w) }
        say("a Live Photo is one picture", named("Sail.heic").map { m.shelf.video[$0.id] != nil && !m.shown.ids.contains(named("Sail.mov")!.id) } == true)
        say("the torn file is named, and stops nothing", m.shelf.unread.map(\.name) == ["Torn.jpg"])

        // Keys in the grid
        w.makeFirstResponder(grid)
        await plain(124, w); await plain(124, w)
        say("the arrows go from picture to picture", m.focus == m.shown.ids[1] && m.selection == [m.shown.ids[1]])
        await plain(124, w, .shift)
        say("with Shift they select more", m.selection.count == 2)
        await plain(3, w)
        await expect("F marks favourites") { m.selection.allSatisfy { m.shelf.photo($0)?.favourite == true } }
        await plain(21, w)
        await expect("a digit gives stars") { m.selection.allSatisfy { m.shelf.photo($0)?.rating == 4 } }
        await press("Years", w)
        await expect("years, months and days") { m.span == .years && m.shown.stretches.count == 5 }
        await press("Days", w)
        await expect("and back") { m.span == .days && m.shown.stretches.count > 12 }

        // The large view
        let lake = named("Holiday/Lake.jpg")!.id, flower = named("Holiday/Flowers.jpg")!.id
        m.focus = flower; m.selection = [flower]; m.reveal += 1
        await expect("a picture far down comes into view") { grid.accessibilityChildren()?.contains { ($0 as? GridView.Element)?.id == flower } == true }
        await press(GridView.words(m.shelf.photo(flower)!, m.shelf), w)
        await expect("pressing it opens it large") { m.viewing == flower && (m.large?.width ?? 0) == 1_600 && shows("Novrin Invented One", w) }
        if let z = views(w.contentView, ZoomView.self).first {
            w.makeFirstResponder(z)
            await key(24, [.command, .shift])
            say("⌘+ zooms in", z.zoom > 1.4)
            await key(29)
            say("⌘0 shows all of it", z.zoom == 1)
            await plain(124, w)
            say("the arrow goes on", m.viewing != flower && m.viewing != nil)
            await plain(123, w)
            say("and back", m.viewing == flower)
        } else { say("there is a picture to zoom", false) }
        await type("The evening after the storm", w)
        await key(30)
        await expect("a caption is kept when one goes on") { m.shelf.photo(flower)?.caption == "The evening after the storm" }
        await key(33)
        await key(17)
        await expect("the tags open") { w.attachedSheet != nil }
        await type("Lake, Family", top(w))
        await press("Add", top(w))
        await expect("two tags are there") { m.shelf.tags[flower] == ["Family", "Lake"] }
        await press("Done", top(w))
        await wait { w.attachedSheet == nil }
        await press("Edit", w)
        await press("Turn Right", w)
        await press("Save", w)
        await expect("a turn is kept, apart from the file") { m.shelf.photo(flower)?.shown.width == 1_200 && !m.isEditing && (m.large?.height ?? 0) == 1_600 }
        await press("Show in Finder", w)
        await expect("the Finder is asked for the file") { shown.last.map { $0.0 == ["Flowers.jpg"] && $0.1 } == true }
        await key(1, [.command, .shift])
        await expect("the slideshow begins") { control("End", w) != nil }
        await press("End", w)
        await expect("and ends") { !m.isSliding }
        m.viewing = named("Film.mov")!.id
        await expect("a video gets a player") { views(w.contentView, NSView.self).contains { String(describing: Swift.type(of: $0)).contains("AVPlayerView") } && m.film != nil }
        await press("Back", w)
        await expect("back to the grid") { m.viewing == nil && !views(w.contentView, GridView.self).isEmpty }

        // Finding
        try? await Task.sleep(for: .milliseconds(400))
        await key(3)
        await expect("⌘F goes to the search") { (w.firstResponder as? NSTextView)?.isFieldEditor == true }
        await type("img_2003", w)
        await expect("a name is found") { m.shown.ids.count == 1 }
        await type("storm", w)
        await expect("words of a caption are found") { m.shown.ids == [flower] }
        await press("Clear the search", w)
        await expect("everything is back") { m.shown.ids.count == 102 }

        // Albums
        m.selection = Set(m.shown.ids.prefix(5)).union([lake])
        await key(45)
        await type("For the wall", top(w))
        await press("Make", top(w))
        await expect("an album is made") { m.shelf.albums.first?.members.count == 6 }
        await wait { w.attachedSheet == nil }
        await key(19)
        await press("New Smart Album…", w)
        await type("Loved", top(w))
        await press("Make", top(w))
        await expect("and a smart one") { m.shelf.albums.contains { $0.name == "Loved" && $0.rules != nil } }
        await wait { w.attachedSheet == nil }
        await press("Loved, Smart album", w)
        await expect("it holds the favourites") { m.shown.ids.count == 2 }
        await press("Back", w)
        await key(20)
        await expect("the places are there") { shows("43.70", w) }

        // Duplicates
        say("until here no file was touched", stamps(Demo.pictures) == before)
        await key(21)
        await press("Look for Duplicates", w)
        await expect("duplicates are found", 25) { m.twins?.groups.map(\.sort) == [.exact, .exact, .saved, .similar] }
        say("and nothing is marked", m.marked.isEmpty && control("Move to the Trash…", w) == nil)
        await press("Mark the Others in All Groups", w)
        await expect("the others can be marked") { m.marked.count == 3 && isOn("Move to the Trash…", w) }
        m.marked.formUnion(m.twins!.groups[1].ids)
        await expect("a whole group can not go") { !isOn("Move to the Trash…", w) && shows("One has to stay", w) }
        m.marked.remove(m.twins!.groups[1].ids[0])
        await wait { isOn("Move to the Trash…", w) }
        await press("Move to the Trash…", w)
        await expect("it asks first, with the number") { w.attachedSheet.map { shows("3 files", $0) || control("Move 3 Files", $0) != nil } == true }
        say("and nothing went yet", stamps(Demo.pictures) == before)
        await press("Move 3 Files", top(w))
        await expect("three files are in the Trash", 15) { m.lastReport?.files == 3 && list(Demo.pictures).count == before.count - 3 && list(root.appendingPathComponent("Trash")).count == 3 }
        say("the album kept its pictures", m.shelf.albums.first?.members.count == 6 && m.shelf.photo(lake)?.state == .there)
        await press("Put Back", w)
        await expect("and they come back, the same as before", 15) { stamps(Demo.pictures, isFull: false) == before.map { s in var p = s.split(separator: " ", omittingEmptySubsequences: false); p.remove(at: p.count - 2); p.insert("", at: p.count - 1); return p.joined(separator: " ") }.sorted() }
        await expect("in the list too") { m.shelf.order.count == 102 }

        // Copies
        let out = root.appendingPathComponent("Out")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        m.section = .photos
        await wait { m.shown.ids.count == 102 }
        m.sheet = .export([flower])
        await expect("the export can be set") { w.attachedSheet.map { control("Keep the place where it was taken", $0) != nil } == true }
        m.export([flower], to: out, Recipe())
        await expect("and tells what came of it", 15) { w.attachedSheet.map { shows("1 picture exported", $0) } == true && NSImage(contentsOf: list(out)[0])?.representations.first?.pixelsHigh == 1_600 }
        await press("Done", top(w))
        await wait { w.attachedSheet == nil }
        m.sheet = .importing(Demo.card)
        await wait { w.attachedSheet.map { isOn("Import", $0) } == true }
        await press("Import", top(w))
        await wait { w.attachedSheet != nil }
        await expect("a card is copied and compared", 20) { m.result?.copied == 6 && m.result?.already == 1 && m.result?.isComplete == true && w.attachedSheet.map { shows("does not erase the card", $0) } == true }
        say("the card is as it was", stamps(Demo.card) == card)
        await press("Done", top(w))
        await expect("and they are in the library", 20) { m.shelf.order.count == 108 && m.status.toLook == 0 }

        // A disk that is not there
        let off = root.appendingPathComponent("Unplugged")
        rename(Demo.pictures.path, off.path)
        await key(23)
        await press("Look Again", w)
        await expect("a folder that is gone is said to be away", 15) { m.status.folders.first?.isAway == true && control("Find It…", w) != nil }
        say("its pictures stay, in albums too", m.shelf.order.count == 108 && m.shelf.albums.first?.members.count == 6)
        rename(off.path, Demo.pictures.path)
        await press("Look Again", w)
        await expect("and it comes back", 15) { m.status.folders.first?.isAway == false && m.shelf.order.count == 108 }

        // Settings, and a second app
        await key(43)
        await press("Wait while on battery", w)
        await expect("a setting is kept") { m.engine.setting.waitsOnBattery }
        m.set { $0.waitsOnBattery = false }
        let twin = second(root)
        await expect("a second app on the same library gives way", 15) { !twin.isRunning && twin.terminationStatus == 0 }

        // Killed in the middle
        let other = root.appendingPathComponent("Other"), killed = second(other, ["NOVRIN_CRASH": "1"])
        await expect("an app is killed at work", 25) { !killed.isRunning && killed.terminationReason == .uncaughtSignal }
        final class Seen: @unchecked Sendable { let turn = NSLock(); var shelf = Shelf(), status = PhotosCore.Status() }
        let seen = Seen(), again = Engine(place: other.appendingPathComponent("data"), program: readerProgram())
        say("its library is free again", (try? again.claim()) == true)
        // One copy at a time gets the recognition of macOS ready
        var still = again.setting; still.recognises = false; try? again.set(still)
        again.start { s, t in seen.turn.withLock { if let s { seen.shelf = s }; seen.status = t } }
        await expect("and it goes on where it was", 30) { seen.turn.withLock { seen.status.problem == nil && seen.shelf.order.count == 102 && seen.status.toLook == 0 } }
        again.stop()

        // Words in pictures; macOS needs a minute with a new build
        await key(18)
        await expect("everything is looked at", 100) { m.status.toStudy == 0 && m.status.doing == .resting }
        await type("harbour station", w)
        await expect("words in a picture are found") { m.shown.ids.first.flatMap { m.shelf.photo($0)?.name } == "Ticket.png" }
        say("nothing went wrong on the way", m.messages.isEmpty && m.status.news.isEmpty && m.problem == nil)
        say("the originals are as they were", Set(before.map { String($0.split(separator: " ").last!) }).isSubset(of: Set(stamps(Demo.pictures).map { String($0.split(separator: " ").last!) })))
        mayEnd = true
        await key(12)
        try? await Task.sleep(for: .seconds(3))
    }
}
#endif
