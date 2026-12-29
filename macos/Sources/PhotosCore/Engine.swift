import CoreServices
import CryptoKit
import Foundation
import IOKit.ps

public struct Settings: Codable, Equatable, Sendable {
    /// Recognition waits while the Mac runs on battery. Previews do not.
    public var waitsOnBattery = true
    /// Look for words, things and faces at all.
    public var recognises = true
    public var slideSeconds = 4.0
    public init() {}
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        waitsOnBattery = try c.decodeIfPresent(Bool.self, forKey: .waitsOnBattery) ?? true
        recognises = try c.decodeIfPresent(Bool.self, forKey: .recognises) ?? true
        slideSeconds = min(60, max(1, try c.decodeIfPresent(Double.self, forKey: .slideSeconds) ?? 4))
    }
}

public struct Status: Equatable, Sendable {
    public enum Doing: Equatable, Sendable { case starting, resting, listing, looking, recognising, preparing, waiting(String) }
    public struct Line: Equatable, Identifiable, Sendable { public var folder: Folder, count = 0, open = 0, failed = 0, trouble: String?; public var isAway = false; public var id: Int64 { folder.id } }
    public var doing = Doing.starting, folders: [Line] = []
    /// Pictures and videos, how many wait for the first look, and how many for recognition.
    public var all = 0, toLook = 0, toStudy = 0
    public var trouble: String?, news: [String] = []
    /// The library cannot be used; nothing else works until this is settled.
    public var problem: LibraryProblem?
    public init() {}
}

