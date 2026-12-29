import AppKit
import NovrinUI
import PhotosCore
import SwiftUI

/// Two modules have these; here they are the window's or the core's.
typealias State = SwiftUI.State
typealias Settings = PhotosCore.Settings
typealias Progress = PhotosCore.Progress

/// The colours of the panes. The window around them keeps the family's colours; the panes are paper in light and dark glass in dark.
struct Skin: Equatable {
    let isLight: Bool
    static let light = Skin(isLight: true), dark = Skin(isLight: false)
    var ink: Color { isLight ? Tone.ink : .white }
    var soft: Color { isLight ? Tone.inkSecondary : .white.opacity(0.78) }
    var faint: Color { isLight ? Tone.ink.opacity(0.1) : .white.opacity(0.15) }
    var alarm: Color { isLight ? Color(hex: 0xA84300) : Tone.warning }
    var good: Color { isLight ? Color(hex: 0x23703A) : Color(hex: 0xB6FF9A) }
    func accent(_ p: Palette) -> Color { isLight ? p.main : p.bright }
}
private struct SkinKey: EnvironmentKey { static let defaultValue = Skin.dark }
extension EnvironmentValues { var skin: Skin { get { self[SkinKey.self] } set { self[SkinKey.self] = newValue } } }

struct PaneBack: ViewModifier {
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    func body(content: Self.Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.foregroundStyle(skin.ink)
            .background { if skin.isLight { shape.fill(Tone.paper) } else { shape.fill(palette.dark.opacity(0.5)).overlay(shape.fill(.white.opacity(0.07))).overlay(shape.strokeBorder(Tone.edge)) } }
            .clipShape(shape)
            .environment(\.colorScheme, skin.isLight ? .light : .dark).tint(skin.accent(palette))
    }
}
struct Pane<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(verbatim: title).font(.system(size: 13, weight: .medium)).foregroundStyle(skin.soft).accessibilityAddTraits(.isHeader) }
            content
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .topLeading).modifier(PaneBack())
    }
}
struct Note: View {
    let text: String
    @Environment(\.skin) private var skin
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: text).font(.system(size: 12.5)).foregroundStyle(skin.soft).fixedSize(horizontal: false, vertical: true) }
}
struct PaneButton: ViewModifier {
    @Environment(\.skin) private var skin
    func body(content: Self.Content) -> some View { if skin.isLight { content.buttonStyle(PaperButton()) } else { content.buttonStyle(.chip) } }
}
/// The one thing to do next.
struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.palette) private var palette
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).lineLimit(1).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 32)
            .background(configuration.isPressed ? palette.deep : palette.main, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.35))).opacity(enabled ? 1 : 0.45)
    }
}
/// Something that lasts until it is put right, or is dismissed.
struct Banner: View {
    let text: String
    var dismiss: (() -> Void)?
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.warning).accessibilityHidden(true)
            Text(verbatim: text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let dismiss { Button("Dismiss", action: dismiss).buttonStyle(.chip) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(palette.dark.opacity(0.65), in: .rect(cornerRadius: 12)).padding(.horizontal, 24)
    }
}
struct Hint: View {
    let text: String
    var isBad = true
    @Environment(\.skin) private var skin
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isBad ? "exclamationmark.triangle.fill" : "info.circle").accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(isBad ? skin.alarm : skin.soft)
    }
}
/// Content whose height depends on its width gets the width told, so that a scroll bar that comes and goes cannot start a loop.
struct SteadyScroll<Content: View>: View {
    var most = Double.infinity, side = 24.0
    @ViewBuilder let content: (Double) -> Content
    var body: some View {
        GeometryReader { g in
            let width = min(most, max(100, g.size.width - 2 * side))
            ScrollView { content(width).frame(width: width).padding(.bottom, 24).frame(width: max(100, g.size.width)) }
        }
    }
}
/// A page's heading and its panes.
struct Scroll<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content
    var body: some View {
        SteadyScroll(most: 940) { _ in VStack(spacing: 14) { PageHead(title, note: note).padding(.bottom, 4); content } }
    }
}
struct SettingLine<Control: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.system(size: 14, weight: .medium))
                if let note { Note(note) }
            }
            Spacer(minLength: 8)
            control
        }
        .frame(minHeight: 34)
    }
}
final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, key: String = "", _ flags: NSEvent.ModifierFlags = .command, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(go), keyEquivalent: key)
        keyEquivalentModifierMask = flags
        target = self
    }
    required init(coder: NSCoder) { fatalError("not from a file") }
    @objc @MainActor private func go() { run() }
}

/// Runs on a thread of its own queue and comes back to the window.
@MainActor func away<T: Sendable>(_ q: DispatchQueue, _ body: @escaping @Sendable () throws -> T, _ then: @escaping @MainActor (Result<T, any Error>) -> Void) {
    q.async { let r = autoreleasepool { Result { try body() } }; DispatchQueue.main.async { MainActor.assumeIsolated { then(r) } } }
}
func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

/// A button with a picture on it and words for VoiceOver.
struct IconButton: View {
    let name: String, symbol: String
    var isOn = false
    let action: () -> Void
    init(_ name: String, _ symbol: String, isOn: Bool = false, action: @escaping () -> Void) { (self.name, self.symbol, self.isOn, self.action) = (name, symbol, isOn, action) }
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 20).foregroundStyle(isOn ? Tone.warning : .white) }
            .buttonStyle(.chip).help(name).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
struct Stars: View {
    let rating: Int
    var set: ((Int) -> Void)?
    var body: some View {
        HStack(spacing: 2) {
            ForEach(1..<6) { n in
                Button { set?(n == rating ? 0 : n) } label: { Image(systemName: n <= rating ? "star.fill" : "star").font(.system(size: 13)).frame(width: 18, height: 22) }
                    .buttonStyle(.plain).accessibilityLabel(n == 1 ? "1 star" : "\(n) stars").accessibilityAddTraits(n == rating ? .isSelected : [])
            }
        }
    }
}
/// Words that wrap to as many lines as they need.
struct Flow: Layout {
    var gap = 6.0
    private func rows(_ width: Double, _ all: Subviews) -> (points: [CGPoint], size: CGSize) {
        var x = 0.0, y = 0.0, high = 0.0, wide = 0.0, out: [CGPoint] = []
        for v in all { let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil)); if x > 0, x + s.width > width { x = 0; y += high + gap; high = 0 }; out.append(CGPoint(x: x, y: y)); x += s.width + gap; wide = max(wide, x - gap); high = max(high, s.height) }
        return (out, CGSize(width: wide, height: y + high))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { rows(proposal.width ?? 10_000, subviews).size }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { for (p, v) in zip(rows(b.width, subviews).points, subviews) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: ProposedViewSize(width: b.width, height: nil)) } }
}
