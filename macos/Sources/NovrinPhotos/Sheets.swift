import AppKit
import NovrinUI
import PhotosCore
import SwiftUI

struct SheetView: View {
    let model: PhotosModel, sheet: Sheet
    var body: some View {
        Group {
            switch sheet {
            case .albumName(let id, let ids): NameSheet(model: model, album: id, ids: ids)
            case .tags(let ids): TagSheet(model: model, ids: ids)
            case .rules(let id, let f): RulesSheet(model: model, album: id, filter: f)
            case .export(let ids): ExportSheet(model: model, ids: ids)
            case .importing(let u): ImportSheet(model: model, source: u)
            }
        }
        .padding(20).background(model.isLight ? Tone.paper : Color(hex: 0x16182A)).foregroundStyle(model.isLight ? Tone.ink : .white)
        .environment(\.skin, model.isLight ? .light : .dark).environment(\.colorScheme, model.isLight ? .light : .dark)
    }
}
private struct Title: View { let t: String; init(_ t: String) { self.t = t }; var body: some View { Text(verbatim: t).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader) } }
private struct Ends: View {
    let model: PhotosModel, go: String
    var isOff = false
    let run: () -> Void
    var body: some View { HStack { Spacer(); Button("Cancel") { model.sheet = nil }.modifier(PaneButton()).keyboardShortcut(.cancelAction); Button(go, action: run).buttonStyle(MainButton()).keyboardShortcut(.defaultAction).disabled(isOff) } }
}
private struct NameSheet: View {
    let model: PhotosModel, album: Int64?, ids: [Int64]
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title(album == nil ? (ids.isEmpty ? "New album" : "New album with \(count(ids.count, "picture", "pictures"))") : "Rename the album")
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Name of the album")
            Ends(model: model, go: album == nil ? "Make" : "Rename", isOff: name.allSatisfy(\.isWhitespace)) { let n = name; if let a = album { model.act { try $0.rename(album: a, n) } } else { model.act { try $0.makeAlbum(n, ids) } }; model.sheet = nil }
        }
        .frame(width: 340).onAppear { name = model.shelf.albums.first { $0.id == album }?.name ?? "" }
    }
}
private struct TagSheet: View {
    let model: PhotosModel, ids: [Int64]
    @State private var text = ""
    @Environment(\.skin) private var skin
    private func has(_ t: String) -> Int { ids.reduce(0) { $0 + (model.shelf.tags[$1]?.contains(t) == true ? 1 : 0) } }
    private func add() { let t = text; text = ""; if !t.allSatisfy(\.isWhitespace) { model.act { try $0.tag(ids, add: t.split(separator: ",").map(String.init)) } } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Tags of \(count(ids.count, "picture", "pictures"))")
            HStack { TextField("New tag", text: $text, prompt: Text("New tag; a comma between two")).textFieldStyle(.roundedBorder).onSubmit(add).accessibilityLabel("New tag"); Button("Add", action: add).modifier(PaneButton()) }
            let all = model.shelf.allTags
            if !all.isEmpty {
                ScrollView {
                    Flow { ForEach(all.prefix(300), id: \.self) { t in
                        let n = has(t), isAll = n == ids.count
                        Button { model.act { isAll ? try $0.tag(ids, remove: [t]) : try $0.tag(ids, add: [t]) } } label: { HStack(spacing: 4) { Image(systemName: isAll ? "checkmark" : n > 0 ? "minus" : "plus").font(.system(size: 9, weight: .bold)); Text(verbatim: t) }.font(.system(size: 12.5)).padding(.horizontal, 9).padding(.vertical, 4).background(isAll ? skin.accent(.blue).opacity(0.35) : skin.faint, in: .capsule) }.buttonStyle(.plain).accessibilityLabel(t).accessibilityAddTraits(isAll ? .isSelected : [])
                    } }.frame(width: 400, alignment: .leading)
                }.frame(height: min(200, 40 + Double(all.count) * 6))
            }
            HStack { Spacer(); Button("Done") { add(); model.sheet = nil }.buttonStyle(MainButton()).keyboardShortcut(.cancelAction) }
        }
        .frame(width: 400)
    }
}

