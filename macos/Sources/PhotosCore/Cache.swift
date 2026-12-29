import Foundation
import SQLite3

/// Previews, words and comparing marks. Everything in it can be made again from the pictures.
final class Cache: @unchecked Sendable {
    /// Raised when previews or marks are made another way; the old ones are then thrown away.
    static let version: Int64 = 1
    let folder: URL
    private var file: URL { folder.appendingPathComponent("cache.sqlite") }
    private let turn = NSLock(), reading = NSLock()
    private var db: Database?, second: Database?
    init(_ folder: URL) { self.folder = folder }

    /// True when it begins empty, so that every picture has to be looked at again.
    func open() throws -> Bool {
        try turn.withLock { try reading.withLock {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var u = folder, v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? u.setResourceValues(v)
            do { return try begin() } catch let f as Database.Fault where f.isDamage || f.code & 0xFF == SQLITE_ERROR || f.code == -1 { erase(); return try begin() }
        } }
    }
    private func begin() throws -> Bool {
        let f = Darwin.open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard f >= 0 else { throw Trouble.system() }
        Darwin.close(f)
        let d = try Database(file)
        try d.run("pragma journal_mode=wal"); try d.run("pragma synchronous=normal"); try d.run("pragma cache_size=-16000"); try d.run("pragma secure_delete=on")
        let v = try d.number("pragma user_version")
        guard v == 0 || v == Self.version else { throw Database.Fault(code: -1, text: "another version") }
        if v == 0 {
            try d.whole {
                try d.run("create table previews(id integer primary key, plain blob, edited blob)")
                try d.run("create table marks(id integer primary key, pattern integer, steps integer, grey blob, colour blob, detail real, sharpness real)")
                try d.run("create table seen(id integer primary key, things text, text text)")
                try d.run("create virtual table words using fts5(names, things, text, tokenize=\"unicode61 remove_diacritics 0\")")
                try d.run("pragma user_version=\(Self.version)")
            }
        }
        db = d
        second = try Database(file, readOnly: true)
        return v == 0
    }
    private func erase() { db?.close(); second?.close(); (db, second) = (nil, nil); for e in ["-wal", "-shm", ""] { unlink(file.path + e) } }
    func close() { turn.withLock { reading.withLock { db?.close(); second?.close(); (db, second) = (nil, nil) } } }
    private func with<T>(_ body: (Database) throws -> T) throws -> T { try turn.withLock { guard let db else { throw Trouble("The previews are closed.") }; return try body(db) } }
    private func look<T>(_ body: (Database) throws -> T) throws -> T { try reading.withLock { guard let second else { throw Trouble("The previews are closed.") }; return try body(second) } }
    func whole(_ body: (Cache.Writer) throws -> Void) throws { try with { d in try d.whole { try body(Writer(d: d)) } } }

    struct Writer {
        fileprivate let d: Database
        func put(_ id: Int64, preview: Data, _ m: Marks) throws {
            try d.run("insert into previews(id, plain) values(?,?) on conflict(id) do update set plain=excluded.plain, edited=null", [.int(id), .blob(preview)])
            try d.run("insert or replace into marks values(?,?,?,?,?,?,?)", [.int(id), .int(Int64(bitPattern: m.pattern)), .int(Int64(bitPattern: m.steps)), .blob(m.grey), .blob(m.colour), .real(m.detail), .real(m.sharpness)])
        }
        func put(_ id: Int64, edited: Data?) throws { try d.run("update previews set edited=? where id=?", [.maybe(edited), .int(id)]) }
        func put(_ id: Int64, _ s: Seen) throws {
            try d.run("insert or replace into seen values(?,?,?)", [.int(id), .text(try Library.json(s.things)), .text(s.text)])
            try d.run("insert or ignore into words(rowid, names, things, text) values(?,'','','')", [.int(id)])
            try d.run("update words set things=?, text=? where rowid=?", [.text(Words.index(s.things.map(\.name).joined(separator: ". "))), .text(Words.index(s.text)), .int(id)])
        }
        func put(_ id: Int64, names: String) throws {
            try d.run("insert or ignore into words(rowid, names, things, text) values(?,'','','')", [.int(id)])
            try d.run("update words set names=? where rowid=?", [.text(names), .int(id)])
        }
        func delete(_ id: Int64) throws { for t in ["previews", "marks", "seen"] { try d.run("delete from \(t) where id=?", [.int(id)]) }; try d.run("delete from words where rowid=?", [.int(id)]) }
    }

