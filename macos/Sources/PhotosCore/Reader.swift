import Darwin
import Foundation

/// What the app and its helper say to each other: a letter, a length, and that many bytes.
enum Wire {
    enum Job: String, Codable { case ready, look, video, study, show, make }
    struct Order: Codable { var job: Job, key = "", side = 0, edit: Edit? = nil, recipe: Recipe? = nil, path: String? = nil, isKept = false }
    static let end = UInt8(ascii: "E"), trouble = UInt8(ascii: "T"), notReady = UInt8(ascii: "N"), order = UInt8(ascii: "O"), data = UInt8(ascii: "D")
    static func head(_ kind: UInt8, _ count: Int) -> Data { var d = Data([kind]); for k in 0..<8 { d.append(UInt8(truncatingIfNeeded: count >> (8 * k))) }; return d }
    static func count(_ d: Data) -> Int { d.dropFirst().reversed().reduce(0) { $0 << 8 | Int($1) } }
}

/// The helper: the app started with `--reader`, locked in by macOS. It gets the contents of files through a pipe and gives back what is in them.
public enum Reader {
    public static let word = "--reader"
    static let helper = "NovrinPhotosReader"

    public static func serve() -> Never {
        let parent = getppid()
        // Ends with the app, also in the middle of a file
        let watch = Thread { while true { sleep(2); if getppid() != parent { _exit(0) } } }
        watch.stackSize = 1 << 19
        watch.start()
        // What frameworks print must not get into the answers
        let out = dup(STDOUT_FILENO)
        dup2(open("/dev/null", O_WRONLY), STDOUT_FILENO)
        dup2(open("/dev/null", O_WRONLY), STDERR_FILENO)
        func put(_ d: Data) { d.withUnsafeBytes { p in var at = 0; while at < p.count { let n = write(out, p.baseAddress! + at, p.count - at); if n <= 0 { if n < 0, errno == EINTR { continue }; _exit(0) }; at += n } } }
        func say(_ kind: UInt8, _ parts: Data...) { put(Wire.head(kind, parts.reduce(0) { $0 + $1.count })); for p in parts where !p.isEmpty { put(p) } }
        func take(_ want: UInt8) -> Data {
            func get(_ n: Int) -> Data { var d = Data(count: n), at = 0; while at < n { let k = d.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress! + at, n - at) }; if k < 0, errno == EINTR { continue }; if k <= 0 { _exit(0) }; at += k }; return d }
            let h = get(9)
            guard h[0] == want else { _exit(2) }
            return get(Wire.count(h))
        }
        while true {
            guard let o = try? JSONDecoder().decode(Wire.Order.self, from: take(Wire.order)) else { _exit(2) }
            let data = take(Wire.data)
            autoreleasepool {
                do {
                    switch o.job {
                    case .ready:
                        guard try !Looker.study(Samples.words, isSample: true).text.isEmpty else { throw NotReady() }
                        say(Wire.end)
                    case .look: say(Wire.end, try JSONEncoder().encode(Looker.look(data)))
                    case .video: say(Wire.end, try JSONEncoder().encode(Looker.video(o.path ?? "")))
                    case .study: say(Wire.end, try JSONEncoder().encode(Looker.study(data)))
                    case .show:
                        if o.isKept, !Looker.holds(o.key, o.side) { say(Wire.notReady); return }
                        let d = try Looker.show(data, key: o.key, side: o.side, edit: o.edit)
                        say(Wire.end, d.head, d.dots)
                    case .make: say(Wire.end, try Looker.make(data, edit: o.edit, o.recipe ?? Recipe()))
                    }
                } catch is NotReady { say(Wire.notReady) } catch { say(Wire.trouble, Data(((error as? Trouble)?.text ?? Reason.damaged).utf8)) }
            }
        }
    }
}

/// The packaged app has the helper as a second program in `Contents/Helpers`. Started from `Contents/MacOS` it would count as an app, and the recognition of macOS does not work for one that is locked in.
public func readerProgram(of app: Bundle = .main) -> URL {
    let own = app.bundleURL.appendingPathComponent("Contents/Helpers/\(Reader.helper)")
    return FileManager.default.isExecutableFile(atPath: own.path) ? own : app.executableURL!
}

/// The helper does not work; no file is to blame.
struct NoHelper: Error { var text = "The part of the app that reads pictures does not start. Quit the app and open it again. Your albums are not affected." }

/// Starts the helper, hands it one file at a time, and ends it when it hangs.
final class ReaderHost: @unchecked Sendable {
    struct Patience: Sendable { var look = 40.0, study = 90.0, show = 90.0, memory: UInt64 = 5 << 30 }
    /// The helper ended by itself or had to be ended.
    enum Fall: Error { case crashed, slow, memory }

    private let program: URL, quality: QualityOfService, patience: Patience
    private let turn = NSLock()
    private var process: Process?, input: Int32 = -1, output: Int32 = -1, jobs = 0
    /// What the helper keeps from the last large view.
    private var kept: (key: String, side: Int)?
    private let stopping = Flag()
    private(set) var starts = 0

