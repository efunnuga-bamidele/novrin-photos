import Darwin
import Foundation

/// Where things go instead of being deleted.
public protocol TrashCan: Sendable {
    /// Returns where the item is now, or nil when macOS does not tell.
    func put(_ path: String) throws -> String?
    /// Whether a place is in it.
    func holds(_ path: String) -> Bool
}
/// The Mac's own Trash. On a disk that has none, this fails and the item stays: macOS never deletes instead.
public struct MacTrash: TrashCan {
    public init() {}
    public func holds(_ path: String) -> Bool { Paths.parts(path).contains { $0 == ".Trash" || $0 == ".Trashes" } }
    public func put(_ path: String) throws -> String? {
        var now: NSURL?
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &now) } catch let e as CocoaError where e.code == .featureUnsupported {
            throw Trouble("This disk has no Trash. Novrin Photos never deletes for good, so the file stays.")
        } catch {
            if let u = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain { throw Trouble.system(Int32(u.code)) }
            throw Trouble(error.localizedDescription)
        }
        return now?.path
    }
}

/// What happened to a batch.
public struct TrashReport: Sendable {
    public struct Failure: Sendable, Equatable { public let name: String, reason: String }
    public var batch = "", done = 0, files = 0, failed: [Failure] = []
    /// What went to the Trash, but not without trouble.
    public var warnings: [String] = []
}

/// One batch in the Trash that can be put back.
public struct Batch: Identifiable, Equatable, Sendable { public let id: String, made: Date, count: Int }

extension Engine {
    /// What goes over from a picture in the Trash to the one that is kept, so that undo can take it back.
    struct Carried: Codable { var albums: [Int64] = [], tags: [String] = [], favourite = false, rating = false, caption = false, edit = false }

    /// How many files a set of pictures is: a Live Photo has two.
    public static func files(_ ids: Set<Int64>, in s: Shelf) -> Int { ids.reduce(0) { $0 + (s.video[$1] == nil ? 1 : 2) } }

    /// Moves marked pictures of the review to the Trash. Each is checked right before, against one that stays.
    public func trash(_ marked: Set<Int64>, of groups: [Twins.Group], isCancelled: @Sendable () -> Bool = { false }, progress: (Int) -> Void = { _ in }) throws -> TrashReport {
        var report = TrashReport()
        report.batch = UUID().uuidString
        defer { arranged() }
        for (n, id) in groups.flatMap(\.ids).filter({ marked.contains($0) }).reduce(into: [Int64](), { if !$0.contains($1) { $0.append($1) } }).enumerated() {
            if isCancelled() { break }
            progress(n)
            let name = now.photo(id)?.name ?? ""
            do { report.files += try trashOne(id, marked, groups.filter { $0.ids.contains(id) }, &report); report.done += 1 } catch {
                report.failed.append(.init(name: name, reason: (Self.said(error) as? LocalizedError)?.errorDescription ?? error.localizedDescription))
                if error is Vanished { break }
            }
        }
        return report
    }
    /// The kept file went away together with the other one. Nothing more is touched.
    struct Vanished: Error, LocalizedError { let isBack: Bool; var errorDescription: String? { isBack ? "The kept file and this one were the same file, seen in two places. It was put back, and nothing more was moved." : "The kept file and this one were the same file, seen in two places. It is in the Trash now; please put it back from there. Nothing more was moved." } }

