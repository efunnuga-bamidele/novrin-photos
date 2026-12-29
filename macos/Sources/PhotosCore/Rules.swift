import Darwin
import Foundation

/// What a file is, by the end of its name. macOS decides from the contents what is really in it.
public enum Kind: Int, CaseIterable, Codable, Sendable {
    case picture = 0, raw, video
    static let endings: [String: Kind] = {
        var out: [String: Kind] = [:]
        for (k, e) in [(Kind.picture, "jpg jpeg jpe heic heif hif png tif tiff gif webp avif bmp jp2 jxl"),
                       (.raw, "dng cr2 cr3 crw nef nrw arw sr2 srf raf rw2 rwl orf pef srw 3fr fff iiq erf mrw mos dcr kdc x3f"),
                       (.video, "mov mp4 m4v 3gp avi mts m2ts mpg mpeg")] { for x in e.split(separator: " ") { out[String(x)] = k } }
        return out
    }()
    public init?(name: String) {
        guard let dot = name.utf8.lastIndex(of: 46), let k = Self.endings[String(name[name.utf8.index(after: dot)...]).lowercased()] else { return nil }
        self = k
    }
    public var title: String { switch self { case .picture: "Pictures"; case .raw: "RAW"; case .video: "Videos" } }
}

enum Rules {
    private static let packages: Set<String> = Set("app bundle framework plugin photoslibrary photolibrary aplibrary migratedphotolibrary musiclibrary tvlibrary imovielibrary fcpbundle theater logicx band lrdata lrlibrary cocatalog cosessiondb rtfd pages numbers key xcodeproj xcassets playground sparsebundle backupbundle noindex vmwarevm utm pvm".split(separator: " ").map(String.init))
    static func isPackage(_ name: String) -> Bool {
        guard let dot = name.utf8.lastIndex(of: 46), dot != name.utf8.startIndex else { return false }
        return packages.contains(String(name[name.utf8.index(after: dot)...]).lowercased())
    }
    /// What macOS and cameras put on every disk; it holds no pictures of the user.
    static func isOfMac(_ n: String) -> Bool { n == "." || n == ".." || n.hasPrefix("._") || [".Trashes", ".Trash", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100", ".MobileBackups", ".PKInstallSandboxManager"].contains(n) }
    static func isRefused(folder n: String) -> Bool { Paths.isHidden(n) || isPackage(n) || n == "node_modules" }

    /// Why a folder may not be picked. `real` is its path without links.
    static func refusal(_ real: String, home: String) -> String? {
        let l = real.lowercased(), h = home.lowercased()
        if ["/", "/users", "/volumes", "/private", "/private/var", "/system/volumes", "/system/volumes/data"].contains(l) { return "This folder holds everything on the Mac. Please pick a smaller one, such as Pictures." }
        let cloud = [h + "/library/mobile documents", h + "/library/cloudstorage"]
        if cloud.contains(where: { Paths.isBeneath(l, $0) && l != $0 }) { return Paths.parts(real).contains(where: isRefused) ? "This is not a usual folder." : nil }
        for p in ["/system", "/library", "/usr", "/bin", "/sbin", "/private/etc", "/dev", "/applications", "/cores", h + "/library", h + "/.trash"] where Paths.isBeneath(l, p) { return "This folder belongs to macOS or to programs. Novrin Photos does not read it." }
        if Paths.parts(real).contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) { return "This is the library of Apple’s Photos app. This version of Novrin Photos does not read it." }
        if Paths.parts(real).contains(where: isRefused) { return "This folder is hidden, or part of a program or a library. Novrin Photos does not read those." }
        return nil
    }
}
