import NovrinUI
import PhotosCore
import SwiftUI

struct RootView: View {
    @Bindable var model: PhotosModel
    @State private var width = 1_200.0
    private static let sections = Section.allCases.map { AppSection($0.rawValue, $0.title, emblem: $0.emblem, palette: $0.palette, atBottom: $0 == .settings) }
    var body: some View {
        ZStack {
            Shell(Self.sections, current: Binding { model.section.rawValue } set: { model.section = Section(rawValue: $0) ?? .photos }, compact: model.viewing != nil || width < 1_120) { id in
                VStack(spacing: 10) {
                    if let p = model.problem ?? model.status.trouble { Banner(text: p) }
                    ForEach(Array(model.status.news.enumerated()), id: \.offset) { n, t in Banner(text: t) { model.engine.forgetNews(n) } }
                    ForEach(Array(model.messages.enumerated()), id: \.offset) { n, t in Banner(text: t) { if model.messages.indices.contains(n) { model.messages.remove(at: n) } } }
                    Group {
                        if let p = model.status.problem { ProblemPage(model: model, problem: p) } else if let v = model.viewing, let p = model.shelf.photo(v) {
                            if model.isEditing { EditorView(model: model, p: p).id(v) } else { Viewer(model: model, id: v) }
                        } else {
                            switch Section(rawValue: id) ?? .photos {
                            case .photos: if model.status.folders.isEmpty, model.shelf.folders.isEmpty { FirstPage(model: model) } else { BrowsePage(model: model) }
                            case .albums: AlbumsPage(model: model)
                            case .places: PlacesPage(model: model)
                            case .duplicates: DuplicatesPage(model: model)
                            case .folders: FoldersPage(model: model)
                            case .settings: SettingsPage(model: model)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if model.isSliding { Slideshow(model: model) }
        }
        .environment(\.skin, model.isLight ? .light : .dark)
        .sheet(item: $model.sheet) { SheetView(model: model, sheet: $0) }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}
private struct FirstPage: View {
    let model: PhotosModel
    var body: some View {
        IntroPage(.app, title: "Your pictures, where they are", tagline: "Pick a folder with pictures. Nothing is moved, copied or changed.", features: ["Everything by day, with albums and tags", "Search for words and things in pictures", "Find duplicates and tidy up with care", "Stays on this Mac: no network, no account"]) {
            GoButton("Pick a Folder") { model.pick() }
        }
    }
}
/// The library cannot be used. Nothing is overwritten here before the user decides.
private struct ProblemPage: View {
    let model: PhotosModel, problem: LibraryProblem
    @State private var asksEmpty = false
    static func day(_ name: String) -> String { name.replacingOccurrences(of: "library ", with: "").replacingOccurrences(of: ".sqlite", with: "") }
    var body: some View {
        Scroll(title: "Your library cannot be opened", note: "Your pictures are not affected.") {
            Pane {
                switch problem {
                case .newer: Text("It was made by a newer version of Novrin Photos. Nothing was changed. Please use the newer version.")
                case .unusable(let t): Text(verbatim: t); Note("Nothing was changed. Quit the app and open it again.")
                case .damaged(let copies):
                    Text("The file with your albums, tags and notes is damaged or missing. Whatever you choose, the damaged file is kept beside the new one.").fixedSize(horizontal: false, vertical: true)
                    if let c = copies.first { Text(verbatim: "There is a sound safety copy from \(Self.day(c)). What you changed after it was made is missing in it.").fixedSize(horizontal: false, vertical: true) } else { Text("There is no safety copy that can be read.") }
                    HStack {
                        if let c = copies.first { Button("Use the Safety Copy") { model.replaceLibrary(c) }.buttonStyle(MainButton()) }
                        Button("Begin with an Empty Library…") { asksEmpty = true }.modifier(PaneButton())
                    }
                }
            }
        }
        .alert("Begin with an empty library?", isPresented: $asksEmpty) { Button("Begin Empty", role: .destructive) { model.replaceLibrary(nil) }; Button("Cancel", role: .cancel) {} } message: { Text("Albums, tags and notes start from nothing. The old file and its safety copies are kept in the folder of the app.") }
    }
}