    private struct Checked { let photo: Photo, path: String, file: Walker.File, hash: Data }
    /// Opens a picture and reads all of it from the disk again.
    private func checked(_ id: Int64) throws -> Checked {
        let (p, r, path) = try current(id)
        return try within(1_800) {
            let f = try Walker.file(path, r, p.path)
            guard f.size == p.size, f.changed == p.changed else { throw Changed() }
            let h = try Walker.hash(f, fresh: true)
            if p.kind == .video { guard try Walker.sample(f) == p.print else { throw Changed() } } else { guard h == p.print else { throw Changed() } }
            return Checked(photo: p, path: Paths.join(path, p.path), file: f, hash: h)
        }
    }
    private func isStillThere(_ c: Checked) -> Bool {
        (try? within(30) { var s = stat(); return lstat(c.path, &s) == 0 && Int64(bitPattern: s.st_ino) == c.file.number && s.st_dev == c.file.facts.st_dev && s.st_size == c.file.size && Walker.moment(s.st_mtimespec) == c.file.changed }) == true
    }
    private static func isSameFile(_ a: Checked, _ b: Checked) -> Bool { a.path.utf8.elementsEqual(b.path.utf8) || a.file.number == b.file.number && a.file.facts.st_dev == b.file.facts.st_dev }

