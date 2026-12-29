import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotosCore

/// The app itself, built with the tests; it is its own helper. `PHOTOS_PROGRAM=<file>` tries the helper of a packaged app instead: it is signed in another way.
let program: URL = ProcessInfo.processInfo.environment["PHOTOS_PROGRAM"].map { URL(fileURLWithPath: $0) } ?? Bundle(for: Bed.self).bundleURL.deletingLastPathComponent().appendingPathComponent("NovrinPhotos")

/// A Trash that is a folder of the test. Can do harm on purpose.
final class FolderTrash: TrashCan, @unchecked Sendable {
    let folder: String
    /// Runs right before a file goes, with its path.
    var before: ((String) throws -> Void)?
    var puts = 0
    init(_ f: String) { folder = f }
    func holds(_ path: String) -> Bool { Paths.isBeneath(path, folder) }
    func put(_ path: String) throws -> String? {
        puts += 1
        try before?(path)
        let to = Paths.join(folder, UUID().uuidString.prefix(8) + " " + Paths.name(path))
        guard rename(path, to) == 0 else { throw Trouble.system() }
        return to
    }
}

/// A folder of its own for one test, gone afterwards, with an engine over it.
final class Bed {
    let url: URL
    private(set) var engine: Engine
    let trash: FolderTrash
    var folder: Int64 = 0
    let told = Told()
    final class Told: @unchecked Sendable { let turn = NSLock(); var status = Status(), shelves = 0 }
    init(recognises: Bool = false) throws {
        url = URL(fileURLWithPath: Paths.real(NSTemporaryDirectory())!, isDirectory: true).appendingPathComponent("photos-test-\(UUID().uuidString)", isDirectory: true)
        for n in ["pics", "bin", "out"] { try FileManager.default.createDirectory(at: url.appendingPathComponent(n), withIntermediateDirectories: true) }
        trash = FolderTrash(url.appendingPathComponent("bin").path)
        engine = Engine(place: url.appendingPathComponent("app"), program: program, trash: trash, power: { (false, false, false) })
        #expect(try engine.claim())
        var s = Settings()
        s.recognises = recognises
        try engine.set(s)
    }
    deinit { engine.stop(); try? FileManager.default.removeItem(at: url) }
    var pics: URL { url.appendingPathComponent("pics", isDirectory: true) }
    var out: URL { url.appendingPathComponent("out", isDirectory: true) }
    func begin(_ add: Bool = true) throws { engine.calm = 0.05; engine.start { [told] s, st in told.turn.withLock { told.status = st; if s != nil { told.shelves += 1 } } }; if add { folder = try engine.add(pics).id }; try settle() }
    /// The app is ended and started again.
    func again(_ between: () throws -> Void = {}) throws {
        engine.stop()
        try between()
        engine = Engine(place: url.appendingPathComponent("app"), program: program, trash: trash, power: { (false, false, false) })
        #expect(try engine.claim())
        try begin(false)
    }
    /// Until nothing is left to do. Lists all once more first, so that no test has to wait for macOS to tell.
    func settle(_ seconds: Double = 90, _ sourceLocation: SourceLocation = #_sourceLocation) throws {
        engine.lookAgain()
        let end = Date.now + seconds
        var quiet = 0
        while Date.now < end {
            usleep(60_000)
            let s = engine.statusForTests, isListing = engine.turn.withLock { engine.isChanged || engine.lanes.values.contains { $0.isListing || !$0.dirty.isEmpty && $0.path != nil || !$0.isKnown } }
            if s.problem != nil { return }
            if s.doing == .resting, !isListing { quiet += 1; if quiet > 3 { return } } else { quiet = 0 }
        }
        Issue.record("It did not come to rest: \(engine.statusForTests)", sourceLocation: sourceLocation)
    }
    @discardableResult func put(_ name: String, _ d: Data, in base: URL? = nil) throws -> URL {
        let u = (base ?? pics).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: u)
        return u
    }
    @discardableResult func put(_ name: String, seed: Int, day: Int = 1, _ w: Int = 400, _ h: Int = 300, in base: URL? = nil) throws -> URL { try put(name, jpeg(seed, day: day, w, h), in: base) }
    var shelf: Shelf { engine.now }
    func photo(_ path: String, _ l: SourceLocation = #_sourceLocation) throws -> Photo { try #require(shelf.photos.first { $0.path == path && $0.state == .there }, "\(path) is not there", sourceLocation: l) }
    func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: pics.appendingPathComponent(path).path) }
    func twins() throws -> Twins { try engine.twins(isCancelled: { false }, progress: { _ in }) }
}
func jpeg(_ seed: Int, day: Int = 1, _ w: Int = 400, _ h: Int = 300, quality: Double = 0.85) -> Data { Samples.data(Samples.scene(seed, w, h), .jpeg, .init(taken: String(format: "2024:06:%02d 10:20:30", day), make: "Novrin", model: "Invented One"), quality: quality) }
func fault(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch let t as Trouble { return t.text } catch { return "\(error)" } }
/// Every file of a folder with its bytes and dates.
func snapshot(_ u: URL) -> [String: String] {
    var out: [String: String] = [:]
    for case let f as URL in FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)! { var s = stat(); guard lstat(f.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { continue }; out[f.path] = "\(s.st_size) \(Walker.moment(s.st_mtimespec)) \(s.st_ino) \(s.st_mode) \((try? Data(contentsOf: f))?.hashValue ?? 0)" }
    return out
}
func image(_ d: Data) throws -> CGImage { try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(d as CFData, nil)!, 0, nil)) }
func dots(_ i: CGImage) -> (w: Int, h: Int, at: (Int, Int) -> [Int]) {
    let c = Samples.canvas(i.width, i.height)
    c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
    let d = Data(bytes: c.data!, count: c.bytesPerRow * i.height), r = c.bytesPerRow
    return (i.width, i.height, { x, y in (0..<3).map { Int(d[y * r + x * 4 + $0]) } })
}