    func preview(_ id: Int64, original: Bool = false) -> Data? {
        try? look { d in var x: Data?; try d.query("select plain, edited from previews where id=?", [.int(id)]) { r in x = original ? r.data(0) : r.data(1) ?? r.data(0) }; return x }
    }
    func marks(_ id: Int64) -> Marks? { try? look { d in var m: Marks?; try d.query("select pattern, steps, grey, colour, detail, sharpness from marks where id=?", [.int(id)]) { m = Self.marks($0, 0) }; return m } }
    func allMarks() throws -> [Int64: Marks] { try look { d in var out: [Int64: Marks] = [:]; try d.query("select id, pattern, steps, grey, colour, detail, sharpness from marks") { out[$0.int(0)] = Self.marks($0, 1) }; return out } }
    private static func marks(_ r: Database.Row, _ n: Int32) -> Marks { Marks(pattern: UInt64(bitPattern: r.int(n)), steps: UInt64(bitPattern: r.int(n + 1)), grey: r.data(n + 2) ?? Data(), colour: r.data(n + 3) ?? Data(), detail: r.real(n + 4), sharpness: r.real(n + 5)) }
    func seen(_ id: Int64) -> Seen? {
        try? look { d in var s: Seen?; try d.query("select things, text from seen where id=?", [.int(id)]) { var x = Seen(); x.things = (try? JSONDecoder().decode([Seen.Thing].self, from: Data($0.text(0).utf8))) ?? []; x.text = $0.text(1); s = x }; return s }
    }
    func withText() throws -> Set<Int64> { try look { d in var s = Set<Int64>(); try d.query("select id from seen where text<>''") { s.insert($0.int(0)) }; return s } }
    func ids() throws -> Set<Int64> { try with { d in var s = Set<Int64>(); try d.query("select id from previews") { s.insert($0.int(0)) }; return s } }
    /// Pictures that hold every word. Nil when there is no word to look for.
    func search(_ question: String) throws -> Set<Int64>? {
        let t = Words.terms(question)
        guard !t.isEmpty else { return nil }
        return try look { d in var s = Set<Int64>(); try d.query("select rowid from words where words match ?", [.text(t.map(Words.match).joined(separator: " AND "))]) { s.insert($0.int(0)) }; return s }
    }
    var size: Int { ["", "-wal"].reduce(0) { var s = stat(); return $0 + (lstat(file.path + $1, &s) == 0 ? Int(s.st_size) : 0) } }

    /// The names of the months in English and in the language of the Mac.
    private static let months: [[String]] = [Locale(identifier: "en_GB"), .current].map { l in let f = DateFormatter(); f.locale = l; return f.standaloneMonthSymbols }
    /// The words a picture is found by that are not in the picture itself.
    static func names(_ p: Photo, tags: [String], folder: String) -> String {
        let d = Wall.day(p.taken)
        let day = [String(d.year), String(format: "%04d-%02d-%02d", d.year, d.month, d.day)] + months.map { $0[d.month - 1] }
        // `IMG_2041` and `BeachDay` in pieces, too
        let path = Paths.join(folder, Paths.folder(p.path)) + "/" + Paths.stem(p.path)
        return Words.index(([path, p.name, p.camera ?? "", p.lens ?? "", p.caption] + tags + day).joined(separator: " . "))
    }
}
