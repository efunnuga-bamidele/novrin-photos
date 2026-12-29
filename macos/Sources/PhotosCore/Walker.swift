import CryptoKit
import Darwin
import Foundation

/// Which folder it is, not only what it is called.
public struct Root: Codable, Equatable, Sendable {
    /// Where it was last.
    public var path: String
    /// The disk's lasting name. `st_dev` is a new number each time a disk is connected, so it is never kept.
    var volume: String
    /// Its place on that disk, for when the disk comes back under another name.
    var inside: String
    /// Its file number, or 0 where the disk gives no lasting ones.
    var number: UInt64
}

/// One file as it stands in a folder.
struct Found: Equatable, Sendable {
    /// Beneath the picked folder.
    var path: String
    var size: Int64, changed: Int64, number: Int64, born: Int64 = 0
    var isInCloud = false
}

/// Lists a folder and opens its files, without ever following a link or leaving the disk.
enum Walker {
    struct Listing: Sendable {
        var files: [Found] = []
        /// Folders that could not be listed. What is known beneath them stays known.
        var closed: [String] = []
        /// Too many files, or cut off.
        var isWhole = true
        /// Files of other kinds.
        var others = 0
        /// Pictures and folders that are left out on purpose, such as hidden ones and libraries of other apps. Only the first ones.
        var skipped: [String] = []
        mutating func skip(_ p: String) { if skipped.count < 500 { skipped.append(p) } }
    }
    enum Failure: Error { case away, replaced, forbidden, other(Int32) }

