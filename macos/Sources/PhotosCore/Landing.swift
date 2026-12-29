import CryptoKit
import Darwin
import Foundation

/// The one way a file of the app gets into a folder of the user: under a temporary name, checked, and then a name that is free.
final class Landing {
    static let prefix = ".novrin-photos-", suffix = ".partial"
    private let folder: Int32
    init(_ path: String) throws {
        folder = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw Trouble.system() }
    }
    private init(_ fd: Int32) { folder = fd }
    deinit { close(folder) }

    /// A folder below, made when it is missing. Never through a link.
    func below(_ name: String) throws -> Landing {
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(47) else { throw Trouble("This folder name cannot be used.") }
        if mkdirat(folder, name, 0o755) != 0, errno != EEXIST { throw Trouble.system() }
        let f = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { throw errno == ENOTDIR || errno == ELOOP ? Trouble("“\(name)” in the folder is not a folder.") : Trouble.system() }
        return Landing(f)
    }
    /// `write` fills the file. It is sent to the disk, read back from it and compared, and only then gets its name. Returns the name.
    func put(_ name: String, moved: timespec? = nil, hash: Data? = nil, write: (Int32) throws -> Data) throws -> String {
        let part = Self.prefix + UUID().uuidString + Self.suffix
        let f = openat(folder, part, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard f >= 0 else { throw Trouble.system() }
        var isPlaced = false
        defer { close(f); if !isPlaced { unlinkat(folder, part, 0) } }
        let want = try write(f)
        if let hash, hash != want { throw Changed() }
        guard fcntl(f, F_FULLFSYNC) == 0 || fsync(f) == 0 else { throw Trouble.system() }
        if var t = moved.map({ [$0, $0] }) { futimens(f, &t) }
        var s = stat()
        guard fstat(f, &s) == 0 else { throw Trouble.system() }
        // Opened anew and past the memory of macOS: from the disk
        let g = openat(folder, part, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard g >= 0 else { throw Trouble.system() }
        guard try Walker.hash(Walker.File(g, s), fresh: true) == want else { throw Trouble("The disk did not keep what was written.") }
        let got = try Self.free(name) { n in try Self.claim(folder, part, n) }
        isPlaced = true
        fsync(folder)
        return got
    }
    /// The bytes of a file as they are. Gives back what they were.
    static func copy(_ from: Walker.File, to: Int32, isCancelled: () -> Bool = { false }, _ step: (Int) -> Void = { _ in }) throws -> Data {
        try Walker.hash(from, isCancelled: isCancelled) { b in
            var at = 0
            while at < b.count { let n = Darwin.write(to, b.baseAddress! + at, b.count - at); if n < 0, errno == EINTR { continue }; if n <= 0 { throw Trouble.system() }; at += n }
            step(b.count)
        }
    }
    static func write(_ d: Data, to f: Int32) throws -> Data {
        try d.withUnsafeBytes { b in var at = 0; while at < b.count { let n = Darwin.write(f, b.baseAddress! + at, min(b.count - at, 8 << 20)); if n < 0, errno == EINTR { continue }; if n <= 0 { throw Trouble.system() }; at += n } }
        return Data(SHA256.hash(data: d))
    }

    struct Taken: Error {}
    /// `IMG_1.jpg`, `IMG_1 2.jpg`, and so on, until one is free.
    private static func free(_ name: String, _ go: (String) throws -> Void) throws -> String {
        let end = (name as NSString).pathExtension, stem = end.isEmpty ? name : Paths.stem(name)
        for n in 1...9_999 {
            let x = n == 1 ? name : end.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(end)"
            do { try go(x); return x } catch is Taken {}
        }
        throw Trouble("There are too many files with this name.")
    }
    private static func claim(_ folder: Int32, _ from: String, _ to: String) throws {
        if renameatx_np(folder, from, folder, to, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EEXIST: throw Taken()
        case ENOTSUP, EINVAL, ENOSYS:
            // The name is taken with an empty file, which only works when it is free; that one is replaced in one step
            let c = openat(folder, to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard c >= 0 else { if errno == EEXIST { throw Taken() }; throw Trouble.system() }
            close(c)
            guard renameat(folder, from, folder, to) == 0 else { let e = Trouble.system(); unlinkat(folder, to, 0); throw e }
        default: throw Trouble.system()
        }
    }
    /// Moves a file on one disk to exactly this name, when it is free.
    static func rename(_ from: String, to: String) throws {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EEXIST: throw Taken()
        case ENOTSUP, EINVAL, ENOSYS:
            let c = open(to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard c >= 0 else { if errno == EEXIST { throw Taken() }; throw Trouble.system() }
            close(c)
            guard Darwin.rename(from, to) == 0 else { let e = Trouble.system(); unlink(to); throw e }
        default: throw Trouble.system()
        }
    }
    /// The same, with a number behind the name when it is taken. Returns the path.
    static func rename(_ from: String, toFree to: String) throws -> String { Paths.join(Paths.folder(to), try free(Paths.name(to)) { try rename(from, to: Paths.join(Paths.folder(to), $0)) }) }
    /// Half files that a crash left behind, older than a day, so that none of another Mac is hit. Only the app's own names.
    static func sweep(_ path: String) {
        guard let l = try? Landing(path), let all = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        for n in all where n.hasPrefix(prefix) && n.hasSuffix(suffix) && UUID(uuidString: String(n.dropFirst(prefix.count).dropLast(suffix.count))) != nil {
            var s = stat()
            if fstatat(l.folder, n, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & S_IFMT == S_IFREG, Date.now.timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) > 86_400, Date.now.timeIntervalSince1970 - Double(s.st_ctimespec.tv_sec) > 86_400 { unlinkat(l.folder, n, 0) }
        }
    }
    static func room(_ path: String) -> Int64 {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return 0 }
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return max(Int64(clamping: UInt64(s.f_bavail) * UInt64(s.f_bsize)), v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}
