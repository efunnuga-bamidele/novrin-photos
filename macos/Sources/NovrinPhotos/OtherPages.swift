import NovrinUI
import PhotosCore
import SwiftUI

struct AlbumsPage: View {
    @Bindable var model: PhotosModel
    @State private var leaving: Album?
    @Environment(\.skin) private var skin
    var body: some View {
        if model.album != nil { BrowsePage(model: model) { model.album = nil } } else {
            SteadyScroll(most: 1_100) { width in
                VStack(alignment: .leading, spacing: 14) {
                    PageHead("Albums", note: "An album is a list. The pictures stay in their folders.").frame(maxWidth: .infinity)
                    HStack { Button("New Album…") { model.sheet = .albumName(nil, []) }.buttonStyle(MainButton()); Button("New Smart Album…") { model.sheet = .rules(nil, Filter([.favourite])) }.buttonStyle(.chip) }
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: max(2, Int(width / 210)))
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(model.shelf.albums) { a in
                            AlbumCard(model: model, name: a.name, note: a.rules == nil ? count(a.members.count, "item", "items") : "Smart album", cover: a.members.last(where: { model.shelf.photo($0)?.isKnown == true }), symbol: a.rules == nil ? "photo.on.rectangle" : "gearshape") { model.album = .album(a.id) }
                                .contextMenu { actions(a) }
                                .overlay(alignment: .topTrailing) { Menu { actions(a) } label: { Image(systemName: "ellipsis.circle.fill").font(.system(size: 17)).foregroundStyle(.white, .black.opacity(0.5)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(12).accessibilityLabel("Actions for \(a.name)") }
                        }
                    }
                    Text("Always there").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.secondary).padding(.top, 6).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, spacing: 14) {
                        AlbumCard(model: model, name: "Favourites", note: "Marked with a heart", symbol: "heart") { model.album = .favourites }
                        AlbumCard(model: model, name: "Videos", note: "All of them", symbol: "video") { model.album = .videos }
                        AlbumCard(model: model, name: "Live Photos", note: "Pictures that move", symbol: "livephoto") { model.album = .live }
                        AlbumCard(model: model, name: "Hidden", note: "Not protected, only out of sight", symbol: "eye.slash") { model.album = .hidden }
                        if !model.shelf.lost.isEmpty { AlbumCard(model: model, name: "Not Found", note: count(model.shelf.lost.count, "picture with notes", "pictures with notes"), symbol: "questionmark.folder") { model.album = .lost } }
                    }
                }
            }
            .alert("Delete the album “\(leaving?.name ?? "")”?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, presenting: leaving) { a in
                Button("Delete Album", role: .destructive) { model.act { try $0.delete(album: a.id) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Only the list is deleted. The pictures stay.") }
        }
    }
    @ViewBuilder private func actions(_ a: Album) -> some View {
        Button("Rename…") { model.sheet = .albumName(a.id, []) }
        if let r = a.rules { Button("Change Rules…") { model.sheet = .rules(a.id, r) } }
        Button("Delete Album…") { leaving = a }
    }
}
private struct AlbumCard: View {
    let model: PhotosModel, name: String, note: String
    var cover: Int64?
    let symbol: String, open: () -> Void
    @Environment(\.skin) private var skin
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack { if let c = cover { Small(model: model, id: c, fills: true) } else { RoundedRectangle(cornerRadius: 8).fill(skin.faint); Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(skin.accent(.violet)) } }.frame(height: 118).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 8))
                Text(verbatim: name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(verbatim: note).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1)
            }
            .padding(10).modifier(PaneBack()).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("\(name), \(note)")
    }
}

struct PlacesPage: View {
    @Bindable var model: PhotosModel
    @State private var groups: [Places.Group] = []
    @State private var wide = 25_000.0
    @State private var isReady = false
    @State private var most = 60
    @Environment(\.skin) private var skin
    private static let queue = DispatchQueue(label: "org.novrin.photos.places", qos: .userInitiated)
    var body: some View {
        if model.area != nil { BrowsePage(model: model) { model.area = nil } } else {
            SteadyScroll(most: 1_100) { width in
                VStack(alignment: .leading, spacing: 14) {
                    PageHead("Places", note: "Pictures that were taken near each other. There are no names and no map: both would need the network.").frame(maxWidth: .infinity)
                    Picker("How near", selection: $wide) { Text("Within about 1 km").tag(1_000.0); Text("Within about 25 km").tag(25_000.0) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    if groups.isEmpty, isReady { Pane { Note("No picture in the library says where it was taken.") } }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: max(2, Int(width / 230))), spacing: 14) {
                        ForEach(groups.prefix(most)) { g in
                            Button { model.area = g.area } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Small(model: model, id: g.ids[0], fills: true).frame(height: 118).clipShape(.rect(cornerRadius: 8))
                                    Text(verbatim: Places.text(g.area.latitude, g.area.longitude)).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                    Text(verbatim: "\(count(g.ids.count, "item", "items")) · \(years(g))").font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1)
                                }
                                .padding(10).modifier(PaneBack()).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if groups.count > most { Button("Show More") { most += 60 }.buttonStyle(.chip) }
                }
            }
            .task(id: "\(model.shelf.turn) \(wide)") {
                try? await Task.sleep(for: .milliseconds(isReady ? 400 : 0))
                if Task.isCancelled { return }
                let (s, w) = (model.shelf, wide)
                away(Self.queue, { Places.groups(s.order.filter { s.photo($0)?.hidden != true }, in: s, metres: w) }) { r in if let g = try? r.get(), g != groups { groups = g }; isReady = true }
            }
        }
    }
    private func years(_ g: Places.Group) -> String { let a = Wall.day(model.shelf.photo(g.ids.last!)?.taken ?? 0).year, b = Wall.day(model.shelf.photo(g.ids[0])?.taken ?? 0).year; return a == b ? String(a) : "\(a) to \(b)" }
}