/// Rules one below the other. What cannot be changed here is shown and can be removed.
private struct RulesSheet: View {
    let model: PhotosModel, album: Int64?
    @State var filter: Filter
    @State private var name = ""
    @State private var asksDays = false
    @State private var word = ""
    @Environment(\.skin) private var skin
    private func add(_ r: Rule) { if !filter.rules.contains(r) { filter.rules.append(r) } }
    var body: some View {
        let s = model.shelf
        VStack(alignment: .leading, spacing: 14) {
            Title(album == nil ? "New smart album" : "Rules")
            if album == nil { TextField("Name", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Name of the album") }
            Picker("Pictures must fit", selection: $filter.isAny) { Text("All rules").tag(false); Text("One of the rules").tag(true) }.pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(filter.rules, id: \.self) { r in HStack { Text(verbatim: r.title(s)).font(.system(size: 13)); Spacer(); Button("Remove") { filter.rules.removeAll { $0 == r } }.modifier(PaneButton()).accessibilityLabel("Remove \(r.title(s))") }.padding(.leading, 10).padding(4).background(skin.faint.opacity(0.6), in: .rect(cornerRadius: 8)) }
                if filter.rules.isEmpty { Note("Without a rule the album holds \(filter.isAny ? "nothing" : "everything").") }
            }
            HStack { TextField("Words", text: $word, prompt: Text("Words that have to be found")).textFieldStyle(.roundedBorder); Button("Add Words") { add(.words(word)); word = "" }.modifier(PaneButton()).disabled(word.allSatisfy(\.isWhitespace)) }
            Menu("Add a Rule") {
                Button("Favourites") { add(.favourite) }
                Menu("Rating") { ForEach(1..<6) { n in Button(Rule.rating(n).title(s)) { add(.rating(n)) } } }
                Menu("Kind") { ForEach(Kind.allCases, id: \.self) { k in Button(k.title) { add(.kind(k)) } }; Button("Live Photos") { add(.live) } }
                Menu("Days") { ForEach([7, 30, 90, 365], id: \.self) { n in Button("Last \(n) days") { add(.lastDays(n)) } }; Button("Between Two Days…") { asksDays = true } }
                if !s.allTags.isEmpty { Menu("Tag") { ForEach(s.allTags.prefix(200), id: \.self) { t in Button(t) { add(.tag(t)) } } } }
                if !s.cameras.isEmpty { Menu("Camera") { ForEach(s.cameras.prefix(60), id: \.self) { c in Button(c) { add(.camera(c)) } } } }
                Menu("Folder") { ForEach(s.folders) { f in Button(f.name) { add(.folder(f.id)) } } }
                Menu("Faces") { ForEach(Faces.allCases, id: \.self) { f in Button(f.title) { add(.faces(f)) } } }
                Button("With words in it") { add(.text) }; Button("With a place") { add(.place(true)) }; Button("Edited") { add(.edited) }; Button("In no album") { add(.inNoAlbum) }
            }
            .fixedSize().popover(isPresented: $asksDays) { DaysPicker(title: "Add") { a, b in add(.taken(from: a, to: b)); asksDays = false } }
            Ends(model: model, go: album == nil ? "Make" : "Save", isOff: album == nil && name.allSatisfy(\.isWhitespace)) { let (n, f) = (name, filter); if let a = album { model.act({ try $0.set(rules: f, of: a) }) { model.list() } } else { model.act { try $0.makeAlbum(n, rules: f) } }; model.sheet = nil }
        }
        .frame(width: 440)
    }
}

private struct TransferView: View {
    let model: PhotosModel
    @Environment(\.skin) private var skin
    var body: some View {
        if let p = model.transfer {
            ProgressView(value: Double(p.done), total: Double(max(1, p.all))).accessibilityLabel("Progress")
            Text(verbatim: p.all == 0 ? "Looking through the folder" : "\(p.done.formatted()) of \(p.all.formatted())  \(p.name)").font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
            HStack { Spacer(); Button("Stop") { model.stop() }.modifier(PaneButton()) }
        } else if let r = model.result {
            let isIn = model.resultIsImport
            Text(verbatim: isIn ? "\(count(r.copied, "file", "files")) copied and compared with the original" : "\(count(r.copied, "picture", "pictures")) exported").font(.system(size: 14, weight: .semibold))
            if r.already > 0 { Note("\(count(r.already, "file was", "files were")) in the library already, equal in every byte.") }
            if r.others > 0 { Note("\(count(r.others, "file", "files")) of other kinds \(r.others == 1 ? "was" : "were") left where \(r.others == 1 ? "it is" : "they are").") }
            if r.wasStopped { Hint(text: "It was stopped before the end.") }
            if !r.closed.isEmpty { Hint(text: "\(count(r.closed.count, "folder", "folders")) could not be opened.") }
            if !r.skipped.isEmpty { Hint(text: "Left out, because the app does not read hidden files, programs and libraries of other apps: \(r.skipped.prefix(3).map { "“\($0)”" }.joined(separator: ", "))\(r.skipped.count > 3 ? " and \(r.skipped.count - 3) more" : "").") }
            if !r.failed.isEmpty {
                Hint(text: "\(count(r.failed.count, "file", "files")) did not work:")
                ScrollView { VStack(alignment: .leading, spacing: 3) { ForEach(Array(r.failed.prefix(200).enumerated()), id: \.offset) { _, f in Text(verbatim: "\(f.name): \(f.reason)").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) } }.frame(width: 420, alignment: .leading) }.frame(height: min(140, Double(r.failed.count) * 34))
            }
            if isIn { Note(r.isComplete ? (r.others == 0 ? "All pictures and videos on it are in the library now." : "All pictures and videos the app found on it are in the library now. The files of other kinds are not.") + " The app does not erase the card; do that in the camera when you have a second copy of your pictures." : "Do not erase the card: not everything on it is in the library.") }
            HStack { Spacer(); Button("Done") { model.sheet = nil; model.clearResult() }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction) }
        }
    }
}
private struct ImportSheet: View {
    let model: PhotosModel
    @State var source: URL?
    @State private var folder: Int64 = 0
    @State private var days = DayFolders.days
    private var there: [Folder] { model.shelf.folders.filter { !model.shelf.away.contains($0.id) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Import")
            if model.transfer != nil || model.result != nil { TransferView(model: model) } else {
                HStack { Text(verbatim: source.map { "From “\($0.lastPathComponent)”" } ?? "From a card, a disk or a folder").font(.system(size: 13)).lineLimit(1).truncationMode(.middle); Spacer(); Button("Pick…") { pick() }.modifier(PaneButton()) }
                Picker("Into", selection: $folder) { ForEach(there) { Text(verbatim: $0.name).tag($0.id) } }
                Picker("Folders by day", selection: $days) { ForEach(DayFolders.allCases, id: \.self) { Text($0.title).tag($0) } }
                Note("Pictures and videos are copied, read back from the disk and compared. What you have already is not copied again. Nothing on the card is changed or erased.")
                Ends(model: model, go: "Import", isOff: source == nil || !there.contains { $0.id == folder }) { model.importAll(source!, into: folder, days) }
            }
        }
        .frame(width: 440).onAppear { folder = there.first?.id ?? 0 }.interactiveDismissDisabled()
    }
    private func pick() { let p = NSOpenPanel(); (p.canChooseFiles, p.canChooseDirectories) = (false, true); p.prompt = "Import"; p.begin { if $0 == .OK { source = p.url } } }
}
private struct ExportSheet: View {
    let model: PhotosModel, ids: [Int64]
    @State private var r = Recipe()
    private var videos: Int { ids.filter { model.shelf.photo($0)?.kind == .video }.count }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Export \(count(ids.count, "picture", "pictures"))")
            if model.transfer != nil || model.result != nil { TransferView(model: model) } else {
                Picker("As", selection: $r.format) { Text("JPEG").tag(Recipe.Format.jpeg); Text("HEIC").tag(Recipe.Format.heic); Text("PNG").tag(Recipe.Format.png); Text("TIFF").tag(Recipe.Format.tiff); Text("The original files").tag(Recipe.Format.original) }
                if r.format == .original { Note("The files as they are: without your edits, and with everything hidden in them, such as the place, the camera and names.") } else {
                    Picker("Longest side", selection: $r.side) { Text("As it is").tag(0); ForEach([4_096, 2_048, 1_600, 1_080], id: \.self) { Text(verbatim: "\($0) dots").tag($0) } }
                    if r.format == .jpeg || r.format == .heic { HStack { Text("Quality"); Slider(value: $r.quality, in: 0.3...1).accessibilityLabel("Quality"); Text(verbatim: "\(Int(r.quality * 100))").monospacedDigit().frame(width: 30) } }
                    Toggle("Keep the date and the camera", isOn: $r.keepsCamera)
                    Toggle("Keep the place where it was taken", isOn: $r.keepsPlace)
                    Note("Names, serial numbers and comments are always left out. Your edits are in the copy.")
                    if videos > 0 { Note("\(count(videos, "video goes", "videos go")) out unchanged, with everything hidden in \(videos == 1 ? "it" : "them").") }
                }
                Ends(model: model, go: "Pick a Folder…") { let p = NSOpenPanel(); (p.canChooseFiles, p.canChooseDirectories, p.canCreateDirectories) = (false, true, true); p.prompt = "Export Here"; let r = r; p.begin { if $0 == .OK, let u = p.url { model.export(ids, to: u, r) } } }
            }
        }
        .frame(width: 440).interactiveDismissDisabled()
    }
}
