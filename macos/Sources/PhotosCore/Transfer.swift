import CryptoKit
import Darwin
import Foundation

/// What an import or export did.
public struct Transfer: Equatable, Sendable {
    public struct Failure: Equatable, Sendable { public let name: String, reason: String }
    /// Copied and compared with the original.
    public var copied = 0
    /// Equal ones that were in the library before.
    public var already = 0
    public var failed: [Failure] = []
    /// Files of other kinds, which were left alone.
    public var others = 0
    public var wasStopped = false
    /// Parts of the source that could not be opened.
    public var closed: [String] = []
    /// Parts of the source that are left out on purpose, such as hidden folders and libraries of other apps.
    public var skipped: [String] = []
    public init() {}
    /// Every picture and video of the source is accounted for.
    public var isComplete: Bool { failed.isEmpty && closed.isEmpty && skipped.isEmpty && !wasStopped }
}
public struct Progress: Equatable, Sendable { public var done = 0, all = 0, name = ""; public init() {} }

public enum DayFolders: String, CaseIterable, Sendable {
    case days, months, none
    public var title: String { switch self { case .days: "2026 / 2026-12-29"; case .months: "2026 / 2026-12"; case .none: "No folders" } }
    func parts(_ t: Int64) -> [String] {
        let d = Wall.day(t)
        switch self {
        case .days: return [String(format: "%04d", d.year), String(format: "%04d-%02d-%02d", d.year, d.month, d.day)]
        case .months: return [String(format: "%04d", d.year), String(format: "%04d-%02d", d.year, d.month)]
        case .none: return []
        }
    }
}

