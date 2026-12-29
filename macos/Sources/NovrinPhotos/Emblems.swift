import NovrinUI
import SwiftUI

extension Emblem {
    /// The app itself: a picture with hills and a sun, clear at 16 pixels too.
    static let app = Emblem(light: 0xA9E4FF, middle: 0x2A7FDC, dark: 0x0C2470, body: square, marks: [
        .init("M56 160l40-52 30 36 20-22 40 38", stroke: 15), .init("M160 70a13 13 0 1 0 .1 0Z"),
    ])
    static let albums = Emblem(light: 0xD9CCFF, middle: 0x6A3FE6, dark: 0x1D0F6B, body: folded, marks: [.init("M66 96h108v74H66Z", stroke: 13), .init("M80 72h80", stroke: 11, opacity: 0.75)])
    static let places = Emblem(light: 0xCBFFB8, middle: 0x3F9A4A, dark: 0x0F4426, body: drop, marks: [.init("M120 100a26 26 0 1 0 .1 0Z", stroke: 14)])
    static let twins = Emblem(light: 0xFFE3A8, middle: 0xD26A1D, dark: 0x5E1F0A, body: diamond, marks: [.init("M80 84h54v54H80Z", stroke: 12), .init("M108 112h54v54h-54Z", stroke: 12, opacity: 0.75)])
    static let folders = Emblem(light: 0xB8FFF2, middle: 0x1F9C90, dark: 0x0A4650, body: square, marks: [.init("M62 84h38l14 16h64v66H62Z", stroke: 13), .init("M84 132h72", stroke: 11, opacity: 0.75)])
}
enum Section: String, CaseIterable, Identifiable {
    case photos, albums, places, duplicates, folders, settings
    var id: String { rawValue }
    var title: String { switch self { case .photos: "Photos"; case .albums: "Albums"; case .places: "Places"; case .duplicates: "Duplicates"; case .folders: "Folders"; case .settings: "Settings" } }
    var emblem: Emblem { switch self { case .photos: .app; case .albums: .albums; case .places: .places; case .duplicates: .twins; case .folders: .folders; case .settings: .settings } }
    var palette: Palette { switch self { case .photos: .blue; case .albums: .violet; case .places: .green; case .duplicates: .orange; case .folders: .teal; case .settings: .indigo } }
}
