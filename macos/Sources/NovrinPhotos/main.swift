import AppKit
import NovrinKit
import NovrinUI
import PhotosCore
import SwiftUI

// Before anything of the app: this is the locked helper
if CommandLine.arguments.dropFirst().first == Reader.word { Reader.serve() }

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let call = Notification.Name("org.novrin.photos.show")
    let model: PhotosModel
    private var appearance: NSKeyValueObservation?
    private(set) lazy var window: NSWindow = {
        let w = AppWindow.make(title: "Novrin Photos", content: RootView(model: model))
        // The Mac does not keep a picture of the window
        w.isRestorable = false
        return w
    }()

    override init() {
        var folder = AppFolder(app: "Novrin Photos")
        #if DEBUG
        // A debug build without a folder of its own never opens the real library
        if let own = Demo.folder { folder = own } else if ProcessInfo.processInfo.environment["NOVRIN_DATA"]?.isEmpty != false { print("A debug build needs NOVRIN_DATA, NOVRIN_DEMO, NOVRIN_SNAPSHOT or NOVRIN_SELFTEST."); exit(2) }
        #endif
        #if DEBUG
        let engine = Engine(place: folder.url, program: readerProgram(), trash: Demo.trash ?? MacTrash())
        #else
        let engine = Engine(place: folder.url, program: readerProgram())
        #endif
        model = PhotosModel(engine: engine)
        do {
            if try !engine.claim() {
                DistributedNotificationCenter.default().postNotificationName(Self.call, object: folder.url.path, userInfo: nil, deliverImmediately: true)
                exit(0)
            }
            super.init()
            model.start()
        } catch {
            super.init()
            model.problem = "The folder of the app cannot be used: \(error.localizedDescription)"
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()
        #if DEBUG
        if let look = ProcessInfo.processInfo.environment["NOVRIN_LOOK"] { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        #endif
        appearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [model] app, _ in
            MainActor.assumeIsolated { model.isLight = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
        }
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [model] _ in MainActor.assumeIsolated { model.engine.disksChanged() } }
        }
        #if DEBUG
        Demo.fill(model)
        if Snapshot.runIfAsked(self) || SelfTest.runIfAsked(self) { return }
        #endif
        DistributedNotificationCenter.default().addObserver(forName: Self.call, object: model.engine.place.path, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.window.makeKeyAndOrderFront(nil); self?.window.orderFrontRegardless(); NSApp.activate() } }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let o = model.openEdit else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Save the changes to this picture?"
        a.informativeText = "The original file stays as it is either way."
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Do Not Save")
        switch a.runModal() {
        case .alertFirstButtonReturn: model.save(o.edit, of: o.id) { NSApp.reply(toApplicationShouldTerminate: $0) }; return .terminateLater
        case .alertSecondButtonReturn: return .terminateCancel
        default: return .terminateNow
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.flush()
        model.engine.stop()
        #if DEBUG
        Demo.cleanUp()
        #endif
    }

    private func menu() -> NSMenu {
        func holder(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let h = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            h.submenu = m
            return h
        }
        let m = model
        func free(_ go: @escaping @MainActor () -> Void) -> @MainActor () -> Void { { [weak self] in if self?.window.attachedSheet == nil, !m.isEditing, !m.isSliding { go() } } }
        func some(_ go: @escaping @MainActor ([Int64]) -> Void) -> @MainActor () -> Void { free { let c = m.chosen; if !c.isEmpty, m.source != .lost { go(c) } } }
        let file = holder("File", [
            ActionItem("Add Folder…", key: "o", [.command, .shift], run: free { m.pick() }),
            ActionItem("Import from a Card or Folder…", key: "i", [.command, .shift], run: free { if !m.shelf.folders.isEmpty { m.sheet = .importing(nil) } }), .separator(),
            ActionItem("Export…", key: "e", run: some { m.sheet = .export($0) }),
            ActionItem("Show in Finder", key: "r", run: some { m.finder($0) }),
        ])
        let picture = holder("Picture", [
            ActionItem("Open", key: "\r", run: some { m.open($0[0]) }),
            ActionItem("Next", key: "]", run: free { m.step(1) }), ActionItem("Previous", key: "[", run: free { m.step(-1) }), .separator(),
            ActionItem("Favourite", key: "d", run: some { m.favourite($0) }),
            ActionItem("Tags…", key: "t", run: some { m.sheet = .tags($0) }),
            ActionItem("New Album with It…", key: "n", run: some { m.sheet = .albumName(nil, $0) }),
            ActionItem("Edit", key: "e", [.command, .option], run: some { c in if m.shelf.photo(c[0])?.kind != .video { m.viewing = c[0]; m.isEditing = true } }), .separator(),
            ActionItem("Slideshow", key: "s", [.command, .shift], run: free { if m.source != nil, m.source != .lost { m.slides() } }),
        ])
        func zoom(_ by: Double) -> @MainActor () -> Void { free { if let z = Zoom.front, z.window != nil { z.set(zoom: by == 0 ? 1 : z.zoom * by) } } }
        let view = holder("View", Section.allCases.enumerated().map { n, s in ActionItem(s.title, key: s == .settings ? "," : "\(n + 1)", run: free { m.section = s }) } + [
            .separator(), ActionItem("Find", key: "f", run: free { if m.source == nil || m.viewing != nil { m.viewing = nil; if m.source == nil { m.section = .photos } }; m.wantsSearch += 1 }),
            ActionItem("Zoom In", key: "+", run: zoom(1.5)), ActionItem("Zoom Out", key: "-", run: zoom(1 / 1.5)), ActionItem("Whole Picture", key: "0", run: zoom(0)),
        ])
        return MainMenu.make(app: "Novrin Photos", extra: [file, picture, view])
    }
}

IconExport.runIfAsked(emblem: .app, palette: .blue)
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
