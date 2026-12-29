import Foundation

/// What the user does to pictures. All of it stays in the library; no file is touched.
extension Engine {
    /// Favourite, rating, caption, hidden.
    public func note(_ ids: [Int64], _ body: (inout Photo) -> Void) throws {
        try change { lib, s in
            for id in ids {
                guard let n = s.index(id) else { continue }
                body(&s.photos[n])
                s.photos[n].rating = min(5, max(0, s.photos[n].rating))
                s.photos[n].caption = String(s.photos[n].caption.prefix(5_000))
                try lib.save(s.photos[n])
            }
        }
        try rename(ids)
    }
    public static func tidy(tag: String) -> String? {
        let t = String(tag.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
        return t.isEmpty ? nil : t
    }
    public func tag(_ ids: [Int64], add: [String] = [], remove: [String] = []) throws {
        try change { lib, s in
            // The same tag in other capitals is the same tag
            let known = s.allTags, new = add.compactMap(Self.tidy(tag:)).reduce(into: [String]()) { out, t in let x = (known + out).first { $0.caseInsensitiveCompare(t) == .orderedSame } ?? t; if !out.contains(x) { out.append(x) } }
            for id in ids where s.index(id) != nil {
                var t = (s.tags[id] ?? []).filter { !remove.contains($0) }
                for x in new where !t.contains(x) { t.append(x) }
                t.sort { $0.localizedStandardCompare($1) == .orderedAscending }
                try lib.set(tags: t, of: id)
                s.tags[id] = t.isEmpty ? nil : t
            }
        }
        try rename(ids)
    }
    /// The words a picture is found by.
    func rename(_ ids: [Int64]) throws {
        let s = now
        try cache.whole { c in for id in ids { if let p = s.photo(id) { try c.put(id, names: Cache.names(p, tags: s.tags[id] ?? [], folder: s.folder(p.folder)?.name ?? "")) } } }
    }

    // MARK: Albums

    private static func tidy(name: String) throws -> String { let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)); if n.isEmpty { throw Trouble("Please give the album a name.") }; return n }
    @discardableResult public func makeAlbum(_ name: String, _ ids: [Int64] = [], rules: Filter? = nil) throws -> Int64 {
        try change { lib, s in
            var a = try lib.add(album: Self.tidy(name: name), rules: rules)
            if rules == nil { a.members = Self.each(ids.filter { s.index($0) != nil }); try lib.set(members: a.members, of: a.id) }
            s.albums.append(a)
            return a.id
        }
    }
    private static func each(_ ids: [Int64]) -> [Int64] { var seen = Set<Int64>(); return ids.filter { seen.insert($0).inserted } }
    private func album(_ id: Int64, _ body: (Library, inout Album, Shelf) throws -> Void) throws {
        try change { lib, s in
            guard let n = s.albums.firstIndex(where: { $0.id == id }) else { throw Trouble("This album is not there any more.") }
            var a = s.albums[n]
            try body(lib, &a, s)
            s.albums[n] = a
        }
    }
    public func rename(album id: Int64, _ name: String) throws { try album(id) { lib, a, _ in a.name = try Self.tidy(name: name); try lib.save(a) } }
    public func set(rules: Filter, of id: Int64) throws { try album(id) { lib, a, _ in guard a.rules != nil else { throw Trouble("This album has no rules.") }; a.rules = rules; try lib.save(a) } }
    public func add(_ ids: [Int64], to id: Int64) throws { try album(id) { lib, a, s in guard a.rules == nil else { throw Trouble("A smart album fills itself.") }; a.members = Self.each(a.members + ids.filter { s.index($0) != nil }); try lib.set(members: a.members, of: id) } }
    public func remove(_ ids: [Int64], from id: Int64) throws { let out = Set(ids); try album(id) { lib, a, _ in a.members.removeAll { out.contains($0) }; try lib.set(members: a.members, of: id) } }
    /// Only the album. The pictures stay where they are.
    public func delete(album id: Int64) throws { try change { lib, s in try lib.delete(album: id); s.albums.removeAll { $0.id == id } } }

    /// Forgets pictures that were not found, with everything noted about them. Never one that is there.
    public func forget(_ ids: [Int64]) throws {
        let gone = try change { lib, s -> [Int64] in
            let out = ids.filter { s.photo($0)?.state == .missing }, d = Set(out)
            for id in out { try lib.delete(photo: id); s.tags[id] = nil }
            s.photos.removeAll { d.contains($0.id) }
            for n in s.albums.indices { s.albums[n].members.removeAll { d.contains($0) } }
            return out
        }
        try cache.whole { c in for id in gone { try c.delete(id) } }
    }

    // MARK: Edits

    /// Keeps an edit, or takes it away with nil. The original stays as it is.
    public func set(edit: Edit?, of id: Int64) throws {
        let e = edit.flatMap { $0.isNothing ? nil : $0.tidy }, (p, r, path) = try current(id)
        guard p.kind != .video else { throw Trouble("Videos cannot be edited.") }
        let small = try e.map { e in try Self.plain { try Self.small(editor.show(key: "\(id)-\(p.size)-\(p.changed)", side: Limits.preview, edit: e) { try Self.contents(p, r, path) }) } }
        try change { lib, s in
            guard let n = s.index(id) else { return }
            s.photos[n].edit = e
            try lib.save(s.photos[n])
        }
        try cache.whole { try $0.put(id, edited: small) }
    }

    // MARK: Taking everything along

    struct Noted: Codable {
        struct Item: Codable { var folder: String, path: String, bytes: Int64, sha256: String?, sample: String?, notFound: Bool?, favourite: Bool?, hidden: Bool?, rating: Int?, caption: String?, tags: [String]?, edit: Edit? }
        struct List: Codable { var name: String, rules: Filter?, pictures: [Int]? }
        var app = "Novrin Photos", version = 1, pictures: [Item] = [], albums: [List] = []
    }
    /// Everything the user made, as a file other programs can read.
    public func notes() throws -> Data {
        let s = now
        var out = Noted(), at: [Int64: Int] = [:]
        for id in s.noted().sorted() {
            guard let p = s.photo(id) else { continue }
            at[id] = out.pictures.count
            let print = p.print?.map { String(format: "%02x", $0) }.joined()
            out.pictures.append(.init(folder: s.folder(p.folder)?.root.path ?? "", path: p.path, bytes: p.size, sha256: p.kind == .video ? nil : print, sample: p.kind == .video ? print : nil, notFound: p.state == .there ? nil : true,
                                      favourite: p.favourite ? true : nil, hidden: p.hidden ? true : nil, rating: p.rating > 0 ? p.rating : nil, caption: p.caption.isEmpty ? nil : p.caption, tags: s.tags[id], edit: p.edit))
        }
        out.albums = s.albums.map { .init(name: $0.name, rules: $0.rules, pictures: $0.rules == nil ? $0.members.compactMap { at[$0] } : nil) }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(out)
    }
}
