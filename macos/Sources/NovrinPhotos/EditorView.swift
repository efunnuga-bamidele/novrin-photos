import NovrinUI
import PhotosCore
import SwiftUI

/// Turning, cropping, light and colour. Every change is drawn anew from the original, which stays as it is.
struct EditorView: View {
    let model: PhotosModel, p: Photo
    @State private var edit = Edit()
    @State private var image: CGImage?
    @State private var isCropping = false
    @State private var isBusy = false
    @State private var isLate = false
    @State private var problem: String?
    @State private var shape = Shape01.free
    @Environment(\.skin) private var skin
    enum Shape01: String, CaseIterable { case free = "Any shape", original = "As the picture", square = "Square", wide = "16 : 9", photo = "3 : 2", four = "4 : 3"
        func ratio(_ w: Double, _ h: Double) -> Double? { switch self { case .free: nil; case .original: w / h; case .square: 1; case .wide: w >= h ? 16.0 / 9 : 9.0 / 16; case .photo: w >= h ? 1.5 : 2.0 / 3; case .four: w >= h ? 4.0 / 3 : 0.75 } }
    }
    static let sliders: [(String, WritableKeyPath<Edit, Double>)] = [("Exposure", \.exposure), ("Contrast", \.contrast), ("Highlights", \.highlights), ("Shadows", \.shadows), ("Warmth", \.warmth), ("Tint", \.tint), ("Saturation", \.saturation)]
    /// The whole picture as it is turned.
    private var whole: (Double, Double) { edit.turns % 2 == 0 ? (Double(p.width), Double(p.height)) : (Double(p.height), Double(p.width)) }
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button("Cancel") { model.isEditing = false }.buttonStyle(.chip).keyboardShortcut(.cancelAction)
                Text(verbatim: p.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
                Spacer()
                if isBusy { ProgressView().controlSize(.small).environment(\.colorScheme, .dark) }
                Button("Back to the Original") { edit = Edit(); shape = .free }.buttonStyle(.chip).disabled(edit.isNothing)
                Button("Save") { model.save(edit.isNothing ? nil : edit, of: p.id) }.buttonStyle(MainButton()).keyboardShortcut("s")
            }
            .padding(.horizontal, 24)
            HStack(spacing: 12) {
                ZStack {
                    Color.black
                    if let i = image {
                        Image(decorative: i, scale: 1).resizable().aspectRatio(contentMode: .fit)
                            .overlay { if isCropping { CropFrame(crop: $edit.crop, ratio: shape.ratio(whole.0, whole.1).map { $0 * whole.1 / whole.0 }) } }
                            .padding(isCropping ? 14 : 0)
                    }
                    if let t = problem { Text(verbatim: t).foregroundStyle(.white) }
                }
                .clipShape(.rect(cornerRadius: 16)).frame(maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack { Button { edit.turn(-1) } label: { Label("Turn Left", systemImage: "rotate.left") }.modifier(PaneButton()); Button { edit.turn(1) } label: { Label("Turn Right", systemImage: "rotate.right") }.modifier(PaneButton()) }
                        Toggle("Crop", isOn: $isCropping).toggleStyle(.switch).controlSize(.small)
                        if isCropping {
                            Picker("Shape", selection: $shape) { ForEach(Shape01.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                            ForEach([("Left", \Box01.x), ("Top", \Box01.y), ("Width", \Box01.width), ("Height", \Box01.height)], id: \.0) { n, k in slider(n, Binding { edit.crop[keyPath: k] } set: { edit.crop[keyPath: k] = $0; edit.crop = edit.crop.tidy }, 0...1, 0) }
                        }
                        slider("Straighten", $edit.angle, -15...15, 0, unit: "°")
                        Divider()
                        ForEach(Self.sliders, id: \.0) { n, k in slider(n, Binding { edit[keyPath: k] } set: { edit[keyPath: k] = $0 }, -1...1, 0) }
                        Note("The original file stays as it is. An export has these changes in it.")
                    }
                    .padding(16).frame(width: 270, alignment: .leading)
                }
                .modifier(PaneBack()).frame(width: 270)
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .padding(.top, 16)
        .onAppear { edit = p.edit ?? Edit(); isCropping = model.crops; if isCropping, edit.crop == .whole { edit.crop = Box01(0.1, 0.12, 0.7, 0.74) }; draw() }
        .onChange(of: edit) { let new = edit.isNothing ? nil : edit; model.openEdit = new == p.edit ? nil : (p.id, new); draw() }
        .onChange(of: isCropping) { draw() }
        .onChange(of: shape) { fitShape() }
    }
    private func slider(_ name: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ zero: Double, unit: String = "") -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(verbatim: name).font(.system(size: 12.5)); Spacer(); Text(verbatim: unit.isEmpty ? String(Int((v.wrappedValue * 100).rounded())) : String(format: "%.1f", v.wrappedValue) + unit).font(.system(size: 12)).foregroundStyle(skin.soft).monospacedDigit() }
            Slider(value: v, in: r).controlSize(.small).accessibilityLabel(name)
        }
    }
    private func fitShape() {
        guard let r = shape.ratio(whole.0, whole.1).map({ $0 * whole.1 / whole.0 }) else { return }
        let c = edit.crop, w = min(c.width, c.height * r), h = w / r
        edit.crop = Box01(c.x + (c.width - w) / 2, c.y + (c.height - h) / 2, w, h).tidy
    }
    /// One at a time; what changed meanwhile is drawn afterwards.
    private func draw() {
        if isBusy { isLate = true; return }
        isBusy = true
        var changed = edit
        if isCropping { changed.crop = .whole }
        let (engine, id, e) = (model.engine, p.id, changed)
        away(Self.queue, { try engine.view(id, side: 1_400, edit: e, forEditor: true) }) { r in
            isBusy = false
            switch r { case .success(let d): image = d.image; problem = nil; case .failure(let x): problem = (x as? LocalizedError)?.errorDescription }
            if isLate { isLate = false; draw() }
        }
    }
    private static let queue = DispatchQueue(label: "org.novrin.photos.edit", qos: .userInitiated)
}
/// The frame around what stays, to be moved and pulled at its corners.
struct CropFrame: View {
    @Binding var crop: Box01
    /// Width to height in parts of the picture, or nil for any.
    let ratio: Double?
    @State private var start: Box01?
    var body: some View {
        GeometryReader { g in
            let r = CGRect(x: crop.x * g.size.width, y: crop.y * g.size.height, width: crop.width * g.size.width, height: crop.height * g.size.height)
            ZStack(alignment: .topLeading) {
                Path { p in p.addRect(CGRect(origin: .zero, size: g.size)); p.addRect(r) }.fill(.black.opacity(0.55), style: FillStyle(eoFill: true)).allowsHitTesting(false)
                Path { p in p.addRect(r); for k in [1.0 / 3, 2.0 / 3] { p.move(to: CGPoint(x: r.minX + r.width * k, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + r.width * k, y: r.maxY)); p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * k)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * k)) } }.stroke(.white.opacity(0.8), lineWidth: 1).allowsHitTesting(false)
                Color.white.opacity(0.001).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).gesture(drag(g.size) { s, x, y in Box01(min(1 - s.width, max(0, s.x + x)), min(1 - s.height, max(0, s.y + y)), s.width, s.height) })
                ForEach(0..<4) { k in
                    let left = k % 2 == 0, top = k < 2
                    Circle().fill(.white).frame(width: 14, height: 14).padding(8).contentShape(.rect).offset(x: (left ? r.minX : r.maxX) - 15, y: (top ? r.minY : r.maxY) - 15)
                        .gesture(drag(g.size) { s, x, y in Self.pull(s, left, top, x, y, ratio) })
                }
            }
        }
        .accessibilityHidden(true)
    }
    static func pull(_ s: Box01, _ left: Bool, _ top: Bool, _ x: Double, _ y: Double, _ ratio: Double?) -> Box01 {
        // The opposite corner stays where it is
        let ax = left ? s.x + s.width : s.x, ay = top ? s.y + s.height : s.y, roomX = left ? ax : 1 - ax, roomY = top ? ay : 1 - ay
        var w = min(roomX, max(0.03, s.width + (left ? -x : x))), h = min(roomY, max(0.03, s.height + (top ? -y : y)))
        if let r = ratio { w = min(w, h * r); h = w / r }
        return Box01(left ? ax - w : ax, top ? ay - h : ay, w, h)
    }
    private func drag(_ size: CGSize, _ to: @escaping (Box01, Double, Double) -> Box01) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in let s = start ?? crop; start = s; crop = to(s, g.translation.width / size.width, g.translation.height / size.height).tidy }.onEnded { _ in start = nil }
    }
}
