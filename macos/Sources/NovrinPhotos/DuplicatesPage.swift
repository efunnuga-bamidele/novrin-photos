import NovrinUI
import PhotosCore
import SwiftUI

struct DuplicatesPage: View {
    @Bindable var model: PhotosModel
    @State private var most = 40
    @State private var asks = false
    @Environment(\.skin) private var skin
    private func groups(_ s: Twins.Sort) -> [Twins.Group] { model.twins?.groups.filter { $0.sort == s } ?? [] }
    private var size: Int64 { model.marked.reduce(0) { $0 + (model.shelf.photo($1)?.size ?? 0) + (model.shelf.video[$1].flatMap { model.shelf.photo($0)?.size } ?? 0) } }
    private var files: Int { Engine.files(model.marked, in: model.shelf) }
    static func note(_ s: Twins.Sort) -> String {
        switch s {
        case .exact: "Equal in every byte. Only the names and dates of the files differ."
        case .saved: "They show the same picture, but in another size or quality, or saved by another program. Look before you mark."
        case .similar: "Not the same picture, such as two shots of one moment. Look closely; the app can only guess."
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            SteadyScroll(most: 1_100) { width in
                VStack(alignment: .leading, spacing: 14) {
                    PageHead("Duplicates", note: "Nothing is marked before you do it, and nothing is deleted for good: what you mark goes to the Trash.").frame(maxWidth: .infinity)
                    HStack(spacing: 10) {
                        if let p = model.twinProgress { ProgressView(value: p).frame(width: 200).accessibilityLabel("Comparing pictures"); Text("Comparing pictures").font(.system(size: 13)); Button("Stop") { model.stop() }.buttonStyle(.chip) } else {
                            Button(model.twins == nil ? "Look for Duplicates" : "Look Again") { most = 40; model.lookForTwins() }.buttonStyle(MainButton()).disabled(model.shelf.order.isEmpty || model.moving != nil)
                            if model.status.toLook > 0 { Text(verbatim: "\(model.status.toLook.formatted()) pictures were not looked at yet").font(.system(size: 13)).foregroundStyle(Tone.secondary) }
                        }
                        Spacer()
                    }
                    if let r = model.lastReport { ReportPane(model: model, r: r) }
                    if let t = model.twins {
                        Picker("Kind", selection: $model.sort) { ForEach(Twins.Sort.allCases, id: \.self) { s in Text("\(s.title) (\(groups(s).count.formatted()))").tag(s) } }.pickerStyle(.segmented).labelsHidden()
                        HStack { Text(verbatim: Self.note(model.sort)).font(.system(size: 13)).foregroundStyle(Tone.secondary).fixedSize(horizontal: false, vertical: true); Spacer(); if model.sort == .exact, groups(.exact).count > 1 { Button("Mark the Others in All Groups") { model.markOthers(groups(.exact)) }.buttonStyle(.chip) } }
                        if t.isCut { Hint(text: "There is so much to compare that not all look-alikes were found.", isBad: false) }
                        if model.twinsAreOld { Hint(text: "Some of these files were changed or are gone. The app does not move those. Look again.", isBad: false) }
                        let all = groups(model.sort)
                        if all.isEmpty { Pane { Note("None were found.") } }
                        LazyVStack(spacing: 14) { ForEach(all.prefix(most)) { g in GroupPane(model: model, g: g, width: width) } }
                        if all.count > most { Button("Show More") { most += 40 }.buttonStyle(.chip) }
                    }
                    if !model.batches.isEmpty { TrashPane(model: model) }
                }
            }
            if !model.marked.isEmpty || model.moving != nil {
                HStack(spacing: 12) {
                    if let n = model.moving { ProgressView(value: Double(n), total: Double(max(1, model.marked.count))).frame(width: 160).accessibilityLabel("Moving to the Trash"); Text("Each file is read once more before it goes") ; Spacer(); Button("Stop") { model.stop() }.buttonStyle(.chip) } else {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "\(count(model.marked.count, "picture", "pictures")) marked, \(count(files, "file", "files")), \(bytes(size))").font(.system(size: 14, weight: .semibold))
                            if !model.emptyGroups.isEmpty { Text("In at least one group all are marked. One has to stay.").font(.system(size: 12.5)).foregroundStyle(Tone.warning) }
                        }
                        Spacer()
                        Button("Unmark All") { model.marked = [] }.buttonStyle(.chip)
                        Button("Move to the Trash…") { asks = true }.buttonStyle(MainButton()).disabled(!model.emptyGroups.isEmpty)
                    }
                }
                .font(.system(size: 13)).padding(.horizontal, 24).frame(height: 58).background(.black.opacity(0.35))
            }
        }
        .alert("Move \(count(files, "file", "files")) to the Trash?", isPresented: $asks) {
            Button("Move \(count(files, "File", "Files"))", role: .destructive) { model.trash() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("\(count(model.marked.count, "picture", "pictures")), \(bytes(size)). In every group at least one stays. Albums and tags go over to the one that stays, stars and a caption only where it has none. You can put them back from this page as long as they are in the Trash.") }
    }
}
private struct ReportPane: View {
    let model: PhotosModel, r: TrashReport
    @Environment(\.skin) private var skin
    var body: some View {
        Pane {
            HStack {
                Text(verbatim: r.done == 0 ? "Nothing was moved" : "\(count(r.files, "file is", "files are")) in the Trash").font(.system(size: 15, weight: .semibold))
                Spacer()
                if r.done > 0 { Button("Put Back") { model.putBack(r.batch) }.modifier(PaneButton()) }
            }
            ForEach(Array(r.failed.prefix(8).enumerated()), id: \.offset) { _, f in Hint(text: "“\(f.name)” stays: \(f.reason)") }
            ForEach(r.warnings.prefix(8), id: \.self) { Hint(text: $0) }
            if r.failed.count > 8 { Note("and \((r.failed.count - 8).formatted()) more stay") }
        }
    }
}
private struct TrashPane: View {
    let model: PhotosModel
    var body: some View {
        Pane(title: "Moved to the Trash from here") {
            ForEach(model.batches) { b in
                HStack {
                    Text(verbatim: "\(count(b.count, "file", "files")), \(b.made.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 13))
                    Spacer()
                    Button("Put Back") { model.putBack(b.id) }.modifier(PaneButton()).disabled(model.moving != nil).accessibilityLabel("Put back \(count(b.count, "file", "files"))")
                    Button("Remove from List") { model.forget(batch: b.id) }.modifier(PaneButton())
                }
            }
            Note("“Remove from List” is for when you emptied the Trash. It touches no file, but the app cannot put these back afterwards.")
        }
    }
}
private struct GroupPane: View {
    let model: PhotosModel, g: Twins.Group, width: Double
    @Environment(\.skin) private var skin
    var body: some View {
        let columns = max(1, Int((width - 32 + 12) / 252))
        Pane {
            HStack { Text(verbatim: "\(count(g.ids.count, "picture", "pictures"))").font(.system(size: 14, weight: .semibold)); Spacer(); Button("Mark the Others") { model.markOthers([g]) }.modifier(PaneButton()).help("Marks all but the suggested one") }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: min(columns, max(2, g.ids.count))), alignment: .leading, spacing: 12) {
                ForEach(g.ids, id: \.self) { id in if let p = model.shelf.photo(id) { TwinCard(model: model, g: g, p: p, isFirst: id == g.ids[0]) } }
            }
        }
    }
}
private struct TwinCard: View {
    let model: PhotosModel, g: Twins.Group, p: Photo, isFirst: Bool
    @Environment(\.skin) private var skin
    private var best: Double { g.ids.compactMap { model.sharpness[$0] }.max() ?? 0 }
    var body: some View {
        let isMarked = model.marked.contains(p.id)
        VStack(alignment: .leading, spacing: 5) {
            Small(model: model, id: p.id).frame(height: 170).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 8)).opacity(isMarked ? 0.45 : 1)
                .overlay(alignment: .topLeading) { if isFirst { Text("Suggested to keep").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 3).background(Color(hex: 0x23703A), in: .capsule).padding(6) } }
            Text(verbatim: p.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(model.shelf.url(p)?.path ?? "")
            Text(verbatim: [model.shelf.folder(p.folder)?.name ?? "", (p.path as NSString).deletingLastPathComponent].filter { !$0.isEmpty }.joined(separator: "/")).font(.system(size: 11.5)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.head)
            Text(verbatim: "\(p.width.formatted(.number.grouping(.never))) × \(p.height.formatted(.number.grouping(.never))) · \(bytes(p.size))").font(.system(size: 12))
            Text(verbatim: Wall.text(p.taken, "dMMMyjmm") + (p.isFileDate ? " (date of the file)" : "")).font(.system(size: 12))
            if g.sort != .exact, let s = model.sharpness[p.id], best > 0 { HStack(spacing: 6) { Text("Sharpness").font(.system(size: 12)); ProgressView(value: min(1, s / best)).accessibilityLabel("Sharpness against the best of the group") } }
            if model.shelf.video[p.id] != nil { Text("With its Live video").font(.system(size: 12)) }
            if isFirst, !g.why.isEmpty { Text(verbatim: g.why).font(.system(size: 12)).foregroundStyle(skin.good).fixedSize(horizontal: false, vertical: true) }
            Toggle("To the Trash", isOn: Binding { isMarked } set: { if $0 { model.marked.insert(p.id) } else { model.marked.remove(p.id) } }).toggleStyle(.checkbox).font(.system(size: 12.5, weight: .medium)).accessibilityLabel("\(p.name) to the Trash")
        }
        .padding(10).background(isMarked ? skin.alarm.opacity(0.14) : skin.faint.opacity(0.5), in: .rect(cornerRadius: 12))
        .contextMenu { Button("Show in Finder") { model.finder([p.id]) }; Button("Open in Another App") { model.openElsewhere([p.id]) } }
    }
}