extension Engine {
    /// Copies everything from a folder or card into a picked folder. The source is only read.
    public func importAll(from source: URL, into folder: Int64, by days: DayFolders, isCancelled: @escaping @Sendable () -> Bool, progress: (Progress) -> Void) throws -> Transfer {
        let target: String = try turn.withLock {
            guard let f = shelf.folder(folder) else { throw Trouble("This folder is not in the library any more.") }
            guard let p = lanes[folder]?.path else { throw Trouble("The disk with “\(f.name)” is not connected.") }
            return p
        }
        let from = try within(30) { () -> Root in
            guard let real = Paths.real(source.path), let r = Walker.root(real) else { throw Trouble("This folder cannot be found.") }
            return r
        }
        for f in now.folders where Paths.isBeneath(from.path.lowercased(), f.root.path.lowercased()) || Paths.isBeneath(f.root.path.lowercased(), from.path.lowercased()) { throw Trouble("These pictures are in the library already, in “\(f.name)”.") }
        if let r = Rules.refusal(from.path, home: Paths.real(NSHomeDirectory()) ?? NSHomeDirectory()) { throw Trouble(r) }
        var out = Transfer(), p = Progress()
        let l: Walker.Listing
        do throws(Walker.Failure) { l = try Walker.list(from.path, from, isCancelled: isCancelled) } catch { throw Trouble(error.text) }
        if isCancelled() { out.wasStopped = true; return out }
        guard l.isWhole else { throw Trouble("There are more than a million files in this folder.") }
        (out.others, out.closed, out.skipped, p.all) = (l.others, l.closed, l.skipped, l.files.count)
        Landing.sweep(target)
        var equal: [Data: Bool] = [:], known: [Int64: [Int64]] = [:]
        let s = now
        for x in s.photos where x.state == .there && s.isReachable(x) { known[x.size, default: []].append(x.id) }
        for x in l.files {
            if isCancelled() { out.wasStopped = true; break }
            p.name = Paths.name(x.path)
            progress(p)
            do {
                if x.isInCloud { throw Trouble(Reason.cloud) }
                let file = try within(60) { try Walker.file(from.path, from, x.path) }
                guard file.size == x.size, file.changed == x.changed else { throw Changed() }
                guard file.size > 0 else { throw Trouble("The file is empty.") }
                let hash = try Walker.hash(file, isCancelled: isCancelled)
                if equal[hash] == true || isInLibrary(hash, known[x.size] ?? []) { equal[hash] = true; out.already += 1 } else {
                    // A smaller one may still fit
                    guard Landing.room(target) > x.size + 1 << 20 else { throw Trouble.system(ENOSPC) }
                    let taken = try day(of: file, x, from)
                    try within(7_200) {
                        var to = try Landing(target)
                        for part in days.parts(taken) { to = try to.below(part) }
                        _ = try to.put(Paths.name(x.path), moved: file.facts.st_mtimespec, hash: hash) { try Landing.copy(file, to: $0, isCancelled: isCancelled) }
                    }
                    equal[hash] = true
                    out.copied += 1
                }
            } catch is CancellationError { out.wasStopped = true; break } catch {
                out.failed.append(.init(name: x.path, reason: (Self.said(error) as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
            p.done += 1
        }
        p.name = ""
        progress(p)
        turn.withLock { lanes[folder]?.dirty = [""]; lanes[folder]?.after = .distantPast; turn.broadcast() }
        return out
    }
    /// Reads the file in the library again: that it was there once is not enough.
    private func isInLibrary(_ hash: Data, _ ids: [Int64]) -> Bool {
        ids.contains { id in
            guard let (p, r, path) = try? current(id), p.kind == .video || p.print == hash || p.print == nil else { return false }
            return (try? within(600) { try Walker.hash(Walker.file(path, r, p.path), fresh: true) }) == hash
        }
    }
    /// The day a file belongs to: as the camera wrote it, else the file's own date.
    private func day(of f: Walker.File, _ x: Found, _ r: Root) throws -> Int64 {
        let own = Wall.local(x.born > 0 ? min(x.born, x.changed / 1_000_000_000) : x.changed / 1_000_000_000)
        do {
            if Kind(name: x.path) == .video { return try maker.video(Paths.join(r.path, x.path)).taken ?? own }
            guard x.size <= Limits.bytes else { return own }
            return try maker.look(within(300) { try Walker.read(f) }).taken ?? own
        } catch let e as CancellationError { throw e } catch { return own }
    }

    /// Writes copies into a folder. The originals are only read.
    public func export(_ ids: [Int64], to folder: URL, _ recipe: Recipe, isCancelled: @escaping @Sendable () -> Bool = { false }, progress: (Progress) -> Void = { _ in }) throws -> Transfer {
        var out = Transfer(), p = Progress()
        p.all = ids.count
        let s = now
        let path = try within(30) { () -> String in guard let r = Paths.real(folder.path) else { throw Trouble("This folder cannot be found.") }; Landing.sweep(r); return r }
        for id in ids {
            if isCancelled() { out.wasStopped = true; break }
            p.name = s.photo(id)?.name ?? ""
            progress(p)
            do {
                for one in [id] + (recipe.format == .original ? [s.video[id]].compactMap(\.self) : []) {
                    let (x, r, root) = try current(one)
                    if recipe.format == .original || x.kind == .video {
                        try within(7_200) {
                            let f = try Walker.file(root, r, x.path)
                            guard f.size == x.size, f.changed == x.changed else { throw Changed() }
                            _ = try Landing(path).put(x.name, moved: f.facts.st_mtimespec) { try Landing.copy(f, to: $0, isCancelled: isCancelled) }
                        }
                    } else {
                        let d = try maker.make(Self.contents(x, r, root), edit: x.edit, recipe)
                        _ = try within(1_800) { try Landing(path).put(Paths.stem(x.path) + "." + recipe.format.ending, hash: nil) { try Landing.write(d, to: $0) } }
                    }
                }
                out.copied += 1
            } catch is CancellationError { out.wasStopped = true; break } catch { out.failed.append(.init(name: p.name, reason: (Self.said(error) as? LocalizedError)?.errorDescription ?? error.localizedDescription)) }
            p.done += 1
        }
        progress(p)
        return out
    }
    /// Ends what an import or export is doing at the moment.
    public func stopTransfer() { maker.stop() }
}