struct FoldersPage: View {
    let model: PhotosModel
    @State private var leaving: Folder?
    @State private var open: Set<String> = []
    @Environment(\.skin) private var skin
    var body: some View {
        Scroll(title: "Folders", note: "Your pictures stay in these folders. The app never changes a picture.") {
            HStack {
                Button("Add Folder…") { model.pick() }.buttonStyle(MainButton())
                Button("Import from a Card or Folder…") { model.sheet = .importing(nil) }.buttonStyle(.chip).disabled(model.shelf.folders.isEmpty)
                Button("Look Again") { model.act { $0.tryAgain() } }.buttonStyle(.chip).disabled(model.shelf.folders.isEmpty)
                Spacer()
            }
            ForEach(model.status.folders) { l in line(l) }
            if model.status.folders.isEmpty { Pane { Note("No folder yet. Pick one, and its pictures show up here.") } }
            let bad = model.shelf.unread
            if !bad.isEmpty { unread(bad) }
        }
        .alert("Take “\(leaving?.name ?? "")” out?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, presenting: leaving) { f in
            Button("Take Out", role: .destructive) { model.act { try $0.remove(f.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its pictures leave the library. The files stay as they are. What you noted about them is kept for when you add the folder again.") }
    }
    private func line(_ l: PhotosCore.Status.Line) -> some View {
        Pane {
            HStack(spacing: 12) {
                Image(systemName: l.isAway ? "externaldrive.badge.xmark" : "folder").font(.system(size: 22, weight: .light)).foregroundStyle(skin.accent(.teal)).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: l.folder.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: (l.folder.root.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.middle)
                    Note(count(l.count, "file", "files") + (l.failed > 0 ? " · \(l.failed.formatted()) could not be read" : ""))
                }
                Spacer(minLength: 8)
                if l.isAway { Button("Find It…") { model.move(l.folder) }.modifier(PaneButton()) }
                Button("Take Out…") { leaving = l.folder }.modifier(PaneButton()).accessibilityLabel("Take \(l.folder.name) out")
            }
            if l.open > 0, l.count > 0 { ProgressView(value: Double(l.count - l.open), total: Double(l.count)).accessibilityLabel("Progress of \(l.folder.name)") }
            if let t = l.trouble { Hint(text: t + (l.isAway ? " Its pictures stay in the library and in albums." : "")) }
        }
    }
    private func unread(_ all: [Photo]) -> some View {
        Pane(title: "Could not be read") {
            ForEach(Dictionary(grouping: all) { $0.reason ?? "" }.sorted { $0.value.count > $1.value.count }, id: \.key) { reason, files in
                let most = open.contains(reason) ? 200 : 4
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: reason).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    ForEach(files.prefix(most)) { p in Text(verbatim: p.path).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle).help(model.shelf.url(p)?.path ?? "") }
                    if files.count > most { if most == 4 { Button("Show \(min(200, files.count) - 4) more") { open.insert(reason) }.modifier(PaneButton()) } else { Note("and \((files.count - most).formatted()) more") } }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

struct SettingsPage: View {
    let model: PhotosModel
    @State private var size = 0
    private func toggle(_ k: WritableKeyPath<Settings, Bool>) -> Binding<Bool> { Binding { model.setting[keyPath: k] } set: { v in model.set { $0[keyPath: k] = v } } }
    var body: some View {
        Scroll(title: "Settings") {
            Pane(title: "Finding things") {
                SettingLine(title: "Look for words and things in pictures", note: "Done by macOS on this Mac. It guesses, and it can be wrong. Faces are only counted: Apple offers apps no way to tell who it is.") { Toggle("Look for words and things in pictures", isOn: toggle(\.recognises)).labelsHidden().toggleStyle(.switch) }
                SettingLine(title: "Wait while on battery") { Toggle("Wait while on battery", isOn: toggle(\.waitsOnBattery)).labelsHidden().toggleStyle(.switch) }
            }
            Pane(title: "Slideshow") {
                SettingLine(title: "Each picture stays for") { Stepper(value: Binding { model.setting.slideSeconds } set: { v in model.set { $0.slideSeconds = v } }, in: 1...60, step: 1) { Text(verbatim: "\(Int(model.setting.slideSeconds)) s").monospacedDigit() }.accessibilityLabel("Seconds for each picture") }
            }
            Pane(title: "What you made") {
                Note("Albums, tags, ratings, captions and edits are kept by this app, not in your pictures. A safety copy is made each day, and the last seven are kept.")
                SettingLine(title: "Export everything you made", note: "One file that other programs can read (JSON), with the path and the fingerprint of each picture.") { Button("Export…") { model.saveNotes() }.modifier(PaneButton()) }
            }
            Pane(title: "Privacy") {
                Note("The app does not use the network. Your pictures are opened for reading only, by a part of the app that macOS locks in.")
                Note("The library holds small previews of your pictures and the words in them. It is not encrypted by the app: whoever can use your account on this Mac can see it, hidden pictures too.")
                SettingLine(title: "Small previews on this Mac") { Text(verbatim: bytes(Int64(size))).font(.system(size: 13)) }
            }
        }
        .onAppear { size = model.engine.cacheSize }
    }
}