    init(program: URL, quality: QualityOfService, patience: Patience = Patience()) { (self.program, self.quality, self.patience) = (program, quality, patience) }
    deinit { end() }

    private static let sandbox = "/usr/bin/sandbox-exec"
    /// Everything is allowed that macOS needs for its own frameworks; what could carry a picture away or change one is not.
    static func rules(program: String, caches: [String], mayPrepare: Bool, file: String?) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let own = caches.map { "(subpath \(q($0)))" }.joined()
        return """
        (version 1)(allow default)
        (deny network*)
        (deny file-write*)(allow file-write* (literal "/dev/null"))
        (deny file-read-data (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/private/var/tmp") (subpath "/Network") (subpath "/Library/Application Support") (subpath "/Library/Preferences") (subpath "/Applications") (subpath "/opt") (subpath "/usr/local") (subpath "/private/etc"))
        (allow file-read-data (literal \(q(program))) (literal \(q((program as NSString).deletingLastPathComponent))) \(own))
        \(file.map { "(allow file-read-data (literal \(q($0))))" } ?? "")
        \(mayPrepare ? "(allow file-write* \(own))" : "")
        (deny process-fork)(deny process-exec)(allow process-exec (literal \(q(program))))
        (deny user-preference-write)(deny user-preference-read)(deny distributed-notification-post)(deny authorization-right-obtain)(deny job-creation)
        (deny appleevent-send)(deny signal (target others))
        (deny mach-lookup (global-name-regex #"^com\\.apple\\.pasteboard") (global-name-regex #"^com\\.apple\\.coreservices\\.(launchservicesd|appleevents|quarantine)") (global-name "com.apple.nsurlsessiond") (global-name "com.apple.dnssd.service") (global-name-regex #"^com\\.apple\\.(SecurityServer|securityd|secd|security\\.|accountsd|cloudd|bird|CoreLocation|identityservicesd)") (global-name-regex #"^com\\.apple\\.(metadata|spotlight)"))
        """
    }

    private func start(mayPrepare: Bool, file: String?) throws {
        end()
        // As the lock compares it: Foundation would leave out /private
        guard let real = Paths.real(program.path) else { throw NoHelper(text: "The app was moved or deleted. Quit it and open it again.") }
        guard FileManager.default.isExecutableFile(atPath: Self.sandbox) else { throw NoHelper(text: "This macOS has no way to lock the reader in, so nothing is read.") }
        // macOS names the folder after the program
        let caches = [(Paths.real(NSHomeDirectory()) ?? NSHomeDirectory()) + "/Library/Caches/" + Paths.name(real)]
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: Self.sandbox)
        p.arguments = ["-p", Self.rules(program: real, caches: caches, mayPrepare: mayPrepare, file: file), real, Reader.word]
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = quality
        do { try p.run() } catch { throw NoHelper() }
        (input, output) = (dup(i.fileHandleForWriting.fileDescriptor), dup(o.fileHandleForReading.fileDescriptor))
        for f in [input, output] { _ = fcntl(f, F_SETFL, fcntl(f, F_GETFL) | O_NONBLOCK); _ = fcntl(f, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        try? i.fileHandleForWriting.close()
        try? o.fileHandleForReading.close()
        (process, jobs, kept) = (p, 0, nil)
        starts += 1
    }
    private func end() {
        if input >= 0 { close(input) }
        if output >= 0 { close(output) }
        (input, output, kept) = (-1, -1, nil)
        if let p = process, p.isRunning {
            kill(p.processIdentifier, SIGKILL)
            // One that waits for a dead server cannot be ended; it is left behind instead of waited for
            for _ in 0..<100 where p.isRunning { usleep(10_000) }
        }
        process = nil
    }
    /// Ends the helper, also in the middle of a file. The next file starts a new one.
    func stop() { stopping.set(true); turn.withLock { end() }; stopping.set(false) }

    private func memory() -> UInt64 {
        guard let p = process else { return 0 }
        var r = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p.processIdentifier, RUSAGE_INFO_V2, $0) } }
        return ok == 0 ? r.ri_phys_footprint : 0
    }

    /// One order and its answer.
    private func run(_ order: Wire.Order, _ data: () throws -> Data, whole: Double, most: Int, mayPrepare: Bool = false) throws -> Data {
        func isKept(_ o: Wire.Order) -> Bool { o.job == .show && kept.map { $0.key == o.key && $0.side >= o.side } == true }
        // Read before the lock is taken: a disk that does not answer must not keep `stop` waiting
        let hasIt = turn.withLock { process?.isRunning == true && isKept(order) }, read = hasIt ? nil : try data()
        return try turn.withLock {
            var o = order
            // A fresh helper now and then gives back what frameworks do not
            if process?.isRunning != true || mayPrepare || o.path != nil || jobs >= 500 || memory() > 1_500 << 20 { try start(mayPrepare: mayPrepare, file: o.path) }
            if isKept(o) { o.isKept = true }
            jobs += 1
            var isDone = false
            // Whatever goes wrong, the next file gets a new helper
            defer { if !isDone || mayPrepare || o.path != nil { end() } }
            let payload = o.isKept ? Data() : try { if let read { return read }; do { return try data() } catch { isDone = true; throw error } }()
            let begin = ProcessInfo.processInfo.systemUptime
            func wait(_ f: Int32, _ e: Int32) throws {
                while true {
                    if stopping.isSet { throw CancellationError() }
                    var p = pollfd(fd: f, events: Int16(e), revents: 0)
                    if poll(&p, 1, 50) > 0 { return }
                    if ProcessInfo.processInfo.systemUptime - begin > whole { throw Fall.slow }
                    if memory() > patience.memory { throw Fall.memory }
                }
            }
            func send(_ d: Data) throws {
                try d.withUnsafeBytes { p in
                    var at = 0
                    while at < p.count {
                        let n = write(input, p.baseAddress! + at, min(p.count - at, 1 << 20))
                        if n > 0 { at += n } else if errno == EAGAIN { try wait(input, POLLOUT) } else if errno != EINTR { throw Fall.crashed }
                    }
                }
            }
            func get(_ count: Int) throws -> Data {
                var d = Data(count: count), at = 0
                while at < count {
                    let n = d.withUnsafeMutableBytes { Darwin.read(output, $0.baseAddress! + at, count - at) }
                    if n > 0 { at += n } else if n < 0, errno == EAGAIN { try wait(output, POLLIN) } else if n == 0 || errno != EINTR { throw Fall.crashed }
                }
                return d
            }
            let text = try JSONEncoder().encode(o)
            try send(Wire.head(Wire.order, text.count) + text)
            try send(Wire.head(Wire.data, payload.count))
            try send(payload)
            let h = try get(9), n = Wire.count(h)
            guard n >= 0, n <= most else { throw Fall.crashed }
            let d = try get(n)
            switch h[0] {
            case Wire.trouble: isDone = true; throw Trouble(String(String(decoding: d, as: UTF8.self).prefix(300)))
            case Wire.notReady: throw NotReady()
            case Wire.end: isDone = true; if o.job == .show { kept = (o.key, o.side) }; return d
            default: throw Fall.crashed
            }
        }
    }

    func look(_ d: Data) throws -> Look { try good(run(.init(job: .look), { d }, whole: patience.look, most: 8 << 20)) }
    /// `path` is its real path; the helper started for it may read this one file.
    func video(_ path: String) throws -> Look { try good(run(.init(job: .video, path: path), { Data() }, whole: patience.look, most: 8 << 20)) }
    private func good(_ d: Data) throws -> Look {
        guard var l = try? JSONDecoder().decode(Look.self, from: d), l.width > 0, l.height > 0, l.width <= Limits.side, l.height <= Limits.side, l.preview.count < 2 << 20, (0...1e7).contains(l.duration), l.frames >= 0, l.marks.sharpness.isFinite, l.marks.detail.isFinite else { throw Fall.crashed }
        if let t = l.taken, !(-62_135_596_800...253_402_300_799).contains(t) { l.taken = nil }
        if let a = l.latitude, let b = l.longitude, (-90...90).contains(a), (-180...180).contains(b) {} else { (l.latitude, l.longitude) = (nil, nil) }
        if l.altitude?.isFinite == false { l.altitude = nil }
        return l
    }
    func study(_ d: Data) throws -> Seen {
        guard var s = try? JSONDecoder().decode(Seen.self, from: run(.init(job: .study), { d }, whole: patience.study, most: 4 << 20)) else { throw Fall.crashed }
        s.faces = min(10_000, max(0, s.faces))
        return s
    }
    /// `key` names the picture as it is now; the same one is not read and sent a second time.
    func show(key: String, side: Int, edit: Edit?, _ data: () throws -> Data) throws -> Drawing {
        let o = Wire.Order(job: .show, key: key, side: side, edit: edit)
        func once() throws -> Drawing { guard let p = Drawing(wire: try run(o, data, whole: patience.show, most: (Limits.view + 100_000) * 4 + 8)) else { throw Fall.crashed }; return p }
        // The helper had forgotten it: it gets the whole picture now
        do { return try once() } catch is NotReady { return try once() }
    }
    func make(_ d: Data, edit: Edit?, _ r: Recipe) throws -> Data { try run(.init(job: .make, edit: edit, recipe: r), { d }, whole: 300, most: 1 << 30) }
    /// Lets macOS get its recognition ready. Takes a minute or two the first time; the helper sees no file of the user.
    func prepare() throws { _ = try run(.init(job: .ready), { Data() }, whole: 900, most: 100, mayPrepare: true) }
}
