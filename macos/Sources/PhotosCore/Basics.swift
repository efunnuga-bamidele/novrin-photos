import Darwin
import Foundation

/// Something the user is told, in plain words.
public struct Trouble: Error, Equatable, LocalizedError, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
    static func system(_ code: Int32 = errno) -> Trouble {
        switch code {
        case ENOSPC, EDQUOT: Trouble("The disk is full.")
        case EACCES, EPERM: Trouble(Reason.forbidden)
        case EROFS: Trouble("This disk can only be read.")
        case EDEADLK: Trouble(Reason.cloud)
        case EIO, ENXIO, ENODEV, ESTALE, ETIMEDOUT: Trouble(Reason.disk)
        case ENAMETOOLONG: Trouble("The name is too long.")
        case ENOENT, ENOTDIR, ELOOP: Trouble("It is not there any more.")
        default: Trouble(String(cString: strerror(code)) + ".")
        }
    }
}
enum Reason {
    static let cloud = "It is only in iCloud. Download it in the Finder, then it is read."
    static let forbidden = "macOS does not let the app open it."
    static let damaged = "It is damaged or not complete."
    static let reader = "It stopped the reader twice. It is tried again when it changes."
    static let disk = "The disk could not read it."
    static let slow = "The disk or server does not answer."
}
/// The file is not the one that was listed any more; the next listing brings the new one.
struct Changed: Error {}
/// The disk did not answer in time.
struct Silent: Error {}
/// The folder itself is not there, so nothing can be said about the file.
struct Gone: Error, LocalizedError { let text: String; var errorDescription: String? { text } }

public enum Limits {
    public static let bytes: Int64 = 600 << 20, dots = 250_000_000, side = 65_000
    static let entries = 1_000_000, depth = 60
    /// Long sides: the small preview in the grid, and what marks are worked out from.
    static let preview = 420, study = 1_024, reading = 2_400
    /// The most dots of a large view.
    public static let view = 60_000_000
}

/// Yes or no, for any thread.
final class Flag: @unchecked Sendable {
    private let turn = NSLock()
    private var on = false
    var isSet: Bool { turn.withLock { on } }
    func set(_ x: Bool = true) { turn.withLock { on = x } }
}

private final class Box<T: Sendable>: @unchecked Sendable { let turn = NSLock(), done = DispatchSemaphore(value: 0); var r: Result<T, any Error>? }
/// Does something with files on a thread of its own and waits for it, but not forever: a server that does not answer keeps only that thread.
func within<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () throws -> T) throws -> T {
    let box = Box<T>()
    let t = Thread { let r = autoreleasepool { Result { try body() } }; box.turn.withLock { box.r = r }; box.done.signal() }
    t.stackSize = 4 << 20
    t.qualityOfService = Thread.current.qualityOfService
    t.start()
    guard box.done.wait(timeout: .now() + seconds) == .success else { throw Silent() }
    return try box.turn.withLock { box.r! }.get()
}

/// Paths by their bytes. For Swift a slash and an accent after it are one letter.
enum Paths {
    static func isBeneath(_ p: String, _ top: String) -> Bool {
        if top.isEmpty || top == "/" { return true }
        return p.utf8.starts(with: top.utf8) && (p.utf8.count == top.utf8.count || p.utf8.dropFirst(top.utf8.count).first == 47)
    }
    static func rest(_ p: String, beneath top: String) -> String {
        top.isEmpty || top == "/" ? String(decoding: p.utf8.drop { $0 == 47 }, as: UTF8.self) : String(decoding: p.utf8.dropFirst(top.utf8.count + 1), as: UTF8.self)
    }
    static func parts(_ p: String) -> [String] { p.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) } }
    static func isHidden(_ name: String) -> Bool { name.utf8.first == 46 }
    static func join(_ a: String, _ b: String) -> String { a.isEmpty ? b : b.isEmpty ? a : a == "/" ? "/" + b : a + "/" + b }
    static func folder(_ p: String) -> String { p.utf8.lastIndex(of: 47).map { String(decoding: p.utf8[..<$0], as: UTF8.self) } ?? "" }
    static func name(_ p: String) -> String { p.utf8.lastIndex(of: 47).map { String(decoding: p.utf8[p.utf8.index(after: $0)...], as: UTF8.self) } ?? p }
    static func stem(_ p: String) -> String { let n = name(p); return n.utf8.lastIndex(of: 46).map { String(decoding: n.utf8[..<$0], as: UTF8.self) } ?? n }
    static func real(_ p: String) -> String? { realpath(p, nil).map { h in defer { free(h) }; return String(cString: h) } }
}
/// A path as a key: only the same bytes are the same path.
struct PathKey: Hashable {
    let path: String
    init(_ p: String) { path = p }
    static func == (a: Self, b: Self) -> Bool { a.path.utf8.elementsEqual(b.path.utf8) }
    func hash(into h: inout Hasher) { var p = path; p.withUTF8 { h.combine(bytes: UnsafeRawBufferPointer($0)) } }
}

/// The camera's clock, without a time zone: seconds as if it had been in Greenwich.
public enum Wall {
    static func seconds(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0) -> Int64? {
        guard (1826...2200).contains(y), (1...12).contains(m), (1...31).contains(d), (0...23).contains(h), (0...59).contains(min), (0...60).contains(s) else { return nil }
        let a = m <= 2 ? y - 1 : y, era = a / 400, yoe = a - era * 400, doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        return Int64((era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468) * 86_400 + h * 3_600 + min * 60 + s)
    }
    /// The first moment of a day.
    public static func start(_ y: Int, _ m: Int, _ d: Int) -> Int64 { seconds(min(2_200, max(1_826, y)), m, d) ?? 0 }
    /// `2024:06:12 14:03:22`, as cameras write it, or `2024-06-12T14:03:22+0200`. Zeros and nonsense give nil.
    static func parse(_ s: String) -> Int64? {
        let n = s.prefix(19).split { !$0.isASCII || !$0.isNumber }.compactMap { Int($0) }
        guard n.count >= 3 else { return nil }
        return seconds(n[0], n[1], n[2], n.count > 3 ? n[3] : 0, n.count > 4 ? n[4] : 0, n.count > 5 ? n[5] : 0)
    }
    /// What the clock on this Mac showed at that moment.
    static func local(_ unix: Int64) -> Int64 { unix + Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: Double(unix)))) }
    public static func date(_ s: Int64) -> Date { Date(timeIntervalSince1970: Double(s)) }
    public static let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    /// Year, month and day, quick enough for a hundred thousand.
    public static func day(_ s: Int64) -> (year: Int, month: Int, day: Int) {
        let z = Int((Double(s) / 86_400).rounded(.down)) + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365, doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let m = mp + (mp < 10 ? 3 : -9)
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }
    public static func text(_ s: Int64, _ style: String) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = .current
        f.setLocalizedDateFormatFromTemplate(style)
        return f.string(from: date(s))
    }
}
