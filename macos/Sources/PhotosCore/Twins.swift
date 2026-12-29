import CoreGraphics
import Foundation
import ImageIO

/// Groups of pictures that are there more than once.
public struct Twins: Equatable, Sendable {
    public enum Sort: Int, Codable, CaseIterable, Sendable {
        /// Equal in every byte; the same picture saved another way; shots that look much the same.
        case exact, saved, similar
        public var title: String { switch self { case .exact: "Exact copies"; case .saved: "Same picture, saved differently"; case .similar: "Similar shots" } }
    }
    public struct Group: Equatable, Identifiable, Sendable {
        public let sort: Sort
        /// The first one is the one suggested to keep.
        public let ids: [Int64]
        /// Why that one.
        public let why: String
        public var id: String { "\(sort.rawValue)-\(ids[0])" }
        /// What each of them held when they were compared. The review is only about these contents.
        public let prints: [Int64: Data]
        public init(sort: Sort, ids: [Int64], why: String, prints: [Int64: Data] = [:]) { (self.sort, self.ids, self.why, self.prints) = (sort, ids, why, prints) }
        /// Whether all are there, with the contents that were compared.
        public func isFresh(in s: Shelf) -> Bool { ids.allSatisfy { id in s.photo(id).map { $0.state == .there && $0.print != nil && $0.print == prints[id] } ?? false } }
        /// The same group without some of its pictures.
        public func only(_ left: [Int64]) -> Group { Group(sort: sort, ids: left, why: left.first == ids.first ? why : "", prints: prints) }
    }
    public var groups: [Group] = []
    /// There were too many to compare them all.
    public var isCut = false
    public init() {}

