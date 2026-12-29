import NovrinUI
import PhotosCore
import SwiftUI

/// Search, filters and the grid. Photos, an album and a place all use it.
struct BrowsePage: View {
    @Bindable var model: PhotosModel
    var back: (() -> Void)?
    @FocusState private var isSearching: Bool
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if let back { IconButton("Back", "chevron.left", action: back) }
                Text(verbatim: model.title).font(.system(size: 20, weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(1).accessibilityAddTraits(.isHeader)
                Text(verbatim: model.selection.isEmpty ? count(model.shown.ids.count, "item", "items") : "\(model.selection.count.formatted()) of \(model.shown.ids.count.formatted()) selected").font(.system(size: 13)).foregroundStyle(Tone.secondary).lineLimit(1).fixedSize()
                Spacer(minLength: 4)
                if model.source != .lost {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Tone.secondary).accessibilityHidden(true)
                        TextField("Search", text: $model.question, prompt: Text("Words, names, days, things").foregroundStyle(Tone.tertiary)).textFieldStyle(.plain).focused($isSearching).accessibilityLabel("Search")
                        if !model.question.isEmpty { Button { model.question = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Tone.secondary).accessibilityLabel("Clear the search") }
                    }
                    .font(.system(size: 13)).padding(.horizontal, 10).frame(minWidth: 130, idealWidth: 230, maxWidth: 230).frame(height: 30).background(.black.opacity(0.22), in: .rect(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Tone.edge))
                    FilterMenu(model: model)
                    Picker("Headings", selection: $model.span) { ForEach(Span.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                MoreMenu(model: model)
            }
            .padding(.horizontal, 24)
            if !model.rules.isEmpty {
                Flow {
                    ForEach(model.rules, id: \.self) { r in Button { model.rules.removeAll { $0 == r } } label: { HStack(spacing: 5) { Text(verbatim: r.title(model.shelf)); Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) } }.buttonStyle(.chip).accessibilityLabel("Remove the filter \(r.title(model.shelf))") }
                    Button("Clear Filters") { model.rules = [] }.buttonStyle(.chip)
                    Button("Save as Smart Album…") { model.sheet = .rules(nil, model.filter) }.buttonStyle(.chip)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24)
            }
            ZStack {
                Grid(model: model).padding(.leading, 12).padding(.trailing, 4).padding(.top, 4)
                if model.shown.ids.isEmpty, !model.isListing { VStack(spacing: 8) { Text(verbatim: isAsked ? "Nothing found" : "").font(.system(size: 17, weight: .semibold)); Note(isAsked ? "All words and filters have to fit." : model.source?.emptyText ?? "") }.multilineTextAlignment(.center).padding(30) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).modifier(PaneBack()).padding(.horizontal, 24)
            WorkLine(model: model).padding(.horizontal, 28).padding(.bottom, 12)
        }
        .padding(.top, 16)
        .onChange(of: model.wantsSearch) { isSearching = true }
        .alert("Forget \(count(model.forgetting?.count ?? 0, "picture", "pictures"))?", isPresented: Binding { model.forgetting != nil } set: { if !$0 { model.forgetting = nil } }, presenting: model.forgetting) { ids in
            Button("Forget", role: .destructive) { model.forget(ids) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Their tags, captions, stars, edits and places in albums are deleted. This cannot be undone. No file is touched. If the pictures may come back, keep them here.") }
    }
    private var isAsked: Bool { !model.rules.isEmpty || !model.question.isEmpty }
}
/// What the app is doing, in one line.
struct WorkLine: View {
    let model: PhotosModel
    static func text(_ s: PhotosCore.Status) -> String {
        switch s.doing {
        case .starting: "Opening the library"
        case .listing: "Looking through the folders"
        case .looking: "Making small previews: \(s.toLook.formatted()) to go"
        case .preparing: "macOS gets its recognition ready. This takes a minute or two, once"
        case .recognising: "Looking for words and things in pictures: \(s.toStudy.formatted()) to go"
        case .waiting(let w): s.toStudy > 0 ? "\(w). \(s.toStudy.formatted()) to go" : w
        case .resting: "Up to date"
        }
    }
    var body: some View {
        HStack(spacing: 8) {
            if [.looking, .listing, .starting].contains(model.status.doing) { ProgressView().controlSize(.mini).environment(\.colorScheme, .dark).accessibilityHidden(true) }
            Text(verbatim: Self.text(model.status)).lineLimit(1)
            Spacer(minLength: 0)
            let away = model.status.folders.filter(\.isAway)
            if !away.isEmpty { Text(verbatim: away.count == 1 ? "“\(away[0].folder.name)” is not connected; its pictures stay in the list" : "\(away.count) folders are not connected; their pictures stay in the list").lineLimit(1) }
        }
        .font(.system(size: 12)).foregroundStyle(Tone.secondary)
    }
}
struct FilterMenu: View {
    @Bindable var model: PhotosModel
    @State private var asksDays = false
    private func toggle(_ r: Rule) { if let n = model.rules.firstIndex(of: r) { model.rules.remove(at: n) } else { model.rules.append(r) } }
    private func item(_ r: Rule) -> some View { Toggle(r.title(model.shelf), isOn: Binding { model.rules.contains(r) } set: { _ in toggle(r) }) }
    var body: some View {
        Menu {
            item(.favourite)
            Menu("Rating") { ForEach([5, 4, 3, 2, 1], id: \.self) { n in item(.rating(n)) } }
            Menu("Kind") { ForEach(Kind.allCases, id: \.self) { item(.kind($0)) }; item(.live) }
            Menu("Days") { item(.lastDays(7)); item(.lastDays(30)); item(.lastDays(365)); Button("Between Two Days…") { asksDays = true } }
            let cameras = model.shelf.cameras, tags = model.shelf.allTags
            if !cameras.isEmpty { Menu("Camera") { ForEach(cameras.prefix(60), id: \.self) { item(.camera($0)) } } }
            if !tags.isEmpty { Menu("Tag") { ForEach(tags.prefix(200), id: \.self) { item(.tag($0)) } } }
            if model.shelf.folders.count > 1 { Menu("Folder") { ForEach(model.shelf.folders) { item(.folder($0.id)) } } }
            Menu("Faces") { ForEach(Faces.allCases, id: \.self) { item(.faces($0)) } }
            Divider()
            item(.text); item(.place(true)); item(.place(false)); item(.edited); item(.inNoAlbum)
        } label: { Label("Filter", systemImage: "line.3.horizontal.decrease") }
        .menuStyle(.button).buttonStyle(.chip).menuIndicator(.hidden).fixedSize()
        .popover(isPresented: $asksDays) { DaysPicker { a, b in model.rules.removeAll { if case .taken = $0 { true } else { false } }; model.rules.append(.taken(from: a, to: b)); asksDays = false } }
    }
}
/// Two days by the clock of the cameras.
struct DaysPicker: View {
    @State var from = Calendar.current.date(byAdding: .month, value: -1, to: .now)!
    @State var to = Date.now
    var title = "Show"
    let done: (Int64, Int64) -> Void
    static func wall(_ d: Date) -> Int64 { let c = Calendar.current.dateComponents([.year, .month, .day], from: d); return Wall.start(c.year!, c.month!, c.day!) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DatePicker("From", selection: $from, displayedComponents: .date)
            DatePicker("Until", selection: $to, displayedComponents: .date)
            Button(title) { done(Self.wall(min(from, to)), Self.wall(max(from, to))) }.keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }
}
struct MoreMenu: View {
    let model: PhotosModel
    var body: some View {
        let ids = model.chosen
        Menu {
            Button("Slideshow") { model.slides() }.disabled(model.shown.ids.isEmpty || model.source == .lost)
            Button("Select All") { model.selection = Set(model.shown.ids) }.disabled(model.shown.ids.isEmpty)
            Divider()
            if model.source == .lost {
                Button("Forget \(count(ids.count, "Picture", "Pictures"))…") { model.forgetting = ids }.disabled(ids.isEmpty)
            } else {
                Button("Favourite") { model.favourite(ids) }.disabled(ids.isEmpty)
                Menu("Add to Album") {
                    ForEach(model.shelf.albums.filter { $0.rules == nil }) { a in Button(a.name) { model.act { try $0.add(ids, to: a.id) } } }
                    Button("New Album…") { model.sheet = .albumName(nil, ids) }
                }.disabled(ids.isEmpty)
                if let a = model.handAlbum { Button("Take Out of This Album") { model.act { try $0.remove(ids, from: a.id) } }.disabled(ids.isEmpty) }
                Button("Tags…") { model.sheet = .tags(ids) }.disabled(ids.isEmpty)
                Button(model.source == .hidden ? "Show Again" : "Hide") { model.hide(ids, model.source != .hidden) }.disabled(ids.isEmpty)
                Divider()
                Button("Export…") { model.sheet = .export(ids) }.disabled(ids.isEmpty)
                Button("Show in Finder") { model.finder(ids) }.disabled(ids.isEmpty)
            }
        } label: { Image(systemName: "ellipsis").frame(width: 18, height: 14) }
        .menuStyle(.button).buttonStyle(.chip).menuIndicator(.hidden).fixedSize().accessibilityLabel("More").help("More")
    }
}