    private func trashOne(_ id: Int64, _ marked: Set<Int64>, _ groups: [Twins.Group], _ report: inout TrashReport) throws -> Int {
        let batch = report.batch
        guard !groups.isEmpty else { throw Trouble("It is not in a group of duplicates.") }
        let shelf = now, x = try checked(id)
        // Only what the user saw side by side counts, not what is in the files now
        guard groups.allSatisfy({ $0.prints[id] != nil && $0.prints[id] == x.photo.print }) else { throw Trouble("It was changed since the pictures were compared. Look again.") }
        var kept: [Checked] = [], reason: (any Error)?
        for g in groups {
            // In every group it is in, one has to stay, and that one has to be there right now
            var good: Checked?
            for k in g.ids where !marked.contains(k) && k != id {
                guard let p = g.prints[k], p == shelf.photo(k)?.print else { reason = Trouble("The one that stays was changed since the pictures were compared. Look again."); continue }
                if let have = kept.first(where: { $0.photo.id == k }) { good = have; break }
                do {
                    let c = try checked(k)
                    guard c.photo.print == p else { throw Trouble("The one that stays was changed since the pictures were compared. Look again.") }
                    if g.sort == .exact, c.hash != x.hash || c.file.size != x.file.size { throw Trouble("The copies are not equal any more.") }
                    if Self.isSameFile(c, x) { throw Trouble("The two are one file with two names. Moving one away would not free any space.") }
                    good = c
                    break
                } catch { reason = error }
            }
            guard let good else { throw reason.map { Trouble("No other one could be checked: " + ((Self.said($0) as? LocalizedError)?.errorDescription ?? $0.localizedDescription)) } ?? Trouble("One picture of the group has to stay.") }
            kept.append(good)
        }
        // The video of a Live Photo goes along, but only when an equal one stays
        var videos: [Checked] = [x]
        if let v = shelf.video[id] {
            let a = try checked(v)
            guard let k = kept.lazy.compactMap({ shelf.video[$0.photo.id] }).first, let b = try? checked(k), b.hash == a.hash, !Self.isSameFile(a, b) else { throw Trouble("Only this one has the Live video, so it stays.") }
            videos.append(a)
            kept.append(b)
        }
        let to = kept[0].photo.id
        var moved: [(Checked, String, Int64)] = []
        /// Puts back what went already. False when one of them did not come back.
        func back() -> Bool {
            var all = true
            for (c, now, row) in moved.reversed() {
                guard (try? Landing.rename(now, to: c.path)) != nil else { all = false; continue }
                try? change(quietly: true) { lib, s in try lib.db.run("delete from trash where id=?", [.int(row)]); if let n = s.index(c.photo.id) { s.photos[n].state = .there; s.photos[n].gone = 0; try lib.save(s.photos[n]) } }
            }
            return all
        }
        let lost = "It is in the Trash, but the app could not put it back. Please put it back from there."
        for c in videos {
            // Written down first: whatever happens, the library knows
            let row = try change(quietly: true) { lib, _ in try lib.db.run("insert into trash(batch, made, photo, path, number, print, kept) values(?,?,?,?,?,?,?)", [.text(batch), .int(Int64(Date.now.timeIntervalSince1970)), .int(c.photo.id), .text(c.path), .int(c.file.number), .blob(c.hash), .int(to)]); return lib.db.newRow }
            let place: String
            do {
                guard isStillThere(c) else { throw Changed() }
                let can = trash
                guard let p = try within(300, { try can.put(c.path) }) else { throw Trouble("macOS did not say where the file is now. Please look in the Trash.") }
                place = p
            } catch {
                // When it is not sure that the file stayed, the plan is kept, and the next start looks where the file is
                let isSlow = error is Silent
                if !isSlow, isStillThere(c) { try? change(quietly: true) { lib, _ in try lib.db.run("delete from trash where id=?", [.int(row)]) } }
                if !back() { throw Trouble(lost) }
                throw isSlow ? Trouble("macOS did not answer in time. The file may be in the Trash.") : error
            }
            // Is it the file that was checked?
            var s = stat()
            let isIt = lstat(place, &s) == 0 && s.st_size == c.file.size && Walker.moment(s.st_mtimespec) == c.file.changed && (shelf.folder(c.photo.folder)?.root.number == 0 || Int64(bitPattern: s.st_ino) == c.file.number)
            moved.append((c, place, row))
            do { try change(quietly: true) { lib, s in
                try lib.db.run("update trash set now=? where id=?", [.text(place), .int(row)])
                if let n = s.index(c.photo.id) { s.photos[n].state = .trashed; s.photos[n].gone = Int64(Date.now.timeIntervalSince1970); try lib.save(s.photos[n]) }
            } } catch { throw back() ? Trouble("The library could not write it down, so it was put back: \(error.localizedDescription)") : Trouble(lost) }
            if !isIt { throw back() ? Changed() : Trouble(lost) }
        }
        guard kept.allSatisfy(isStillThere) else { throw Vanished(isBack: back()) }
        do { try carry(from: id, to: to, exact: groups.contains { $0.sort == .exact && $0.ids.contains(to) }, moved[0].2) } catch { report.warnings.append("“\(x.photo.name)” is in the Trash, but its notes could not go over to the one that stays: \(error.localizedDescription)") }
        return moved.count
    }
    /// The notes go over to the kept picture, where it has none.
    func carry(from id: Int64, to: Int64, exact: Bool, _ row: Int64) throws {
        let hasEdit = try change(quietly: true) { lib, s in
            guard let a = s.index(id), let b = s.index(to) else { return false }
            var c = Carried()
            for n in s.albums.indices where s.albums[n].members.contains(id) && !s.albums[n].members.contains(to) {
                // At the same place in the album
                s.albums[n].members.insert(to, at: s.albums[n].members.firstIndex(of: id)!)
                try lib.set(members: s.albums[n].members, of: s.albums[n].id)
                c.albums.append(s.albums[n].id)
            }
            c.tags = (s.tags[id] ?? []).filter { !(s.tags[to] ?? []).contains($0) }
            if !c.tags.isEmpty { s.tags[to] = ((s.tags[to] ?? []) + c.tags).sorted(); try lib.set(tags: s.tags[to]!, of: to) }
            let x = s.photos[a]
            if x.favourite, !s.photos[b].favourite { s.photos[b].favourite = true; c.favourite = true }
            if x.rating > 0, s.photos[b].rating == 0 { s.photos[b].rating = x.rating; c.rating = true }
            if !x.caption.isEmpty, s.photos[b].caption.isEmpty { s.photos[b].caption = x.caption; c.caption = true }
            // An edit only fits equal contents
            if exact, x.edit != nil, s.photos[b].edit == nil { s.photos[b].edit = x.edit; c.edit = true }
            try lib.save(s.photos[b])
            try lib.db.run("update trash set carried=? where id=?", [.text(Library.json(c)), .int(row)])
            return c.edit
        }
        if hasEdit, let p = cache.preview(id) { try cache.whole { try $0.put(to, edited: p) } }
        try rename([to])
    }