    /// Copies often carry these in their names.
    static func looksLikeCopy(_ name: String) -> Bool {
        let s = Paths.stem(name).lowercased()
        if s.contains("copy") || s.contains("kopie") || s.contains("copie") || s.contains("copia") { return true }
        // `IMG_1 (2)`, `IMG_1 2`
        return s.range(of: #"(\(\d{1,3}\)| \d{1,2})$"#, options: .regularExpression) != nil
    }
    private static func date(_ p: Photo) -> Int64 { p.changed }

    /// Which exact copy to keep, best first.
    static func rankExact(_ ids: [Int64], _ s: Shelf, _ noted: Set<Int64>) -> ([Int64], String) {
        let all = ids.compactMap { s.photo($0) }
        func key(_ p: Photo) -> [Int64] { [s.video[p.id] == nil ? 1 : 0, noted.contains(p.id) ? 0 : 1, looksLikeCopy(p.name) ? 1 : 0, p.changed, Int64(p.path.utf8.count), p.id] }
        let sorted = all.map { ($0, key($0)) }.sorted { $0.1.lexicographicallyPrecedes($1.1) }, a = sorted[0].1, b = sorted[1].1
        let why = a[0] != b[0] ? "It has the Live video" : a[1] != b[1] ? "You made notes about it" : a[2] != b[2] ? "Its name is not that of a copy" : a[3] != b[3] ? "Its file is older" : "They are equal; any one will do"
        return (sorted.map(\.0.id), why)
    }
    /// Dots and crispness together, so that neither an enlarged nor a blurred picture wins.
    static func score(_ p: Photo, _ m: Marks) -> Double { log(Double(max(1, p.width * p.height))) / 2 + log(max(1e-4, m.sharpness)) / 2 }

    /// Finds the groups among the pictures of the grid. Hidden ones are left out: the review would show them.
    static func find(_ s: Shelf, marks: [Int64: Marks], text: (Int64) -> Set<String>, preview: (Int64) -> Data?, isCancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) -> Twins {
        var out = Twins()
        let noted = s.noted(), all = s.order.compactMap { s.photo($0) }.filter { !$0.hidden && $0.look == .done && s.isReachable($0) }
        struct Same: Hashable { let print: Data, size: Int64 }
        var by: [Same: [Int64]] = [:]
        for p in all { if let x = p.print { by[Same(print: x, size: p.size), default: []].append(p.id) } }
        var rest = Set<Int64>()
        for ids in by.values where ids.count > 1 {
            let (sorted, why) = rankExact(ids, s, noted)
            out.groups.append(Group(sort: .exact, ids: sorted, why: why))
            rest.formUnion(sorted.dropFirst())
        }
        out.groups.sort { $0.ids[0] > $1.ids[0] }

        // One of each content, the best first: whoever leads a group is the one suggested to keep, and all in it are alike to that one
        struct One { let p: Photo, m: Marks, loved: Bool, score: Double, shape: Double }
        var ones = all.compactMap { p -> One? in
            guard p.kind != .video, !rest.contains(p.id), let m = marks[p.id], m.isUsable else { return nil }
            return One(p: p, m: m, loved: p.favourite || p.rating > 0, score: score(p, m), shape: Double(p.width) / Double(max(1, p.height)))
        }
        ones.sort { $0.loved != $1.loved ? $0.loved : $0.score != $1.score ? $0.score > $1.score : $0.p.id < $1.p.id }
        let n = ones.count, patterns = ones.map(\.m.pattern), steps = ones.map(\.m.steps)
        var isTaken = [Bool](repeating: false, count: n), fine: [Int64: [Float]?] = [:], tries = 0, alike: [Group] = []
        func detail(_ id: Int64) -> [Float]? { if let f = fine[id] { return f }; let f = preview(id).flatMap(Self.detail); fine[id] = f; return f }
        for i in 0..<n {
            if i % 256 == 0 { if isCancelled() { return out }; progress(Double(i) / Double(n)) }
            if isTaken[i] { continue }
            var near: [Int] = []
            let a = patterns[i], b = steps[i]
            patterns.withUnsafeBufferPointer { x in steps.withUnsafeBufferPointer { y in
                for j in (i + 1)..<max(i + 1, n) where (x[j] ^ a).nonzeroBitCount <= Likeness.patternMost && (y[j] ^ b).nonzeroBitCount <= Likeness.stepsMost { near.append(j) }
            } }
            if near.isEmpty { continue }
            var saved: [Int64] = [], similar: [Int64] = []
            for j in near where !isTaken[j] {
                tries += 1
                if tries > 5_000_000 { out.isCut = true; break }
                let p = ones[i].p, q = ones[j].p
                guard abs(ones[i].shape / ones[j].shape - 1) <= Likeness.shapeMost, !isOneShot(p, q), Likeness.isAlike(ones[i].m, ones[j].m) else { continue }
                // The fine lines tell a page of text from another, which the miniature cannot
                let c = detail(p.id).flatMap { x in detail(q.id).map { Self.match(x, $0) } } ?? 0
                let a = text(p.id), b = text(q.id), isOther = differ(a, b)
                // Two filled in copies of one form have the same lines, but not the same words or numbers
                if c >= 0.6, !isOther, numbers(a) == numbers(b) { saved.append(q.id); isTaken[j] = true } else if c >= 0.6 || !isOther { similar.append(q.id); isTaken[j] = true }
            }
            let p = ones[i].p
            func why(_ others: [Int64]) -> String {
                if ones[i].loved, others.contains(where: { o in s.photo(o).map { !$0.favourite && $0.rating == 0 } ?? false }) { return "You marked it as a good one" }
                let best = others.compactMap { s.photo($0) }, dots = best.map { $0.width * $0.height }.max() ?? 0, crisp = others.compactMap { marks[$0]?.sharpness }.max() ?? 0
                let large = p.width * p.height > dots, sharp = ones[i].m.sharpness > crisp * 1.05
                return large && sharp ? "It is the largest and the sharpest" : large ? "It is the largest" : sharp ? "It is the sharpest" : "Size and sharpness together are best"
            }
            if !saved.isEmpty { alike.append(Group(sort: .saved, ids: [p.id] + saved, why: why(saved))) }
            if !similar.isEmpty { alike.append(Group(sort: .similar, ids: [p.id] + similar, why: why(similar))) }
            if out.isCut { break }
        }
        out.groups += alike.filter { $0.sort == .saved } + alike.filter { $0.sort == .similar }
        out.groups = out.groups.map { g in Group(sort: g.sort, ids: g.ids, why: g.why, prints: Dictionary(uniqueKeysWithValues: g.ids.compactMap { id in s.photo(id)?.print.map { (id, $0) } })) }
        progress(1)
        return out
    }
    /// The RAW file and the JPEG a camera wrote for one shot belong together.
    static func isOneShot(_ a: Photo, _ b: Photo) -> Bool { (a.kind == .raw) != (b.kind == .raw) && a.folder == b.folder && Paths.folder(a.path) == Paths.folder(b.path) && Paths.stem(a.path).lowercased() == Paths.stem(b.path).lowercased() }
    /// Two screens or pages with other words on them.
    static func differ(_ a: Set<String>, _ b: Set<String>) -> Bool { a.count + b.count >= 6 && Double(a.intersection(b).count) < 0.7 * Double(a.union(b).count) }

    static func numbers(_ a: Set<String>) -> Set<String> { a.filter { $0.contains(where: \.isNumber) } }

    /// The fine lines of a preview: 128 × 128 without what is coarse.
    static func detail(_ d: Data) -> [Float]? {
        // Made by the app itself, so it may be unpacked here
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil), let g = Likeness.small(i, 128, 128, grey: true) else { return nil }
        var sums = [Int](repeating: 0, count: 129 * 129)
        for y in 0..<128 { var row = 0; for x in 0..<128 { row += Int(g[y * 128 + x]); sums[(y + 1) * 129 + x + 1] = sums[y * 129 + x + 1] + row } }
        var out = [Float](repeating: 0, count: 128 * 128)
        for y in 0..<128 { for x in 0..<128 {
            let a = max(0, x - 4), b = min(128, x + 5), c = max(0, y - 4), e = min(128, y + 5)
            let mean = Float(sums[e * 129 + b] - sums[c * 129 + b] - sums[e * 129 + a] + sums[c * 129 + a]) / Float((b - a) * (e - c))
            out[y * 128 + x] = Float(g[y * 128 + x]) - mean
        } }
        return out
    }
    static func match(_ a: [Float], _ b: [Float]) -> Double {
        var aa: Float = 0, bb: Float = 0, ab: Float = 0
        for n in 0..<min(a.count, b.count) { aa += a[n] * a[n]; bb += b[n] * b[n]; ab += a[n] * b[n] }
        // Nothing fine in either of them: the coarse comparison has to do
        if aa < 16_384 * 0.25, bb < 16_384 * 0.25 { return 1 }
        return aa > 0 && bb > 0 ? Double(ab / (aa * bb).squareRoot()) : 0
    }
}

extension Engine {
    /// Takes seconds with many pictures; not for the main thread.
    public func twins(isCancelled: @Sendable () -> Bool, progress: (Double) -> Void) throws -> Twins {
        let s = now
        return Twins.find(s, marks: try cache.allMarks(), text: { [cache] in Set((cache.seen($0)?.text ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }, preview: { [cache] in cache.preview($0, original: true) }, isCancelled: isCancelled, progress: progress)
    }
    public func sharpness(_ id: Int64) -> Double? { cache.marks(id)?.sharpness }
}
