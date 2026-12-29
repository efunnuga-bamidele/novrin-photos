import Foundation
import SQLite3

/// Why the library cannot be used. Nothing is written in either case.
public enum LibraryProblem: Error, Equatable, Sendable {
    /// Made by a newer version of the app.
    case newer
    /// Damaged or gone, with the safety copies that are sound, newest first.
    case damaged(copies: [String])
    case unusable(String)
}

/// The library on the disk: the pictures, and everything the user made. Used by one thread at a time; the engine sees to that.
final class Library {
    static let version = 1
    static let mark = 0x4E50484F // "NPHO"
    let place: URL
    var file: URL { place.appendingPathComponent("library.sqlite") }
    var copies: URL { place.appendingPathComponent("Safety copies", isDirectory: true) }
    private(set) var db: Database!
    init(_ place: URL) { self.place = place }

    // MARK: Opening

    private static func exists(_ u: URL) -> Bool { var s = stat(); return lstat(u.path, &s) == 0 }
    /// What is wrong with a file, without changing it. Nil when it is sound.
    static func check(_ u: URL) -> LibraryProblem? {
        do {
            // Read only, so that nothing is repaired or written on the way
            let d = try Database(u, readOnly: true)
            defer { d.close() }
            let v = try d.number("pragma user_version"), m = try d.number("pragma application_id")
            if m != 0, m != mark { return .damaged(copies: []) }
            if v > version { return .newer }
            guard v == version, try d.string("pragma quick_check(1)") == "ok" else { return .damaged(copies: []) }
            return nil
        } catch let f as Database.Fault { return f.isDamage || f.code & 0xFF == SQLITE_ERROR ? .damaged(copies: []) : .unusable(f.text) } catch { return .unusable(error.localizedDescription) }
    }
    private static func isBlank(_ u: URL) -> Bool {
        guard let d = try? Database(u, readOnly: true) else { return false }
        defer { d.close() }
        return (try? d.number("select count(*) from sqlite_master")) == 0
    }
    func soundCopies() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []).filter { $0.hasPrefix("library ") && $0.hasSuffix(".sqlite") }.sorted(by: >).filter { Self.check(copies.appendingPathComponent($0)) == nil }
    }
    func open() throws {
        // An app that was ended while it made its first library leaves an empty file
        let isThere = Self.exists(file) && !(Self.isBlank(file) && soundCopies().isEmpty)
        if isThere {
            switch Self.check(file) {
            case nil: break
            case .damaged?: throw LibraryProblem.damaged(copies: soundCopies())
            case let p?: throw p
            }
        } else if !Self.exists(file) {
            // The library is gone but its copies are not: do not begin an empty one over them
            let c = soundCopies()
            if !c.isEmpty { throw LibraryProblem.damaged(copies: c) }
            let f = Darwin.open(file.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard f >= 0 else { throw LibraryProblem.unusable(Trouble.system().text) }
            Darwin.close(f)
        }
        let d = try Database(file)
        try d.run("pragma journal_mode=wal"); try d.run("pragma synchronous=full"); try d.run("pragma foreign_keys=on"); try d.run("pragma cache_size=-32000")
        if !isThere { try Self.make(d) }
        db = d
    }
    func close() { db?.close(); db = nil }
    private static func make(_ d: Database) throws {
        try d.whole {
            try d.run("create table folders(id integer primary key autoincrement, path text not null, volume text not null, inside text not null, number integer not null)")
            try d.run("""
            create table photos(id integer primary key autoincrement, folder integer not null, path text not null, size integer not null, changed integer not null, number integer not null,
              state integer not null default 0, gone integer not null default 0, kind integer not null default 0, width integer not null default 0, height integer not null default 0, frames integer not null default 1,
              taken integer not null default 0, filedate integer not null default 1, camera text, lens text, exposure text, latitude real, longitude real, altitude real, duration real not null default 0, pair text, print blob,
              look integer not null default 0, study integer not null default 0, reason text, tries integer not null default 0, faces integer not null default -1,
              favourite integer not null default 0, hidden integer not null default 0, rating integer not null default 0, caption text not null default '', edit text)
            """)
            // Only one row can be at a place; rows of missing pictures may share it
            try d.run("create unique index photos_place on photos(folder, path) where state=0")
            try d.run("create table albums(id integer primary key autoincrement, name text not null, rules text, made integer not null)")
            try d.run("create table members(album integer not null references albums(id) on delete cascade, photo integer not null references photos(id) on delete cascade, seq integer not null, primary key(album, photo)) without rowid")
            try d.run("create index members_photo on members(photo)")
            try d.run("create table tags(photo integer not null references photos(id) on delete cascade, tag text not null, primary key(photo, tag)) without rowid")
            try d.run("create table trash(id integer primary key autoincrement, batch text not null, made integer not null, photo integer not null, path text not null, now text, number integer not null, print blob, kept integer not null, carried text not null default '')")
            try d.run("pragma application_id=\(mark)")
            try d.run("pragma user_version=\(version)")
        }
    }

    // MARK: Safety copies

    private static func stamp(_ d: Date = .now) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d) }
    /// One for each day, the last seven. Complete and sound before it gets its name.
    @discardableResult func keepCopy() throws -> Bool {
        let name = "library \(Self.stamp()).sqlite", to = copies.appendingPathComponent(name)
        guard !Self.exists(to) else { return false }
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let part = copies.appendingPathComponent(".part-\(UUID().uuidString)")
        defer { unlink(part.path) }
        try db.run("vacuum into ?", [.text(part.path)])
        chmod(part.path, 0o600)
        guard Self.check(part) == nil else { throw Trouble("The safety copy could not be made.") }
        let f = Darwin.open(part.path, O_RDONLY | O_CLOEXEC)
        if f >= 0 { _ = fcntl(f, F_FULLFSYNC); Darwin.close(f) }
        guard rename(part.path, to.path) == 0 else { throw Trouble.system() }
        for old in ((try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []).filter({ $0.hasPrefix("library ") && $0.hasSuffix(".sqlite") }).sorted(by: >).dropFirst(7) { unlink(copies.appendingPathComponent(old).path) }
        return true
    }
    /// Puts the damaged library aside, never away, and takes a safety copy or an empty one instead.
    func replace(with copy: String?) throws {
        close()
        if let c = copy { guard Paths.name(c) == c, Self.check(copies.appendingPathComponent(c)) == nil else { throw Trouble("This safety copy cannot be used.") } }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let aside = place.appendingPathComponent("Set aside \(f.string(from: .now)) \(UUID().uuidString.prefix(4))", isDirectory: true)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // The log first: without it the file beside it is not whole
        for end in ["-wal", "-shm", ""] { let a = place.appendingPathComponent("library.sqlite" + end); if Self.exists(a), rename(a.path, aside.appendingPathComponent("library.sqlite" + end).path) != 0 { throw Trouble.system() } }
        if let c = copy {
            let part = place.appendingPathComponent(".part-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: copies.appendingPathComponent(c), to: part)
            chmod(part.path, 0o600)
            guard renamex_np(part.path, file.path, UInt32(RENAME_EXCL)) == 0 else { let e = Trouble.system(); unlink(part.path); throw e }
        } else if Self.exists(copies) {
            // An empty library is what the user chose; the copies go aside with the old one
            guard rename(copies.path, aside.appendingPathComponent("Safety copies").path) == 0 else { throw Trouble.system() }
        }
    }

    // MARK: Reading

    func load() throws -> Shelf {
        var s = Shelf(), words: [String: String] = [:]
        // The same camera a hundred thousand times is one piece of memory
        func shared(_ t: String?) -> String? { t.map { w in if let o = words[w] { return o }; words[w] = w; return w } }
        try db.query("select id, path, volume, inside, number from folders order by id") { r in s.folders.append(Folder(id: r.int(0), root: Root(path: r.text(1), volume: r.text(2), inside: r.text(3), number: UInt64(bitPattern: r.int(4))))) }
        try db.query("select id, folder, path, size, changed, number, state, gone, kind, width, height, frames, taken, filedate, camera, lens, exposure, latitude, longitude, altitude, duration, pair, print, look, study, reason, tries, faces, favourite, hidden, rating, caption, edit from photos order by id") { r in
            var p = Photo(id: r.int(0), folder: r.int(1), path: r.text(2), size: r.int(3), changed: r.int(4), number: r.int(5))
            (p.state, p.gone, p.kind) = (Photo.State(rawValue: Int(r.int(6))) ?? .missing, r.int(7), Kind(rawValue: Int(r.int(8))) ?? .picture)
            (p.width, p.height, p.frames, p.taken, p.isFileDate) = (Int(r.int(9)), Int(r.int(10)), Int(r.int(11)), r.int(12), r.int(13) != 0)
            (p.camera, p.lens, p.exposure) = (shared(r.optional(14)), shared(r.optional(15)), shared(r.optional(16)))
            if !r.isNull(17), !r.isNull(18) { (p.latitude, p.longitude) = (r.real(17), r.real(18)) }
            if !r.isNull(19) { p.altitude = r.real(19) }
            (p.duration, p.pair, p.print) = (r.real(20), r.optional(21), r.data(22))
            (p.look, p.study, p.reason, p.tries, p.faces) = (Photo.Step(rawValue: Int(r.int(23))) ?? .waiting, Photo.Step(rawValue: Int(r.int(24))) ?? .waiting, r.optional(25), Int(r.int(26)), Int(r.int(27)))
            (p.favourite, p.hidden, p.rating, p.caption) = (r.int(28) != 0, r.int(29) != 0, Int(r.int(30)), r.text(31))
            p.edit = r.optional(32).flatMap { try? JSONDecoder().decode(Edit.self, from: Data($0.utf8)) }
            s.photos.append(p)
        }
        try db.query("select id, name, rules from albums order by id") { r in s.albums.append(Album(id: r.int(0), name: r.text(1), rules: r.optional(2).map { (try? JSONDecoder().decode(Filter.self, from: Data($0.utf8))) ?? Filter([], isAny: true) })) }
        let at = Dictionary(uniqueKeysWithValues: s.albums.enumerated().map { ($1.id, $0) })
        try db.query("select album, photo from members order by album, seq") { r in if let n = at[r.int(0)] { s.albums[n].members.append(r.int(1)) } }
        try db.query("select photo, tag from tags order by photo, tag") { r in s.tags[r.int(0), default: []].append(r.text(1)) }
        return s
    }

    // MARK: Writing. Always inside `whole`.

    static func json(_ x: some Encodable) throws -> String { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return String(decoding: try e.encode(x), as: UTF8.self) }
    func add(_ r: Root) throws -> Folder {
        try db.run("insert into folders(path, volume, inside, number) values(?,?,?,?)", [.text(r.path), .text(r.volume), .text(r.inside), .int(Int64(bitPattern: r.number))])
        return Folder(id: db.newRow, root: r)
    }
    func save(_ f: Folder) throws { try db.run("update folders set path=?, volume=?, inside=?, number=? where id=?", [.text(f.root.path), .text(f.root.volume), .text(f.root.inside), .int(Int64(bitPattern: f.root.number)), .int(f.id)]) }
    func add(folder: Int64, _ x: Found, kind: Kind) throws -> Photo {
        let born = x.born > 0 ? min(x.born, x.changed / 1_000_000_000) : x.changed / 1_000_000_000
        try db.run("insert into photos(folder, path, size, changed, number, kind, taken) values(?,?,?,?,?,?,?)", [.int(folder), .text(x.path), .int(x.size), .int(x.changed), .int(x.number), .int(Int64(kind.rawValue)), .int(Wall.local(born))])
        var p = Photo(id: db.newRow, folder: folder, path: x.path, size: x.size, changed: x.changed, number: x.number)
        (p.kind, p.taken) = (kind, Wall.local(born))
        return p
    }
    /// Everything about a picture but its albums and tags.
    func save(_ p: Photo) throws {
        try db.run("""
        update photos set folder=?, path=?, size=?, changed=?, number=?, state=?, gone=?, kind=?, width=?, height=?, frames=?, taken=?, filedate=?, camera=?, lens=?, exposure=?, latitude=?, longitude=?, altitude=?, duration=?, pair=?, print=?,
          look=?, study=?, reason=?, tries=?, faces=?, favourite=?, hidden=?, rating=?, caption=?, edit=? where id=?
        """, [.int(p.folder), .text(p.path), .int(p.size), .int(p.changed), .int(p.number), .int(Int64(p.state.rawValue)), .int(p.gone), .int(Int64(p.kind.rawValue)), .int(Int64(p.width)), .int(Int64(p.height)), .int(Int64(p.frames)), .int(p.taken), .bool(p.isFileDate),
              .maybe(p.camera), .maybe(p.lens), .maybe(p.exposure), .maybe(p.latitude), .maybe(p.longitude), .maybe(p.altitude), .real(p.duration), .maybe(p.pair), .maybe(p.print),
              .int(Int64(p.look.rawValue)), .int(Int64(p.study.rawValue)), .maybe(p.reason), .int(Int64(p.tries)), .int(Int64(p.faces)), .bool(p.favourite), .bool(p.hidden), .int(Int64(p.rating)), .text(p.caption), .maybe(try p.edit.map(Self.json)), .int(p.id)])
        guard db.changes == 1 else { throw Trouble("This picture is not in the library any more.") }
    }
    func delete(photo id: Int64) throws { try db.run("delete from photos where id=?", [.int(id)]) }
    func set(tags: [String], of id: Int64) throws { try db.run("delete from tags where photo=?", [.int(id)]); for t in tags { try db.run("insert or ignore into tags(photo, tag) values(?,?)", [.int(id), .text(t)]) } }
    func add(album name: String, rules: Filter?) throws -> Album {
        try db.run("insert into albums(name, rules, made) values(?,?,?)", [.text(name), .maybe(try rules.map(Self.json)), .int(Int64(Date.now.timeIntervalSince1970))])
        return Album(id: db.newRow, name: name, rules: rules)
    }
    func save(_ a: Album) throws { try db.run("update albums set name=?, rules=? where id=?", [.text(a.name), .maybe(try a.rules.map(Self.json)), .int(a.id)]) }
    func delete(album id: Int64) throws { try db.run("delete from albums where id=?", [.int(id)]) }
    func set(members: [Int64], of album: Int64) throws { try db.run("delete from members where album=?", [.int(album)]); for (n, m) in members.enumerated() { try db.run("insert or ignore into members(album, photo, seq) values(?,?,?)", [.int(album), .int(m), .int(Int64(n))]) } }
}