    // MARK: Undo

    /// What can be put back, newest first.
    public func batches() throws -> [Batch] {
        try turn.withLock { guard library.db != nil else { return [] }; var out: [Batch] = []; try library.db.query("select batch, min(made), count(*) from trash where now is not null group by batch order by min(id) desc") { out.append(Batch(id: $0.text(0), made: Date(timeIntervalSince1970: $0.real(1)), count: Int($0.int(2)))) }; return out }
    }
    /// Puts a batch back under the old names. Nothing is overwritten.
    public func putBack(_ batch: String) throws -> TrashReport {
        struct Row { let id: Int64, photo: Int64; var path: String, now: String; let number: Int64, print: Data?, kept: Int64, carried: Carried }
        var rows: [Row] = [], report = TrashReport()
        report.batch = batch
        defer { arranged() }
        try turn.withLock { guard library.db != nil else { throw Trouble("The library is not open.") }; try library.db.query("select id, photo, path, now, number, print, kept, carried from trash where batch=? and now is not null order by id desc", [.text(batch)]) { r in
            rows.append(Row(id: r.int(0), photo: r.int(1), path: r.text(2), now: r.text(3), number: r.int(4), print: r.data(5), kept: r.int(6), carried: (try? JSONDecoder().decode(Carried.self, from: Data(r.text(7).utf8))) ?? Carried()))
        } }
        for old in rows {
            var r = old
            do {
                // The disk may have come back under another name
                if let (from, to) = try moved(r.photo, r.path) { r.now = Self.follow(r.now, from, to); r.path = Self.follow(r.path, from, to) }
                let r = r
                let (place, changed) = try within(300) { () -> (String, (Int64, Int64)) in
                    let f = Darwin.open(r.now, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    guard f >= 0 else { throw errno == ENOENT ? Trouble("It is not in the Trash any more.") : Trouble.system() }
                    var s = stat()
                    guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { close(f); throw Trouble("It is not in the Trash any more.") }
                    let file = Walker.File(f, s)
                    guard try Walker.hash(file) == r.print else { throw Trouble("Another file is in its place in the Trash.") }
                    try FileManager.default.createDirectory(atPath: Paths.folder(r.path), withIntermediateDirectories: true)
                    return (try Landing.rename(r.now, toFree: r.path), (Int64(bitPattern: s.st_ino), Walker.moment(s.st_mtimespec)))
                }
                try change(quietly: true) { lib, s in
                    if let n = s.index(r.photo) {
                        (s.photos[n].state, s.photos[n].gone) = (.there, 0)
                        if let f = s.folder(s.photos[n].folder), let root = lanes[f.id]?.path, Paths.isBeneath(place, root) { s.photos[n].path = Paths.rest(place, beneath: root); (s.photos[n].number, s.photos[n].changed) = changed } else { s.photos[n].state = .missing }
                        // A listing may have found it already
                        if s.photos[n].state == .there, let o = s.photos.firstIndex(where: { $0.id != r.photo && $0.state == .there && $0.folder == s.photos[n].folder && PathKey($0.path) == PathKey(s.photos[n].path) }) {
                            // Unless it is another picture that had the name and left again
                            if s.photos[o].print == r.print || s.photos[o].number == changed.0, !s.noted().contains(s.photos[o].id) { try lib.delete(photo: s.photos[o].id); s.photos.remove(at: o) } else { s.photos[o].state = .missing; s.photos[o].gone = Int64(Date.now.timeIntervalSince1970); try lib.save(s.photos[o]) }
                        }
                        if let n = s.index(r.photo) { try lib.save(s.photos[n]) }
                    }
                    if let k = s.index(r.kept) {
                        let c = r.carried, x = s.photo(r.photo)
                        for a in c.albums { if let n = s.albums.firstIndex(where: { $0.id == a }), s.albums[n].members.contains(r.photo) { s.albums[n].members.removeAll { $0 == r.kept }; try lib.set(members: s.albums[n].members, of: a) } }
                        if !c.tags.isEmpty { let t = (s.tags[r.kept] ?? []).filter { !c.tags.contains($0) }; s.tags[r.kept] = t.isEmpty ? nil : t; try lib.set(tags: t, of: r.kept) }
                        // Only what was not changed since
                        if c.favourite { s.photos[k].favourite = false }
                        if c.rating, s.photos[k].rating == x?.rating { s.photos[k].rating = 0 }
                        if c.caption, s.photos[k].caption == x?.caption { s.photos[k].caption = "" }
                        if c.edit, s.photos[k].edit == x?.edit { s.photos[k].edit = nil }
                        try lib.save(s.photos[k])
                    }
                    try lib.db.run("delete from trash where id=?", [.int(r.id)])
                }
                if r.carried.edit, now.photo(r.kept)?.edit == nil { try cache.whole { try $0.put(r.kept, edited: nil) } }
                try rename([r.kept])
                report.done += 1
            } catch { report.failed.append(.init(name: Paths.name(old.path), reason: (Self.said(error) as? LocalizedError)?.errorDescription ?? error.localizedDescription)) }
        }
        report.files = report.done
        return report
    }
    /// What the path of a picture's disk was and is now, when the two are not the same.
    private func moved(_ id: Int64, _ path: String) throws -> (String, String)? {
        guard let p = now.photo(id), now.folder(p.folder) != nil else { return nil }
        guard let root = turn.withLock({ lanes[p.folder]?.path }) else { throw Trouble("Its disk is not connected.") }
        return Self.change(path, Paths.join(root, p.path))
    }
    /// The differing beginnings of two paths that end alike.
    static func change(_ a: String, _ b: String) -> (String, String)? {
        var x = Paths.parts(a), y = Paths.parts(b)
        guard x != y else { return nil }
        while let l = x.last, l == y.last { x.removeLast(); y.removeLast() }
        // Another name in the same folder says nothing about the disk
        guard x.count < Paths.parts(a).count, !x.isEmpty, !y.isEmpty else { return nil }
        return ("/" + x.joined(separator: "/"), "/" + y.joined(separator: "/"))
    }
    static func follow(_ p: String, _ from: String, _ to: String) -> String { Paths.isBeneath(p, from) ? Paths.join(to, Paths.rest(p, beneath: from)) : p }
    /// Takes a batch off the list when its files are not in the Trash any more. The files are not touched.
    public func forget(batch: String) throws {
        try change(quietly: true) { lib, s in
            var all: [(id: Int64, kept: Int64)] = []
            try lib.db.query("select photo, kept from trash where batch=?", [.text(batch)]) { all.append(($0.int(0), $0.int(1))) }
            try lib.db.run("delete from trash where batch=?", [.text(batch)])
            for (id, kept) in all {
                guard let n = s.index(id), s.photos[n].state == .trashed else { continue }
                let x = s.photos[n], k = s.photo(kept)
                // Notes that did not go over stay, under Not Found
                if !x.caption.isEmpty && x.caption != k?.caption || x.rating > 0 && x.rating != k?.rating || x.edit != nil && x.edit != k?.edit 
                    || x.favourite && k?.favourite != true || !Set(s.tags[id] ?? []).isSubset(of: s.tags[kept] ?? [])
                    || s.albums.contains(where: { $0.members.contains(id) && !$0.members.contains(kept) }) || k == nil && s.noted().contains(id) {
                    s.photos[n].state = .missing; s.photos[n].gone = Int64(Date.now.timeIntervalSince1970); try lib.save(s.photos[n]); continue
                }
                try lib.delete(photo: id); s.photos.remove(at: n); s.tags[id] = nil; for a in s.albums.indices { s.albums[a].members.removeAll { $0 == id } }
            }
        }
    }
}
