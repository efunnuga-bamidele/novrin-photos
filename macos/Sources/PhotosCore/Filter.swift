import Foundation

/// A round piece of the earth.
public struct Area: Codable, Hashable, Sendable {
    public var latitude: Double, longitude: Double, metres: Double
    public func holds(_ a: Double, _ o: Double) -> Bool { Places.metres(latitude, longitude, a, o) <= metres }
}
public enum Faces: String, Codable, CaseIterable, Sendable { case none, one, two, more
    public var title: String { switch self { case .none: "No faces"; case .one: "One face"; case .two: "Two faces"; case .more: "Three or more faces" } }
}

/// One simple question that a picture answers with yes or no.
public enum Rule: Codable, Hashable, Sendable {
    case kind(Kind), favourite, rating(Int), folder(Int64), camera(String), tag(String), words(String)
    /// The first and the last day, both as `Wall` seconds; the last one counts in full.
    case taken(from: Int64?, to: Int64?)
    case lastDays(Int)
    case place(Bool), area(Area), faces(Faces), text, edited, live, inNoAlbum

    public func title(_ s: Shelf) -> String {
        func day(_ t: Int64) -> String { Wall.text(t, "dMMMy") }
        switch self {
        case .kind(let k): return k.title
        case .favourite: return "Favourites"
        case .rating(let n): return "\(n) stars or more"
        case .folder(let f): return "Folder \(s.folder(f)?.name ?? "that was taken out")"
        case .camera(let c): return c
        case .tag(let t): return "Tag \(t)"
        case .words(let w): return "“\(w)”"
        case .taken(let a?, let b?): return "\(day(a)) to \(day(b))"
        case .taken(let a?, nil): return "From \(day(a))"
        case .taken(nil, let b?): return "Until \(day(b))"
        case .taken: return "Any day"
        case .lastDays(let n): return "Last \(n) days"
        case .place(let yes): return yes ? "With a place" : "Without a place"
        case .area(let a): return Places.text(a.latitude, a.longitude)
        case .faces(let f): return f.title
        case .text: return "With words in it"
        case .edited: return "Edited"
        case .live: return "Live Photos"
        case .inNoAlbum: return "In no album"
        }
    }
}

public struct Filter: Codable, Hashable, Sendable {
    public var rules: [Rule] = []
    /// One of the rules is enough.
    public var isAny = false
    public init(_ rules: [Rule] = [], isAny: Bool = false) { (self.rules, self.isAny) = (rules, isAny) }

    /// What has to be asked of the word index before.
    var questions: Set<String> { Set(rules.compactMap { if case .words(let w) = $0 { return w }; return nil }) }
    var asksForText: Bool { rules.contains(.text) }

    /// The numbers from `ids` that fit, in the same order.
    func pick(_ ids: [Int64], in s: Shelf, words: [String: Set<Int64>], withText: Set<Int64> = []) -> [Int64] {
        if rules.isEmpty { return isAny ? [] : ids }
        let today = Wall.local(Int64(Date.now.timeIntervalSince1970)), sorted: Set<Int64> = rules.contains(.inNoAlbum) ? Set(s.albums.flatMap(\.members)) : []
        func fits(_ r: Rule, _ p: Photo) -> Bool {
            switch r {
            case .kind(let k): p.kind == k
            case .favourite: p.favourite
            case .rating(let n): p.rating >= n
            case .folder(let f): p.folder == f
            case .camera(let c): p.camera == c
            case .tag(let t): s.tags[p.id]?.contains(t) == true
            case .words(let w): words[w]?.contains(p.id) == true
            case .taken(let a, let b): p.taken >= a ?? .min && p.taken < b.map { $0 + 86_400 } ?? .max
            case .lastDays(let n): p.taken >= (today / 86_400 - Int64(max(1, n)) + 1) * 86_400
            case .place(let yes): (p.latitude != nil) == yes
            case .area(let a): p.place.map { a.holds($0.latitude, $0.longitude) } ?? false
            case .faces(let f): switch f { case .none: p.faces == 0; case .one: p.faces == 1; case .two: p.faces == 2; case .more: p.faces >= 3 }
            case .text: withText.contains(p.id)
            case .edited: p.edit != nil
            case .live: s.video[p.id] != nil
            case .inNoAlbum: !sorted.contains(p.id)
            }
        }
        return ids.filter { id in
            guard let p = s.photo(id) else { return false }
            return isAny ? rules.contains { fits($0, p) } : rules.allSatisfy { fits($0, p) }
        }
    }
}

/// Groups of pictures by where they were taken. Only numbers: names would need a network or a large download.
public enum Places {
    public struct Group: Identifiable, Equatable, Sendable {
        public let area: Area, ids: [Int64]
        public var id: String { "\(area.latitude),\(area.longitude)" }
    }
    static func metres(_ a: Double, _ o: Double, _ b: Double, _ p: Double) -> Double {
        let r = Double.pi / 180, x = sin((b - a) * r / 2), y = sin((p - o) * r / 2)
        return 12_742_000 * asin(min(1, (x * x + cos(a * r) * cos(b * r) * y * y).squareRoot()))
    }
    public static func text(_ a: Double, _ o: Double) -> String { String(format: "%.4f° %@, %.4f° %@", abs(a), a < 0 ? "S" : "N", abs(o), o < 0 ? "W" : "E") }
    /// Every picture of a group lies within `metres` of its first one. The largest groups come first.
    public static func groups(_ ids: [Int64], in s: Shelf, metres m: Double) -> [Group] {
        // Cells of that size, so that only neighbours are measured
        struct Cell: Hashable { var a: Int, o: Int }
        let step = m / 111_000
        func wide(_ a: Int) -> Double { step / max(0.01, cos(min(89, abs(Double(a) * step)) * .pi / 180)) }
        var cells: [Cell: [Int]] = [:], centres: [(Double, Double)] = [], members: [[Int64]] = []
        for id in ids {
            guard let p = s.photo(id)?.place else { continue }
            let a = Int((p.latitude / step).rounded(.down))
            var best: (Int, Double)?
            for x in (a - 1)...(a + 1) {
                let w = wide(x), o = Int((p.longitude / w).rounded(.down)), last = Int((180 / w).rounded(.down)), first = Int((-180 / w).rounded(.down))
                // Around the back of the earth the cells meet again
                for y in Set([o - 1, o, o + 1, o >= last - 1 ? first : o, o <= first + 1 ? last : o, o <= first + 1 ? last - 1 : o]) { for n in cells[Cell(a: x, o: y)] ?? [] {
                    let d = metres(centres[n].0, centres[n].1, p.latitude, p.longitude)
                    if d <= m, d < best?.1 ?? .infinity { best = (n, d) }
                } }
            }
            if let b = best { members[b.0].append(id) } else {
                cells[Cell(a: a, o: Int((p.longitude / wide(a)).rounded(.down))), default: []].append(centres.count)
                centres.append((p.latitude, p.longitude)); members.append([id])
            }
        }
        return zip(centres, members).map { Group(area: Area(latitude: $0.0, longitude: $0.1, metres: m), ids: $1) }.sorted { $0.ids.count > $1.ids.count }
    }
}