    /// Reading must not fetch files from iCloud, nor note when a file was read.
    static let calm: Void = {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        _ = setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS, IOPOL_ATIME_UPDATES_OFF)
    }()

    // MARK: Folders and disks

    static func hasLastingNumbers(_ path: String) -> Bool { (try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.volumeSupportsPersistentIDsKey]).volumeSupportsPersistentIDs) == true }
    /// The folder as it is now, or nil when there is none.
    static func root(_ path: String) -> Root? {
        var s = stat(), v = statfs()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, statfs(path, &v) == 0 else { return nil }
        let mount = withUnsafeBytes(of: &v.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let from = withUnsafeBytes(of: &v.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let values = try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        let name = values?.volumeUUIDString ?? (v.f_flags & UInt32(MNT_LOCAL) == 0 ? "server:" + from : "name:" + (values?.volumeName ?? ""))
        // The disk of the user is mounted in one place and seen in another
        let inside = mount == "/System/Volumes/Data" && !Paths.isBeneath(path, mount) ? Paths.rest(path, beneath: "/") : Paths.isBeneath(path, mount) ? (path == mount ? "" : Paths.rest(path, beneath: mount)) : path
        return Root(path: path, volume: name, inside: inside, number: hasLastingNumbers(path) ? s.st_ino : 0)
    }
    static func isSame(_ a: Root, _ b: Root) -> Bool { a.volume == b.volume && (a.number == 0 || b.number == 0 ? a.inside.utf8.elementsEqual(b.inside.utf8) : a.number == b.number) }
    /// Where the folder is at the moment. Looks on other mounted disks too, but never asks a server that was not meant.
    static func locate(_ r: Root) -> String? {
        if let now = root(r.path), isSame(now, r) { return r.path }
        guard !r.volume.hasPrefix("server:") else { return nil }
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return nil }
        var all = Array<Darwin.statfs>(repeating: Darwin.statfs(), count: Int(n) + 4)
        let got = getfsstat(&all, Int32(MemoryLayout<Darwin.statfs>.stride * all.count), MNT_NOWAIT)
        for var v in all.prefix(max(0, Int(got))) where v.f_flags & UInt32(MNT_LOCAL) != 0 {
            let p = Paths.join(withUnsafeBytes(of: &v.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }, r.inside)
            if let now = root(p), isSame(now, r) { return p }
        }
        return nil
    }
    /// The folder, opened, and only when it is still the one that was picked.
    static func open(_ path: String, _ r: Root) throws(Failure) -> Int32 {
        _ = calm
        let f = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { throw errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? .away : errno == EPERM || errno == EACCES ? .forbidden : .other(errno) }
        guard let now = root(path), isSame(now, r) else { close(f); throw .replaced }
        return f
    }

    // MARK: Listing

    static func moment(_ t: timespec) -> Int64 { Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
    /// Every picture and video beneath `start` ("" is all). `own` is the app's own folder.
    static func list(_ path: String, _ r: Root, start: String = "", own: UInt64? = nil, isCancelled: () -> Bool = { false }) throws(Failure) -> Listing {
        var f = try open(path, r), base = stat(), out = Listing(), count = 0, at = ""
        fstat(f, &base)
        // Down to where it starts, with the same rules on the way
        for part in Paths.parts(start) {
            if isRefused(part, in: Paths.join(path, at)) { close(f); return out }
            let next = openat(f, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), code = errno
            close(f)
            at = Paths.join(at, part)
            guard next >= 0 else { if code != ENOENT && code != ENOTDIR && code != ELOOP { out.closed.append(at) }; return out }
            var s = stat()
            guard fstat(next, &s) == 0, s.st_dev == base.st_dev, s.st_ino != own, s.st_flags & UInt32(UF_HIDDEN) == 0 else { close(next); return out }
            if s.st_flags & UInt32(SF_DATALESS) != 0 { close(next); out.closed.append(at); return out }
            f = next
        }
        func walk(_ f: Int32, _ at: String, _ depth: Int) {
            guard let d = fdopendir(f) else { close(f); out.closed.append(at); return }
            defer { closedir(d) }
            var folders: [String] = []
            while true {
                errno = 0
                guard let e = readdir(d) else { if errno != 0 { out.closed.append(at) }; break }
                count += 1
                if count > Limits.entries || isCancelled() { out.isWhole = false; return }
                // Only names in good letters: what cannot be written down cannot be found again
                guard let n = withUnsafePointer(to: &e.pointee.d_name, { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(validatingCString: $0) } }) else { out.skip(Paths.join(at, "a name that cannot be read")); continue }
                let t = Int32(e.pointee.d_type)
                if Paths.isHidden(n) { if !Rules.isOfMac(n), t == DT_DIR || Kind(name: n) != nil { out.skip(Paths.join(at, n)) }; continue }
                if t == DT_DIR { folders.append(n); continue }
                guard t == DT_REG || t == DT_UNKNOWN else { continue }
                if t == DT_REG, Kind(name: n) == nil { out.others += 1; continue }
                var s = stat()
                guard fstatat(dirfd(d), n, &s, AT_SYMLINK_NOFOLLOW) == 0 else {
                    // A disk that was pulled out names files it cannot show any more. They are not gone
                    if errno != ENOENT, out.closed.last != at { out.closed.append(at) }
                    continue
                }
                guard s.st_flags & UInt32(UF_HIDDEN) == 0 else { if s.st_mode & S_IFMT == S_IFDIR || Kind(name: n) != nil { out.skip(Paths.join(at, n)) }; continue }
                if s.st_mode & S_IFMT == S_IFDIR { folders.append(n); continue }
                guard s.st_mode & S_IFMT == S_IFREG, Kind(name: n) != nil else { continue }
                out.files.append(Found(path: Paths.join(at, n), size: s.st_size, changed: moment(s.st_mtimespec), number: Int64(bitPattern: s.st_ino), born: Int64(s.st_birthtimespec.tv_sec), isInCloud: s.st_flags & UInt32(SF_DATALESS) != 0))
            }
            for n in folders.sorted() {
                if !out.isWhole { return }
                let below = Paths.join(at, n)
                var s = stat()
                guard fstatat(dirfd(d), n, &s, AT_SYMLINK_NOFOLLOW) == 0 else { if errno != ENOENT { out.closed.append(below) }; continue }
                guard s.st_mode & S_IFMT == S_IFDIR, s.st_ino != own else { continue }
                guard s.st_flags & UInt32(UF_HIDDEN) == 0, s.st_dev == base.st_dev, !isRefused(n, in: Paths.join(path, at)) else { out.skip(below); continue }
                // Listing a folder that is only in iCloud would fetch it
                if s.st_flags & UInt32(SF_DATALESS) != 0 || depth >= Limits.depth { out.closed.append(below); continue }
                let next = openat(dirfd(d), n, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0 { if errno != ENOENT { out.closed.append(below) } } else { walk(next, below, depth + 1) }
            }
        }
        walk(f, at, 0)
        // Nothing is believed of a disk that went away meanwhile
        guard let now = root(path), isSame(now, r) else { throw .away }
        return out
    }
    /// Folders that the Finder shows as one file. macOS is only asked when the name has an ending.
    private static func isRefused(_ n: String, in folder: String) -> Bool {
        if Rules.isRefused(folder: n) { return true }
        guard n.utf8.contains(46) else { return false }
        return (try? URL(fileURLWithPath: Paths.join(folder, n), isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    // MARK: Files

    /// An open file, closed when nobody has it any more.
    final class File: @unchecked Sendable {
        let fd: Int32, facts: stat
        init(_ fd: Int32, _ s: stat) { (self.fd, facts) = (fd, s) }
        deinit { close(fd) }
        var size: Int64 { facts.st_size }
        var changed: Int64 { moment(facts.st_mtimespec) }
        var number: Int64 { Int64(bitPattern: facts.st_ino) }
        func isStill() -> Bool { var s = stat(); return fstat(fd, &s) == 0 && s.st_size == facts.st_size && moment(s.st_mtimespec) == changed }
    }
    /// Goes down folder by folder, so that no link on the way can lead outside.
    static func file(_ path: String, _ r: Root, _ inside: String) throws -> File {
        var f: Int32
        do { f = try open(path, r) } catch { throw Gone(text: error.text) }
        var base = stat()
        fstat(f, &base)
        let parts = Paths.parts(inside)
        guard let last = parts.last, !parts.contains(".."), !parts.dropLast().contains(where: Rules.isRefused(folder:)), !Paths.isHidden(last) else { close(f); throw Trouble("This file is not read.") }
        for (n, part) in parts.enumerated() {
            let isLast = n == parts.count - 1, next = openat(f, part, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (isLast ? O_NONBLOCK : O_DIRECTORY)), code = errno
            close(f)
            guard next >= 0 else { if code == ENOENT || code == ELOOP || code == ENOTDIR { throw Changed() }; throw Trouble.system(code) }
            f = next
        }
        var s = stat()
        guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_dev == base.st_dev else { close(f); throw Changed() }
        guard s.st_flags & UInt32(SF_DATALESS) == 0 else { close(f); throw Trouble(Reason.cloud) }
        return File(f, s)
    }
    static func read(_ f: File) throws -> Data {
        guard f.size <= Limits.bytes else { throw Trouble("The file is larger than \(Limits.bytes >> 20) MB.") }
        guard f.size > 0 else { throw Trouble("The file is empty.") }
        var out = Data(count: Int(f.size)), at = 0
        while at < out.count {
            let n = out.withUnsafeMutableBytes { pread(f.fd, $0.baseAddress! + at, min($0.count - at, 8 << 20), off_t(at)) }
            if n < 0 { if errno == EINTR { continue }; throw Trouble.system() }
            if n == 0 { throw Changed() }
            at += n
        }
        guard f.isStill() else { throw Changed() }
        return out
    }
    /// SHA-256 over the whole file. `fresh` reads it from the disk, not from what macOS remembers.
    static func hash(_ f: File, fresh: Bool = false, isCancelled: () -> Bool = { false }, _ step: (UnsafeRawBufferPointer) throws -> Void = { _ in }) throws -> Data {
        if fresh { _ = fcntl(f.fd, F_NOCACHE, 1) }
        let size = 4 << 20, b = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
        defer { b.deallocate() }
        var h = SHA256(), at: Int64 = 0
        while true {
            if isCancelled() { throw CancellationError() }
            let n = pread(f.fd, b, size, at)
            if n < 0 { if errno == EINTR { continue }; throw Trouble.system() }
            if n == 0 { break }
            let p = UnsafeRawBufferPointer(start: b, count: n)
            h.update(bufferPointer: p)
            try step(p)
            at += Int64(n)
        }
        guard at == f.size, f.isStill() else { throw Changed() }
        return Data(h.finalize())
    }
    /// For videos, which are large: the size and 256 KB each from the beginning, the middle and the end.
    static func sample(_ f: File) throws -> Data {
        var h = SHA256(), b = [UInt8](repeating: 0, count: 256 << 10)
        withUnsafeBytes(of: f.size.littleEndian) { h.update(bufferPointer: $0) }
        for at in [0, max(0, f.size / 2 - 131_072), max(0, f.size - 262_144)] {
            var have = 0
            while have < b.count {
                let n = b.withUnsafeMutableBytes { pread(f.fd, $0.baseAddress! + have, $0.count - have, at + Int64(have)) }
                if n < 0 { if errno == EINTR { continue }; throw Trouble.system() }
                if n == 0 { break }
                have += n
            }
            b.withUnsafeBytes { h.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<have])) }
        }
        guard f.isStill() else { throw Changed() }
        return Data(h.finalize())
    }
}
extension Walker.Failure {
    var text: String {
        switch self {
        case .away: "Its disk is not connected, or the folder was moved."
        case .replaced: "Another folder is in its place."
        case .forbidden: "macOS does not let the app open this folder. Allow it in System Settings, Privacy & Security, Files and Folders."
        case .other(let c): Trouble.system(c).text
        }
    }
}