/// Keeps the library in step with the picked folders, and does what the window asks for.
public final class Engine: @unchecked Sendable {
    public typealias Power = @Sendable () -> (isOnBattery: Bool, isSaving: Bool, isHot: Bool)
    public static let powerNow: Power = {
        let i = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), kind = i.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }, p = ProcessInfo.processInfo
        return (kind == kIOPSBatteryPowerValue, p.isLowPowerModeEnabled, p.thermalState == .serious || p.thermalState == .critical)
    }

    /// What is going on with one folder.
    struct Lane {
        /// Where it is now, or nil while it is away.
        var path: String?
        var trouble: String?
        /// Parts to be listed; "" is all of it.
        var dirty: Set<String> = [""], isListing = false, since = Date.distantPast, checked = Date.distantPast, after = Date.distantPast
        /// Listed at least once since the start.
        var isKnown = false
        var toLook: [Int64] = [], toStudy: [Int64] = [], busy = 0, silentUntil = Date.distantPast
    }
    struct Done { let id: Int64, size: Int64, changed: Int64; let result: Result<(print: Data, look: Look, edited: Data?), any Error> }
    struct Studied { let id: Int64, size: Int64, changed: Int64; let result: Result<Seen, any Error> }

    public let place: URL
    let library: Library, cache: Cache, trash: any TrashCan
    private let power: Power, lookers: [ReaderHost], studier: ReaderHost, viewer: ReaderHost, readier: ReaderHost
    let maker: ReaderHost, editor: ReaderHost
    /// Guards everything below and the library on the disk.
    let turn = NSCondition()
    var shelf = Shelf(), lanes: [Int64: Lane] = [:]
    var listed: [(Int64, Set<String>, Result<(String, Walker.Listing), Walker.Failure>)] = []
    private var settings = Settings(), done: [Done] = [], studied: [Studied] = []
    var isChanged = true
    private var isOpen = false, isStopped = false, trouble: String?, news: [String] = [], problem: LibraryProblem?
    private enum Recognition { case unknown, preparing, ready, failed(Date) }
    private static let unready = "macOS did not get its recognition ready. Words and things in pictures are tried again later; everything else works."
    private var misses = 0, recognition = Recognition.unknown, soundAfter = Date.distantPast
    private var looking = 0, studying = 0, own: UInt64?
    private var report: (@Sendable (Shelf?, Status) -> Void)?
    private var watcher: Watcher?, watched: [String] = [], lock: Int32 = -1
    private let ended = DispatchGroup()
    /// Shorter in tests.
    var calm = 0.5, check = 10.0, copyPause = 600.0
    /// Notes that did not go over before the app was ended: from, to, and the line about it.
    private var toCarry: [(Int64, Int64, Int64)] = []
    private var isCopyDue = true, copyTried = Date.distantPast

    public init(place: URL, program: URL, trash: any TrashCan = MacTrash(), power: @escaping Power = Engine.powerNow) {
        (self.place, self.power, self.trash) = (place, power, trash)
        library = Library(place)
        cache = Cache(place.appendingPathComponent("Cache.noindex", isDirectory: true))
        lookers = (0..<3).map { _ in ReaderHost(program: program, quality: .utility) }
        studier = ReaderHost(program: program, quality: .background)
        viewer = ReaderHost(program: program, quality: .userInitiated)
        editor = ReaderHost(program: program, quality: .userInitiated)
        maker = ReaderHost(program: program, quality: .userInitiated)
        readier = ReaderHost(program: program, quality: .utility)
    }

    // MARK: Starting and stopping

    /// False when another running app has this library. Before anything else.
    public func claim() throws -> Bool {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(place.path, 0o700)
        let f = open(place.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard f >= 0 else { throw Trouble.system() }
        // An app that is just quitting, or a helper that is just starting, holds it for a moment
        var tries = 0
        while flock(f, LOCK_EX | LOCK_NB) != 0 { tries += 1; if tries > 10 { close(f); return false }; usleep(50_000) }
        lock = f
        return true
    }
    /// Opens the library and begins to work. `report` gets the pictures when they changed, and always how things stand.
    public func start(_ report: @escaping @Sendable (Shelf?, Status) -> Void) {
        turn.withLock {
            self.report = report
            if let d = try? Data(contentsOf: settingsFile), let s = try? JSONDecoder().decode(Settings.self, from: d) { settings = s }
        }
        begin()
    }
    private func begin() {
        do {
            try turn.withLock {
                try library.open()
                let isEmpty = try cache.open()
                shelf = try library.load()
                try tidy(isEmpty)
                (problem, isOpen, isChanged) = (nil, true, true)
                var s = stat()
                own = lstat(Paths.real(place.path) ?? place.path, &s) == 0 ? s.st_ino : nil
                for f in shelf.folders { lanes[f.id] = Lane() }
                queue()
                shelf.arrange()
            }
        } catch {
            turn.withLock { problem = error as? LibraryProblem ?? .unusable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription); library.close(); cache.close() }
            tell()
            return
        }
        for (a, b, row) in toCarry { let s = now; try? carry(from: a, to: b, exact: s.photo(a)?.print != nil && s.photo(a)?.print == s.photo(b)?.print, row) }
        toCarry = []
        arranged()
        thread("keeper", .userInitiated) { [self] in keep() }
        for (n, h) in lookers.enumerated() { thread("look \(n)", .utility) { [self] in lookOn(h) } }
        thread("study", .background) { [self] in studyOn() }
    }
    private func thread(_ name: String, _ q: QualityOfService, _ body: @escaping @Sendable () -> Void) {
        ended.enter()
        let t = Thread { [ended] in body(); ended.leave() }
        t.name = "org.novrin.photos." + name
        t.stackSize = 4 << 20
        t.qualityOfService = q
        t.start()
    }
    public func stop() {
        turn.withLock { isStopped = true; report = nil; watcher = nil; turn.broadcast() }
        for h in lookers + [studier, viewer, editor, maker, readier] { h.stop() }
        _ = ended.wait(timeout: .now() + 5)
        turn.withLock { isOpen = false; library.close(); cache.close() }
        if lock >= 0 { close(lock); lock = -1 }
    }
    /// After the user decided what to do about a damaged library: a safety copy, or nil for an empty one.
    public func replace(with copy: String?) throws { 
        try turn.withLock { guard !isOpen, case .damaged = problem else { throw Trouble("The library is in use.") }; try library.replace(with: copy) }
        begin()
    }
    private var settingsFile: URL { place.appendingPathComponent("settings.json") }
    public var setting: Settings { turn.withLock { settings } }
    public func set(_ s: Settings) throws {
        let new = place.appendingPathComponent(".\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: new.path, contents: try JSONEncoder().encode(s), attributes: [.posixPermissions: 0o600]), Darwin.rename(new.path, settingsFile.path) == 0 else { throw Trouble("The settings could not be kept.") }
        turn.withLock { settings = s; turn.broadcast() }
        if !s.recognises { studier.stop() }
        tell()
    }
    /// An app that was ended between the plan and the Trash, or a Trash that did not answer: did the file go?
    private func finishPlans() throws {
        struct Plan { let id: Int64, photo: Int64, path: String, number: Int64, kept: Int64 }
        enum Fate { case stayed, unknown, at(String) }
        var plans: [Plan] = []
        try library.db.query("select id, photo, path, number, kept from trash where now is null") { plans.append(Plan(id: $0.int(0), photo: $0.int(1), path: $0.text(2), number: $0.int(3), kept: $0.int(4))) }
        let can = trash
        for p in plans {
            let fate = (try? within(5) { () -> Fate in
                var s = stat()
                let isTaken = lstat(p.path, &s) == 0
                if isTaken, Int64(bitPattern: s.st_ino) == p.number { return .stayed }
                guard isTaken || errno == ENOENT || errno == ENOTDIR else { return .unknown }
                // Not there, or another file has the name now
                var up = Paths.folder(p.path)
                while !up.isEmpty, lstat(up, &s) != 0 { up = Paths.folder(up) }
                // Its disk is not connected
                if up.isEmpty || up == "/Volumes" { return .unknown }
                let f = Darwin.open("/.vol/\(s.st_dev)/\(UInt64(bitPattern: p.number))", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                guard f >= 0 else { return errno == ENOENT ? .stayed : .unknown }
                defer { close(f) }
                var b = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
                guard fcntl(f, F_GETPATH, &b) == 0 else { return .stayed }
                let at = b.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                return can.holds(at) ? .at(at) : .stayed
            }) ?? .unknown
            switch fate {
            case .unknown: continue
            case .stayed: try library.db.run("delete from trash where id=?", [.int(p.id)])
            case .at(let place):
                try library.db.run("update trash set now=? where id=?", [.text(place), .int(p.id)])
                if let n = shelf.index(p.photo) { shelf.photos[n].state = .trashed; shelf.photos[n].gone = Int64(Date.now.timeIntervalSince1970); try library.save(shelf.photos[n]) }
                toCarry.append((p.photo, p.kept, p.id))
            }
        }
    }
    /// Once after opening: what crashes and old days left behind.
    private func tidy(_ cacheIsEmpty: Bool) throws {
        let now = Int64(Date.now.timeIntervalSince1970), noted = shelf.noted(), have = cacheIsEmpty ? [] : try cache.ids()
        var dead: [Int64] = [], again: [Int64] = []
        for p in shelf.photos {
            if p.state == .missing, !noted.contains(p.id), now - p.gone > 30 * 86_400 { dead.append(p.id) }
            else if p.look == .done, !have.contains(p.id) { again.append(p.id) }
        }
        try library.db.whole {
            try finishPlans()
            for id in dead { try library.db.run("delete from trash where photo=?", [.int(id)]); try library.delete(photo: id) }
            if cacheIsEmpty { try library.db.run("update photos set look=0, study=0, tries=0") } else { for id in again { try library.db.run("update photos set look=0, study=0, tries=0 where id=?", [.int(id)]) } }
        }
        let stray = have.subtracting(shelf.photos.map(\.id)).union(dead)
        if !stray.isEmpty { try cache.whole { c in for id in stray { try c.delete(id) } } }
        if !dead.isEmpty || !again.isEmpty || cacheIsEmpty { shelf = try library.load() }
    }
    /// Lines up everything that still has to be done.
    private func queue() {
        for id in lanes.keys { lanes[id]!.toLook = []; lanes[id]!.toStudy = [] }
        // The newest ones last, because they are taken from the end
        for p in shelf.photos.sorted(by: { $0.taken < $1.taken }) where p.state == .there {
            if p.look == .waiting { lanes[p.folder]?.toLook.append(p.id) } else if p.look == .done, p.study == .waiting { lanes[p.folder]?.toStudy.append(p.id) }
        }
    }

    // MARK: Folders

    static func canPick(_ url: URL) throws -> Root {
        guard let real = Paths.real(url.path) else { throw Trouble("The folder cannot be found.") }
        if let r = Rules.refusal(real, home: Paths.real(NSHomeDirectory()) ?? NSHomeDirectory()) { throw Trouble(r) }
        var s = stat()
        guard lstat(real, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, let r = Walker.root(real) else { throw Trouble("This is not a folder.") }
        return r
    }
    @discardableResult public func add(_ url: URL) throws -> Folder {
        let r = try within(20) { try Self.canPick(url) }
        if let mine = Paths.real(place.path), Paths.isBeneath(r.path, mine) { throw Trouble("This is the folder of Novrin Photos itself.") }
        return try change { lib, s in
            for f in s.folders {
                let a = f.root.path.lowercased(), b = r.path.lowercased()
                if a == b || Walker.isSame(f.root, r) { throw Trouble("“\(f.name)” is in the library already.") }
                if Paths.isBeneath(b, a) { throw Trouble("This folder lies inside “\(f.name)”, which is in the library already.") }
                if Paths.isBeneath(a, b) { throw Trouble("“\(f.name)” lies inside this folder and is in the library. Take it out first, then add this one.") }
            }
            let f = try lib.add(r)
            s.folders.append(f)
            return f
        } then: { [self] f in lanes[f.id] = Lane() }
    }
    /// The folder was moved by the user: it is looked for at another place, and keeps everything.
    public func move(_ id: Int64, to url: URL) throws {
        let r = try within(20) { try Self.canPick(url) }
        try change { lib, s in
            guard let n = s.folders.firstIndex(where: { $0.id == id }) else { return }
            if let o = s.folders.first(where: { $0.id != id && (Paths.isBeneath($0.root.path.lowercased(), r.path.lowercased()) || Paths.isBeneath(r.path.lowercased(), $0.root.path.lowercased())) }) { throw Trouble("This folder and “\(o.name)” lie inside each other.") }
            s.folders[n].root = r
            try lib.save(s.folders[n])
        } then: { [self] _ in lanes[id] = Lane(); queue() }
    }
    /// Takes a folder out. What the user noted about its pictures stays in the library as not found.
    public func remove(_ id: Int64) throws {
        var dead: [Int64] = []
        try change { lib, s in
            let noted = s.noted(), now = Int64(Date.now.timeIntervalSince1970)
            try lib.db.run("delete from folders where id=?", [.int(id)])
            s.folders.removeAll { $0.id == id }
            for n in s.photos.indices where s.photos[n].folder == id {
                if noted.contains(s.photos[n].id) || s.photos[n].state == .trashed { if s.photos[n].state == .there { s.photos[n].state = .missing; s.photos[n].gone = now; try lib.save(s.photos[n]) } }
                else { dead.append(s.photos[n].id); try lib.delete(photo: s.photos[n].id) }
            }
            let d = Set(dead)
            s.photos.removeAll { d.contains($0.id) }
        } then: { [self] _ in lanes[id] = nil }
        try cache.whole { c in for d in dead { try c.delete(d) } }
    }
    /// Looks at all folders now, for example after a disk was connected.
    public func lookAgain() { turn.withLock { for id in lanes.keys { lanes[id]!.checked = .distantPast; lanes[id]!.dirty = [""]; lanes[id]!.after = .distantPast; lanes[id]!.silentUntil = .distantPast }; turn.broadcast() } }
    /// The same, and tries once more what could not be read.
    public func tryAgain() {
        try? change { lib, s in
            for n in s.photos.indices where s.photos[n].state == .there && s.photos[n].look == .failed && s.photos[n].reason != Reason.cloud {
                (s.photos[n].look, s.photos[n].tries, s.photos[n].reason) = (.waiting, 0, nil)
                try lib.save(s.photos[n])
                lanes[s.photos[n].folder]?.toLook.append(s.photos[n].id)
            }
        }
        lookAgain()
    }
    public func disksChanged() { turn.withLock { for id in lanes.keys { lanes[id]!.checked = .distantPast }; turn.broadcast() } }
    public func forgetNews(_ n: Int) { turn.withLock { if news.indices.contains(n) { news.remove(at: n) } }; tell() }

    // MARK: The keeper: one thread that writes

    /// Changes the library: all of it on the disk and then in memory, or nothing.
    @discardableResult func change<T>(quietly: Bool = false, _ body: (Library, inout Shelf) throws -> T, then: ((T) -> Void)? = nil) throws -> T {
        let r = try turn.withLock {
            guard isOpen else { throw Trouble("The library is not open.") }
            var s = shelf
            let r = try library.db.whole { try body(library, &s) }
            shelf = s
            // In a long row of changes the keeper sorts and tells, twice a second
            if !quietly { shelf.arrange() }
            isChanged = true
            isCopyDue = true
            then?(r)
            turn.broadcast()
            return r
        }
        if !quietly { tell() }
        return r
    }

    /// After changes that were made quietly.
    func arranged() { turn.withLock { if isOpen { shelf.arrange(); isChanged = true } }; tell() }

    /// One copy for each day with changes, also when the app stays open for weeks. Called with `turn` held.
    private func copyIfDue() {
        guard isCopyDue, Date.now.timeIntervalSince(copyTried) > copyPause else { return }
        copyTried = .now
        // Nothing in it yet that could be lost
        if shelf.folders.isEmpty, shelf.photos.isEmpty, shelf.albums.isEmpty { return }
        do { if try library.keepCopy() { isCopyDue = false } } catch {
            let t = "Today’s safety copy of your library could not be made: \(error.localizedDescription)"
            if !news.contains(t) { news.append(t) }
        }
    }
    private func keep() {
        var told = Date.distantPast
        while true {
            turn.lock()
            if isStopped { turn.unlock(); return }
            let (l, d, s) = (listed, done, studied)
            (listed, done, studied) = ([], [], [])
            do {
                for x in l { try take(x.0, x.1, x.2) }
                if !d.isEmpty { try take(d) }
                if !s.isEmpty { try take(s) }
                if !(l.isEmpty && d.isEmpty && s.isEmpty) { trouble = nil }
            } catch {
                trouble = "The library cannot be written at the moment: \(error.localizedDescription)"
                // Also those whose turn did not come
                for x in l { lanes[x.0]?.isListing = false }
                // Nothing is lost: what is in the queues is found again by listing
                if let fresh = try? library.load() { let away = shelf.away; shelf = fresh; shelf.away = away; for id in lanes.keys { lanes[id]!.dirty = [""]; lanes[id]!.after = .now + 15 }; queue(); isChanged = true }
            }
            copyIfDue()
            startListings()
            let isDue = isChanged && Date.now.timeIntervalSince(told) > calm
            if isDue { shelf.arrange() }
            turn.unlock()
            if isDue || Date.now.timeIntervalSince(told) > 1 { tell(); told = .now }
            turn.lock()
            if !isStopped, listed.isEmpty { turn.wait(until: .now + (done.isEmpty && studied.isEmpty ? 0.3 : 0.1)) }
            turn.unlock()
        }
    }
    /// Without the parts that lie in another one: listed twice, a new file would come twice.
    static func tops(_ all: Set<String>) -> Set<String> { all.filter { a in !all.contains { $0 != a && Paths.isBeneath(a, $0) } } }
    private func startListings() {
        let now = Date.now
        for (id, l) in lanes where !l.isListing && now >= l.after {
            guard let f = shelf.folder(id) else { continue }
            let isDue = !l.dirty.isEmpty && (l.path != nil || !l.isKnown)
            guard isDue || now.timeIntervalSince(l.checked) > check else { continue }
            let parts = l.path == nil ? [""] : Self.tops(l.dirty), own = own
            (lanes[id]!.isListing, lanes[id]!.since, lanes[id]!.checked) = (true, now, now)
            if isDue || l.path == nil { lanes[id]!.dirty = [] }
            let (root, wasThere) = (f.root, l.path != nil)
            // A thread for each folder: one on a server that does not answer holds up only itself
            let t = Thread { [weak self] in
                let r: Result<(String, Walker.Listing), Walker.Failure>
                if let p = Walker.locate(root) {
                    if wasThere, !isDue { r = .success((p, Walker.Listing(isWhole: false))) } else {
                        do throws(Walker.Failure) {
                            var all = Walker.Listing()
                            for s in parts { let x = try Walker.list(p, root, start: s, own: own, isCancelled: { [weak self] in self?.turn.withLock { self!.isStopped } ?? true }); all.files += x.files; all.closed += x.closed; all.isWhole = all.isWhole && x.isWhole }
                            r = .success((p, all))
                        } catch { r = .failure(error) }
                    }
                } else {
                    let f = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), code = errno
                    if f >= 0 { close(f) }
                    r = .failure(f >= 0 ? .replaced : code == EPERM || code == EACCES ? .forbidden : .away)
                }
                guard let self else { return }
                turn.withLock { listed.append((id, isDue || !wasThere ? parts : [], r)); turn.broadcast() }
            }
            t.stackSize = 8 << 20
            t.qualityOfService = .utility
            t.start()
        }
        watch()
    }
    /// What a listing says about a folder. Called with `turn` held.
    private func take(_ id: Int64, _ parts: Set<String>, _ r: Result<(String, Walker.Listing), Walker.Failure>) throws {
        guard lanes[id] != nil, let n = shelf.folders.firstIndex(where: { $0.id == id }) else { return }
        lanes[id]!.isListing = false
        lanes[id]!.checked = .now
        lanes[id]!.isKnown = true
        switch r {
        case .failure(let f):
            if lanes[id]!.trouble != f.text || !shelf.away.contains(id) { isChanged = true }
            lanes[id]!.path = nil
            lanes[id]!.trouble = f.text
            lanes[id]!.dirty = [""]
            shelf.away.insert(id)
        case .success(let (path, listing)):
            if shelf.away.remove(id) != nil { isChanged = true }
            lanes[id]!.path = path
            lanes[id]!.trouble = nil
            if shelf.folders[n].root.path != path { shelf.folders[n].root.path = path; try library.db.whole { try library.save(shelf.folders[n]) }; isChanged = true }
            if parts.isEmpty { return }
            if !listing.isWhole { lanes[id]!.trouble = "There are more than a million files in this folder. Only the first ones are shown." }
            else if !listing.closed.isEmpty { lanes[id]!.trouble = listing.closed.count == 1 ? "“\(Paths.name(listing.closed[0]).isEmpty ? shelf.folders[n].name : Paths.name(listing.closed[0]))” in it could not be opened." : "\(listing.closed.count) folders in it could not be opened." }
            try reconcile(id, parts, listing)
        }
    }
    private func reconcile(_ folder: Int64, _ parts: Set<String>, _ l: Walker.Listing) throws {
        var s = shelf, known: [PathKey: Int] = [:]
        for (n, p) in s.photos.enumerated() where p.folder == folder && p.state == .there { known[PathKey(p.path)] = n }
        var new: [Found] = [], fresh = Set<PathKey>(), met = Set<Int>(), redo: [Int64] = [], changed = false
        let now = Int64(Date.now.timeIntervalSince1970), lasting = s.folder(folder)?.root.number != 0
        try library.db.whole {
            if lasting { changed = try shuffle(l.files, &known, &s) }
            for x in l.files {
                guard let n = known[PathKey(x.path)] else { if fresh.insert(PathKey(x.path)).inserted { new.append(x) }; continue }
                met.insert(n)
                let p = s.photos[n]
                if p.size != x.size || p.changed != x.changed {
                    (s.photos[n].size, s.photos[n].changed, s.photos[n].number, s.photos[n].look, s.photos[n].study, s.photos[n].tries, s.photos[n].reason) = (x.size, x.changed, x.number, .waiting, .waiting, 0, nil)
                    redo.append(p.id)
                } else if p.number != x.number { s.photos[n].number = x.number } else if p.look == .failed, p.reason == Reason.cloud ? !x.isInCloud : parts.contains("") && (p.reason == Reason.disk || p.reason == Reason.forbidden) { s.photos[n].look = .waiting; s.photos[n].reason = nil; redo.append(p.id) } else { continue }
                try library.save(s.photos[n])
                changed = true
            }
            // Not there any more, as far as the listing can tell
            let gone = !l.isWhole ? [] : known.filter { k, n in !met.contains(n) && parts.contains { Paths.isBeneath(k.path, $0) } && !l.closed.contains { Paths.isBeneath(k.path, $0) } }.map(\.value)
            var left = Set(gone)
            if lasting, !gone.isEmpty, !new.isEmpty {
                // Moved or renamed on the same disk
                var by: [Int64: [Int]] = [:]
                for n in gone { by[s.photos[n].number, default: []].append(n) }
                new = try new.filter { x in
                    guard let c = by[x.number]?.filter({ left.contains($0) && s.photos[$0].size == x.size && s.photos[$0].changed == x.changed }), c.count == 1 else { return true }
                    s.photos[c[0]].path = x.path
                    try library.save(s.photos[c[0]])
                    left.remove(c[0])
                    changed = true
                    return false
                }
            }
            for n in left { s.photos[n].state = .missing; s.photos[n].gone = now; try library.save(s.photos[n]); changed = true }
            for x in new {
                var p = try library.add(folder: folder, x, kind: Kind(name: x.path) ?? .picture)
                if x.isInCloud { p.look = .failed; p.reason = Reason.cloud; try library.save(p) } else { redo.append(p.id) }
                s.photos.append(p)
                changed = true
            }
            // Another picture with the same contents takes the place of a missing one
            let noted = left.isEmpty ? [] : s.noted()
            for id in left.map({ s.photos[$0].id }) where noted.contains(id) { try adopt(missing: id, noted, &s) }
        }
        guard changed else { return }
        shelf = s
        isChanged = true
        // The newest last, because they are taken from the end. One that is in the line twice is only looked at once
        lanes[folder]!.toLook += redo.compactMap { shelf.photo($0) }.sorted { $0.taken < $1.taken }.map(\.id)
        turn.broadcast()
    }
    /// Files that changed names with each other, or whose old name another file has now. The disk's numbers tell which is which.
    private func shuffle(_ files: [Found], _ known: inout [PathKey: Int], _ s: inout Shelf) throws -> Bool {
        var lost: [Int64: Int] = [:]
        for x in files { if let n = known[PathKey(x.path)], s.photos[n].number != x.number, s.photos[n].size != x.size || s.photos[n].changed != x.changed { lost[s.photos[n].number] = n } }
        if lost.isEmpty { return false }
        var moves: [(Int, Found)] = []
        for x in files { if let n = lost[x.number], s.photos[n].size == x.size, s.photos[n].changed == x.changed { moves.append((n, x)); lost[x.number] = nil } }
        if moves.isEmpty { return false }
        let goes = Set(moves.map(\.0)), now = Int64(Date.now.timeIntervalSince1970)
        for (n, x) in moves {
            // Whoever had the new name before and does not go anywhere is not found any more
            if let o = known[PathKey(x.path)], !goes.contains(o) { known[PathKey(x.path)] = nil; s.photos[o].state = .missing; s.photos[o].gone = now; try library.save(s.photos[o]) }
            known[PathKey(s.photos[n].path)] = nil
            // Two rows cannot have one place, not even for a moment
            s.photos[n].state = .missing
            try library.save(s.photos[n])
        }
        for (n, x) in moves { s.photos[n].state = .there; s.photos[n].path = x.path; try library.save(s.photos[n]); known[PathKey(x.path)] = n }
        return true
    }
    /// The file of `id` is gone; when an untouched picture with equal contents is there, the notes go on with that one.
    private func adopt(missing id: Int64, _ noted: Set<Int64>, _ s: inout Shelf) throws {
        guard let m = s.index(id), let print = s.photos[m].print, s.photos[m].look == .done else { return }
        let o = s.photos[m]
        guard let n = s.photos.firstIndex(where: { $0.state == .there && $0.id != id && $0.print == print && $0.size == o.size && $0.look == .done && !noted.contains($0.id) && s.still[$0.id] == nil }) else { return }
        let x = s.photos[n]
        try library.delete(photo: x.id)
        (s.photos[m].folder, s.photos[m].path, s.photos[m].changed, s.photos[m].number, s.photos[m].state, s.photos[m].gone) = (x.folder, x.path, x.changed, x.number, .there, 0)
        try library.save(s.photos[m])
        s.photos.remove(at: n)
    }

    /// First looks that came in. Called with `turn` held.
    private func take(_ all: [Done]) throws {
        var s = shelf, previews: [(Int64, Look, Data?)] = [], dead: [Int64] = [], fresh: [(Int64, Int64)] = [], names: [Int64] = [], back: [(Int64, Int64)] = [], again: [(Int64, Int64)] = []
        var noted = s.noted()
        try library.db.whole {
            for d in all {
                guard var n = s.index(d.id), s.photos[n].state == .there, s.photos[n].size == d.size, s.photos[n].changed == d.changed else { continue }
                switch d.result {
                case .success(let r):
                    let was = s.photos[n]
                    // Rule 4 of "Known again": other contents under the same name
                    if let old = was.print, old != r.print, noted.contains(was.id), !isSame(was, r.look) {
                        s.photos[n].state = .missing
                        s.photos[n].gone = Int64(Date.now.timeIntervalSince1970)
                        s.photos[n].look = .done
                        try library.save(s.photos[n])
                        s.photos.append(try library.add(folder: was.folder, Found(path: was.path, size: was.size, changed: was.changed, number: was.number), kind: was.kind))
                        n = s.photos.count - 1
                    }
                    var p = s.photos[n]
                    let l = r.look
                    (p.kind, p.width, p.height, p.frames, p.camera, p.lens, p.exposure) = (l.kind, l.width, l.height, l.frames, l.camera, l.lens, l.exposure)
                    (p.latitude, p.longitude, p.altitude, p.duration, p.pair, p.print) = (l.latitude, l.longitude, l.altitude, l.duration, l.pair, r.print)
                    if let t = l.taken { (p.taken, p.isFileDate) = (t, false) } else if !p.isFileDate { (p.taken, p.isFileDate) = (Wall.local(p.changed / 1_000_000_000), true) }
                    (p.look, p.study, p.reason, p.tries, p.faces) = (.done, .waiting, nil, 0, -1)
                    // Rule 3: it is one that was missed
                    if !noted.contains(p.id), let m = s.photos.indices.filter({ m in
                        let o = s.photos[m]
                        return o.print == p.print && o.size == p.size && o.id != p.id && (o.state == .missing && noted.contains(o.id) || o.state == .trashed && o.folder == p.folder && o.path == p.path && o.number == p.number)
                    }).max(by: { (s.photos[$0].name == p.name ? 1 : 0) < (s.photos[$1].name == p.name ? 1 : 0) }) {
                        var o = s.photos[m]
                        if o.state == .trashed { try library.db.run("delete from trash where photo=?", [.int(o.id)]) }
                        (o.folder, o.path, o.size, o.changed, o.number, o.state, o.gone, o.look, o.study, o.reason) = (p.folder, p.path, p.size, p.changed, p.number, .there, 0, .done, .waiting, nil)
                        try library.delete(photo: p.id)
                        try library.save(o)
                        // Its edit was not known when the file was looked at, so the small preview is made once more
                        if o.edit != nil, r.edited == nil { o.look = .waiting; try library.save(o); again.append((o.folder, o.id)) }
                        s.photos[m] = o
                        s.photos.removeAll { $0.id == p.id }
                        dead.append(p.id)
                        noted.insert(o.id)
                        p = o
                    } else { try library.save(p); s.photos[s.index(p.id)!] = p }
                    // The old one may be here already, under the name it has now
                    if was.id != d.id || s.photo(was.id)?.state == .missing, p.id != was.id { noted.remove(p.id); try adopt(missing: was.id, noted, &s) }
                    previews.append((p.id, l, r.edited))
                    names.append(p.id)
                    fresh.append((p.folder, p.id))
                case .failure(let e):
                    switch e {
                    case is Changed: lanes[s.photos[n].folder]?.dirty.insert(Paths.folder(s.photos[n].path)); lanes[s.photos[n].folder]?.after = .now + 1; continue
                    case is CancellationError, is Silent, is NoHelper, is Gone: back.append((s.photos[n].folder, d.id)); continue
                    case is ReaderHost.Fall:
                        s.photos[n].tries += 1
                        if s.photos[n].tries < 2 { back.append((s.photos[n].folder, d.id)) } else { s.photos[n].look = .failed; s.photos[n].reason = Reason.reader }
                    default: s.photos[n].look = .failed; s.photos[n].reason = (e as? Trouble)?.text ?? Reason.damaged
                    }
                    try library.save(s.photos[n])
                }
            }
        }
        shelf = s
        isChanged = true
        for (f, id) in fresh { lanes[f]?.toStudy.append(id) }
        for (f, id) in back + again { lanes[f]?.toLook.insert(id, at: 0) }
        try cache.whole { c in
            for d in dead { try c.delete(d) }
            for (id, l, edited) in previews { try c.put(id, preview: l.preview, l.marks); if let edited { try c.put(id, edited: edited) } }
            for id in names { if let p = s.photo(id) { try c.put(id, names: Cache.names(p, tags: s.tags[id] ?? [], folder: s.folder(p.folder)?.name ?? "")) } }
        }
    }
    /// Whether changed contents still show the same picture.
    private func isSame(_ p: Photo, _ l: Look) -> Bool {
        if !p.isFileDate, let t = l.taken { return t == p.taken && p.camera == l.camera }
        guard let old = cache.marks(p.id) else { return false }
        return Likeness.isAlike(old, l.marks) || old.grey == l.marks.grey
    }
    private func take(_ all: [Studied]) throws {
        var s = shelf, seen: [(Int64, Seen)] = [], back: [(Int64, Int64)] = []
        try library.db.whole {
            for d in all {
                guard let n = s.index(d.id), s.photos[n].state == .there, s.photos[n].size == d.size, s.photos[n].changed == d.changed, s.photos[n].look == .done else { continue }
                switch d.result {
                case .success(let r): s.photos[n].study = .done; s.photos[n].faces = r.faces; s.photos[n].tries = 0; seen.append((d.id, r))
                case .failure(let e):
                    if e is Changed { lanes[s.photos[n].folder]?.dirty.insert(Paths.folder(s.photos[n].path)); continue }
                    if e is CancellationError || e is Silent || e is Gone || e is NoHelper || e is NotReady { back.append((s.photos[n].folder, d.id)); continue }
                    s.photos[n].tries += 1
                    if e is ReaderHost.Fall, s.photos[n].tries < 2 { back.append((s.photos[n].folder, d.id)) } else { s.photos[n].study = .failed }
                }
                try library.save(s.photos[n])
            }
        }
        shelf = s
        isChanged = true
        for (f, id) in back { lanes[f]?.toStudy.insert(id, at: 0) }
        try cache.whole { c in for (id, x) in seen { try c.put(id, x) } }
    }

    // MARK: Changes in the folders

    private func watch() {
        let paths = lanes.values.compactMap(\.path).sorted()
        guard paths != watched else { return }
        watched = paths
        watcher = paths.isEmpty ? nil : Watcher(paths) { [weak self] all in self?.noticed(all) }
    }
    private func noticed(_ all: [String]) {
        turn.withLock {
            for (id, l) in lanes {
                guard let root = l.path else { continue }
                for p in all where Paths.isBeneath(p, root) {
                    let below = p.utf8.count == root.utf8.count ? "" : Paths.rest(p, beneath: root)
                    if Paths.parts(below).contains(where: Rules.isRefused(folder:)) { continue }
                    lanes[id]!.dirty.insert(below)
                }
                if lanes[id]!.dirty.count > 40 || lanes[id]!.dirty.contains("") { lanes[id]!.dirty = lanes[id]!.dirty.isEmpty ? [] : [""] }
                if !lanes[id]!.dirty.isEmpty { lanes[id]!.after = max(lanes[id]!.after, .now + calm) }
            }
            turn.broadcast()
        }
    }

    // MARK: Looking at pictures

    /// The next picture from a folder whose disk answers. No more than two at a time from one, so that a slow disk leaves room.
    private func next(study: Bool) -> (Photo, Root, String)? {
        for (id, l) in lanes.sorted(by: { $0.value.busy < $1.value.busy }) where l.path != nil && l.busy < 2 && Date.now >= l.silentUntil {
            while let x = study ? lanes[id]!.toStudy.popLast() : lanes[id]!.toLook.popLast() {
                guard let p = shelf.photo(x), p.state == .there, p.folder == id, study ? p.look == .done && p.study == .waiting : p.look == .waiting, let f = shelf.folder(id) else { continue }
                lanes[id]!.busy += 1
                return (p, f.root, l.path!)
            }
        }
        return nil
    }
    /// When a file could not be read: is its folder still there? If not, the file gets no blame.
    private func judged<T>(_ r: Result<T, any Error>, _ root: Root, _ path: String) -> Result<T, any Error> {
        guard case .failure(let e) = r, e is Trouble || e is ReaderHost.Fall else { return r }
        return (try? within(10) { Walker.root(path).map { Walker.isSame($0, root) } ?? false }) == true ? r : .failure(Gone(text: Walker.Failure.away.text))
    }
    private func finished(_ folder: Int64, _ e: (any Error)?) {
        lanes[folder]?.busy -= 1
        if e is Gone { lanes[folder]?.silentUntil = .now + 2; lanes[folder]?.checked = .distantPast }
        if e is Silent { lanes[folder]?.silentUntil = .now + 120; lanes[folder]?.trouble = Reason.slow }
        if e is NoHelper { soundAfter = .now + 30; trouble = (e as! NoHelper).text }
    }
    /// Opens a file that is still as it was listed, and reads it.
    static func contents(_ p: Photo, _ r: Root, _ path: String) throws -> Data {
        try within(60) { let f = try Walker.file(path, r, p.path); guard f.size == p.size, f.changed == p.changed else { throw Changed() }; return try Walker.read(f) }
    }
    private func lookOn(_ host: ReaderHost) {
        while true {
            turn.lock()
            var job: (Photo, Root, String)?
            while !isStopped { if Date.now >= soundAfter, let j = next(study: false) { job = j; break }; turn.wait(until: .now + 2) }
            guard let (p, r, path) = job else { turn.unlock(); return }
            looking += 1
            turn.unlock()
            let result: Result<(print: Data, look: Look, edited: Data?), any Error> = autoreleasepool { Result {
                do {
                    if Kind(name: p.path) == .video {
                        let (print, real) = try within(60) { () -> (Data, String) in
                            let f = try Walker.file(path, r, p.path)
                            guard f.size == p.size, f.changed == p.changed else { throw Changed() }
                            var b = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
                            guard fcntl(f.fd, F_GETPATH, &b) == 0 else { throw Trouble.system() }
                            return (try Walker.sample(f), b.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
                        }
                        return (print, try host.video(real), nil)
                    }
                    let d = try Self.contents(p, r, path), l = try host.look(d)
                    var edited: Data?
                    if let e = p.edit { edited = try? Self.small(host.show(key: UUID().uuidString, side: Limits.preview, edit: e) { d }) }
                    return (Data(SHA256.hash(data: d)), l, edited)
                } catch let e as ReaderHost.Fall {
                    // The file only gets the blame when the helper is well with an invented one
                    if (try? host.look(Samples.tiny)) == nil { throw NoHelper() }
                    throw e
                }
            } }
            let sure = judged(result, r, path)
            turn.withLock {
                looking -= 1
                done.append(Done(id: p.id, size: p.size, changed: p.changed, result: sure))
                if case .failure(let e) = sure { finished(p.folder, e) } else { finished(p.folder, nil) }
                turn.broadcast()
            }
        }
    }
    /// A preview made by the app itself from bare dots.
    static func small(_ d: Drawing) throws -> Data { guard let i = d.image else { throw Trouble(Reason.damaged) }; return try Looker.jpeg(i, side: Limits.preview) }

    /// Why recognition waits, or nil.
    private func pause() -> String? {
        if !settings.recognises { return "" }
        let p = power()
        if p.isHot { return "Recognition waits until the Mac has cooled down" }
        if settings.waitsOnBattery, p.isOnBattery || p.isSaving { return "Recognition waits until the Mac is plugged in" }
        return nil
    }
    private func studyOn() {
        while true {
            turn.lock()
            var job: (Photo, Root, String)?
            while !isStopped {
                // Previews first: they are what the user sees
                let isFree = !lanes.values.contains { $0.path != nil && !$0.toLook.isEmpty && Date.now >= $0.silentUntil }
                if isFree, Date.now >= soundAfter, lanes.values.contains(where: { $0.path != nil && !$0.toStudy.isEmpty }), pause() == nil {
                    var isReady = false
                    switch recognition {
                    case .ready: isReady = true
                    case .failed(let d): if Date.now > d { recognition = .unknown }
                    case .preparing: break
                    case .unknown:
                        recognition = .preparing
                        turn.unlock()
                        let ok = (try? studier.ready()) != nil || (try? readier.prepare()) != nil && (try? studier.ready()) != nil
                        turn.lock()
                        // It fails when several new copies of the app begin at once, so once more after a minute
                        misses = ok ? 0 : misses + 1
                        recognition = ok ? .ready : .failed(.now + (misses < 2 ? 60 : 600))
                        if misses > 1 { trouble = Self.unready } else if ok, trouble == Self.unready { trouble = nil }
                        isReady = ok
                    }
                    if isReady, !isStopped, let j = next(study: true) { job = j; break }
                }
                if isStopped { break }
                turn.wait(until: .now + 2)
            }
            guard let (p, r, path) = job, !isStopped else { turn.unlock(); return }
            studying += 1
            turn.unlock()
            let result: Result<Seen, any Error> = autoreleasepool { Result {
                if p.kind == .video { guard let d = cache.preview(p.id, original: true) else { return Seen() }; return try studier.study(d) }
                return try studier.study(Self.contents(p, r, path))
            } }
            let sure = judged(result, r, path)
            turn.withLock {
                studying -= 1
                studied.append(Studied(id: p.id, size: p.size, changed: p.changed, result: sure))
                if case .failure(let e) = sure { finished(p.folder, e); if e is NotReady { recognition = .unknown } } else { finished(p.folder, nil) }
                turn.broadcast()
            }
        }
    }

    // MARK: Telling

    func tell() {
        turn.lock()
        guard let report else { turn.unlock(); return }
        let s = isChanged ? shelf : nil
        isChanged = false
        let status = statusNow()
        // Under the lock, so that an older state never comes last. `report` only hands it on
        report(s, status)
        turn.unlock()
    }
    private func statusNow() -> Status {
        var s = Status()
        (s.trouble, s.news, s.problem) = (trouble, news, problem)
        guard isOpen else { return s }
        var counts: [Int64: (Int, Int, Int)] = [:]
        for p in shelf.photos where p.state == .there { var c = counts[p.folder] ?? (0, 0, 0); c.0 += 1; if p.look == .waiting { c.1 += 1 } else if p.look == .failed { c.2 += 1 } else if p.study == .waiting { s.toStudy += 1 }; counts[p.folder] = c }
        s.folders = shelf.folders.map { f in
            let c = counts[f.id] ?? (0, 0, 0), l = lanes[f.id] ?? Lane()
            return Status.Line(folder: f, count: c.0, open: c.1, failed: c.2, trouble: l.trouble ?? (l.isListing && Date.now.timeIntervalSince(l.since) > 30 ? Reason.slow : nil), isAway: l.isKnown && l.path == nil)
        }
        s.all = s.folders.reduce(0) { $0 + $1.count }
        s.toLook = s.folders.reduce(0) { $0 + $1.open }
        let isListing = lanes.values.contains { !$0.isKnown || $0.isListing && !$0.dirty.isEmpty }, canLook = lanes.values.contains { $0.path != nil && !$0.toLook.isEmpty }, canStudy = lanes.values.contains { $0.path != nil && !$0.toStudy.isEmpty }
        if looking > 0 || canLook || !done.isEmpty { s.doing = .looking } else if isListing { s.doing = .listing } else if studying > 0 || canStudy {
            if case .preparing = recognition { s.doing = .preparing } else if let p = pause() { s.doing = p.isEmpty ? .resting : .waiting(p) } else if case .failed = recognition { s.doing = .waiting("Recognition could not start; it is tried again soon") } else { s.doing = .recognising }
        } else { s.doing = .resting }
        return s
    }
    /// The pictures as they are now, for tests and work that is not in the window.
    var now: Shelf { turn.withLock { shelf } }
    var statusForTests: Status { turn.withLock { statusNow() } }

    // MARK: What the window asks for

    public func preview(_ id: Int64) -> Data? { cache.preview(id) }
    public func seen(_ id: Int64) -> Seen? { cache.seen(id) }
    public var cacheSize: Int { cache.size }
    /// Numbers that fit, in the order of `ids`.
    public func pick(_ f: Filter, from ids: [Int64], in s: Shelf) throws -> [Int64] {
        var words: [String: Set<Int64>] = [:]
        for q in f.questions { words[q] = try cache.search(q) ?? [] }
        return f.pick(ids, in: s, words: words, withText: f.asksForText ? try cache.withText() : [])
    }
    /// The file of a picture, when it is still the one the library knows.
    func current(_ id: Int64) throws -> (Photo, Root, String) {
        try turn.withLock {
            guard let p = shelf.photo(id), let f = shelf.folder(p.folder) else { throw Trouble("This picture is not in a folder of the library any more.") }
            guard p.state == .there else { throw Trouble("The file was not found any more.") }
            guard let path = lanes[p.folder]?.path else { throw Trouble("The disk with “\(f.name)” is not connected.") }
            return (p, f.root, path)
        }
    }
    static func said(_ e: any Error) -> any Error {
        switch e {
        case is Changed: Trouble("The file was changed or moved. It is looked at again in a moment.")
        case is Silent: Trouble(Reason.slow)
        case is ReaderHost.Fall, is NotReady: Trouble("macOS could not open this picture.")
        case let e as NoHelper: Trouble(e.text)
        default: e
        }
    }
    static func plain<T>(_ body: () throws -> T) throws -> T { do { return try body() } catch { throw said(error) } }
    /// A large view, as bare dots. `edit` nil shows the original.
    public func view(_ id: Int64, side: Int, edit: Edit?, forEditor: Bool = false) throws -> Drawing {
        let (p, r, path) = try current(id)
        return try Self.plain { try (forEditor ? editor : viewer).show(key: "\(id)-\(p.size)-\(p.changed)", side: min(Limits.side, max(16, side)), edit: edit) { try Self.contents(p, r, path) } }
    }
    /// Where the file is, for playing, showing in the Finder or opening in another app.
    public func url(_ id: Int64) throws -> URL {
        let (p, r, path) = try current(id)
        return try Self.plain { try within(15) { let f = try Walker.file(path, r, p.path); guard f.size == p.size, f.changed == p.changed else { throw Changed() }; return URL(fileURLWithPath: Paths.join(path, p.path)) } }
    }
}

extension ReaderHost {
    func ready() throws { guard !(try study(Samples.words)).text.isEmpty else { throw NotReady() } }
}

/// Tells which folders changed.
final class Watcher {
    private var stream: FSEventStreamRef?
    private final class Body { let go: ([String]) -> Void; init(_ g: @escaping ([String]) -> Void) { go = g } }
    init?(_ paths: [String], _ go: @escaping @Sendable ([String]) -> Void) {
        var c = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Body(go)).toOpaque(), retain: nil, release: { Unmanaged<Body>.fromOpaque($0!).release() }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, paths, _, _ in
            let p = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            Unmanaged<Body>.fromOpaque(info!).takeUnretainedValue().go((0..<count).map { n in let s = String(cString: p[n]); return s.utf8.count > 1 && s.utf8.last == 47 ? String(s.dropLast()) : s })
        }, &c, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "org.novrin.photos.watch", qos: .utility))
        guard FSEventStreamStart(stream) else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); return nil }
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }
}
