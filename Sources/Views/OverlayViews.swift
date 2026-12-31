import AVFoundation
import SwiftUI
import UIKit

/// Live camera preview, filling a 3:4 container exactly (the buffers are 4:3, so nothing is cropped).
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let service: CameraService
    /// True while a filter is on, so filtered frames cover the raw preview.
    let filtering: Bool

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        service.filterLayer = view.filterLayer
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.filterLayer.isHidden = !filtering
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    let filterLayer = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        filterLayer.contentsGravity = .resizeAspectFill
        filterLayer.masksToBounds = true
        filterLayer.isHidden = true
        layer.addSublayer(filterLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        filterLayer.frame = bounds
        if let c = previewLayer.connection, c.videoRotationAngle != 90, c.isVideoRotationAngleSupported(90) {
            c.videoRotationAngle = 90
        }
    }
}

/// Suggested frame with its composition guide, the subject marker, and a line from the screen center to the target.
struct GuideOverlay: View {
    let guidance: Guidance
    let subject: CGRect?
    let guide: GuideKind

    var body: some View {
        Canvas { ctx, size in
            let color: Color = guidance.aligned ? .green : .white
            let t = guidance.target
            let r = CGRect(x: t.minX * size.width, y: t.minY * size.height, width: t.width * size.width, height: t.height * size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)

            // Dim everything outside the suggested frame.
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(r)
            ctx.fill(outside, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))

            ctx.stroke(Path(roundedRect: r, cornerRadius: 4), with: .color(color),
                       style: StrokeStyle(lineWidth: 2, dash: guidance.aligned ? [] : [8, 6]))
            ctx.stroke(guide.path(in: r), with: .color(color.opacity(0.55)), lineWidth: 1)

            if !guidance.aligned {
                var arrow = Path()
                arrow.move(to: center)
                arrow.addLine(to: CGPoint(x: r.midX, y: r.midY))
                ctx.stroke(arrow, with: .color(.yellow.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 6]))
                ctx.fill(Path(ellipseIn: CGRect(x: r.midX - 5, y: r.midY - 5, width: 10, height: 10)), with: .color(.yellow))
            }
            // Fixed crosshair: bring the yellow dot onto it.
            var cross = Path()
            cross.move(to: CGPoint(x: center.x - 10, y: center.y)); cross.addLine(to: CGPoint(x: center.x + 10, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - 10)); cross.addLine(to: CGPoint(x: center.x, y: center.y + 10))
            ctx.stroke(cross, with: .color(color), lineWidth: 1.5)

            if let s = subject {
                let sr = CGRect(x: s.minX * size.width, y: s.minY * size.height, width: s.width * size.width, height: s.height * size.height)
                ctx.stroke(Path(roundedRect: sr, cornerRadius: 6), with: .color(.yellow.opacity(0.6)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.15), value: guidance)
    }
}

extension GuideKind {
    /// Composition lines for this guide inside `r`.
    func path(in r: CGRect) -> Path {
        var p = Path()
        func v(_ f: CGFloat) { p.move(to: CGPoint(x: r.minX + r.width * f, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + r.width * f, y: r.maxY)) }
        func h(_ f: CGFloat) { p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * f)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * f)) }
        switch self {
        case .thirds: [1.0 / 3, 2.0 / 3].forEach { v($0); h($0) }
        case .golden: p = Self.spiral(in: r)
        case .diagonal:
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        case .center: v(0.5); h(0.5)
        case .symmetry: v(0.5)
        }
        return p
    }

    /// Golden spiral: nested golden splits with a quarter ellipse in each piece. Pieces cycle left, top, right, bottom.
    private static func spiral(in r: CGRect) -> Path {
        var p = Path()
        var c = r
        let f: CGFloat = 0.618
        var side = r.width >= r.height ? 0 : 1
        for _ in 0..<8 {
            let q: CGRect, S: CGPoint, C: CGPoint, E: CGPoint
            switch side {
            case 0:
                q = CGRect(x: c.minX, y: c.minY, width: c.width * f, height: c.height)
                S = CGPoint(x: q.minX, y: q.maxY); C = CGPoint(x: q.maxX, y: q.maxY); E = CGPoint(x: q.maxX, y: q.minY)
                c = CGRect(x: q.maxX, y: c.minY, width: c.width - q.width, height: c.height)
            case 1:
                q = CGRect(x: c.minX, y: c.minY, width: c.width, height: c.height * f)
                S = CGPoint(x: q.minX, y: q.minY); C = CGPoint(x: q.minX, y: q.maxY); E = CGPoint(x: q.maxX, y: q.maxY)
                c = CGRect(x: c.minX, y: q.maxY, width: c.width, height: c.height - q.height)
            case 2:
                q = CGRect(x: c.maxX - c.width * f, y: c.minY, width: c.width * f, height: c.height)
                S = CGPoint(x: q.maxX, y: q.minY); C = CGPoint(x: q.minX, y: q.minY); E = CGPoint(x: q.minX, y: q.maxY)
                c = CGRect(x: c.minX, y: c.minY, width: c.width - q.width, height: c.height)
            default:
                q = CGRect(x: c.minX, y: c.maxY - c.height * f, width: c.width, height: c.height * f)
                S = CGPoint(x: q.maxX, y: q.maxY); C = CGPoint(x: q.maxX, y: q.minY); E = CGPoint(x: q.minX, y: q.minY)
                c = CGRect(x: c.minX, y: c.minY, width: c.width, height: c.height - q.height)
            }
            p.addRect(q)
            for i in 0...24 {
                let t = CGFloat(i) / 24 * .pi / 2
                let pt = CGPoint(x: C.x + (S.x - C.x) * cos(t) + (E.x - C.x) * sin(t),
                                 y: C.y + (S.y - C.y) * cos(t) + (E.y - C.y) * sin(t))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            side = (side + 1) % 4
        }
        return p
    }
}

/// Liner: composition lines over the whole viewfinder. Needs no network.
struct LinerOverlay: View {
    let kind: GuideKind

    var body: some View {
        Canvas { ctx, size in
            ctx.stroke(kind.path(in: CGRect(origin: .zero, size: size)), with: .color(.orange),
                       style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        }
        .allowsHitTesting(false)
    }
}

/// Arrow showing the camera move for video.
struct MoveArrow: View {
    let kind: CameraMove

    var body: some View {
        Canvas { ctx, size in
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
            func arrow(_ a: CGPoint, _ b: CGPoint) {
                let ang = atan2(b.y - a.y, b.x - a.x)
                var p = Path()
                p.move(to: a); p.addLine(to: b)
                for d in [CGFloat.pi * 0.85, -CGFloat.pi * 0.85] {
                    p.move(to: b); p.addLine(to: CGPoint(x: b.x + 16 * cos(ang + d), y: b.y + 16 * sin(ang + d)))
                }
                ctx.stroke(p, with: .color(.yellow), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            switch kind {
            case .hold: break
            case .panRight: arrow(pt(0.2, 0.5), pt(0.8, 0.5))
            case .panLeft: arrow(pt(0.8, 0.5), pt(0.2, 0.5))
            case .tiltUp: arrow(pt(0.5, 0.75), pt(0.5, 0.25))
            case .tiltDown: arrow(pt(0.5, 0.25), pt(0.5, 0.75))
            case .pushIn:
                for (x, y) in [(0.2, 0.3), (0.8, 0.3), (0.2, 0.7), (0.8, 0.7)] { arrow(pt(x, y), pt(0.5 + (x - 0.5) * 0.45, 0.5 + (y - 0.5) * 0.45)) }
            case .pullOut:
                for (x, y) in [(0.2, 0.3), (0.8, 0.3), (0.2, 0.7), (0.8, 0.7)] { arrow(pt(0.5 + (x - 0.5) * 0.45, 0.5 + (y - 0.5) * 0.45), pt(x, y)) }
            }
        }
        .overlay(alignment: .center) {
            Text(kind.title).font(.footnote.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.black.opacity(0.6), in: Capsule())
                .offset(y: kind == .panRight || kind == .panLeft ? 24 : 0)
        }
        .allowsHitTesting(false)
    }
}

/// Box around the subject the user picked.
struct SubjectBox: View {
    let rect: CGRect

    var body: some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 6).stroke(.yellow, lineWidth: 2)
                .frame(width: rect.width * geo.size.width, height: rect.height * geo.size.height)
                .position(x: rect.midX * geo.size.width, y: rect.midY * geo.size.height)
        }
        .allowsHitTesting(false)
    }
}

/// Pro tips from the last scan.
struct TipsCard: View {
    let tips: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(tips, id: \.self) { tip in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "lightbulb").foregroundStyle(.yellow)
                    Text(tip)
                }
            }
        }
        .font(.footnote)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .padding(8)
        .allowsHitTesting(false)
    }
}

/// Camera pitch: green when the phone is upright, so verticals do not lean.
struct AnglePill: View {
    let pitch: Double
    static let tolerance = 3.0

    var body: some View {
        let straight = abs(pitch) < Self.tolerance
        Label(straight ? "Straight" : String(format: "%@ %.0f°", pitch > 0 ? "Up" : "Down", abs(pitch)),
              systemImage: straight ? "checkmark" : (pitch > 0 ? "arrow.up" : "arrow.down"))
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .foregroundStyle(straight ? .green : .white)
            .padding(8)
            .allowsHitTesting(false)
    }
}

/// Person / Auto / Background. Tap or drag; applies to the next scan.
struct EmphasisSlider: View {
    @Binding var value: Emphasis
    private let step: CGFloat = 40

    var body: some View {
        let all = Emphasis.allCases
        ZStack(alignment: .topTrailing) {
            Rectangle().fill(.white.opacity(0.6))
                .frame(width: 2, height: step * CGFloat(all.count - 1))
                .padding(.top, step / 2).padding(.trailing, 6)
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(all, id: \.self) { e in
                    HStack(spacing: 8) {
                        Text(e.title).font(.footnote.weight(.semibold))
                        Circle().frame(width: value == e ? 14 : 8, height: value == e ? 14 : 8).frame(width: 14)
                    }
                    .foregroundStyle(value == e ? Color.yellow : .white)
                    .frame(height: step)
                }
            }
        }
        .shadow(radius: 2)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            value = all[min(max(Int(g.location.y / step), 0), all.count - 1)]
        })
        .accessibilityElement()
        .accessibilityLabel("What to emphasize")
        .accessibilityValue(value.title)
        .accessibilityAdjustableAction { dir in
            let i = all.firstIndex(of: value)! + (dir == .increment ? 1 : -1)
            if all.indices.contains(i) { value = all[i] }
        }
    }
}

/// Horizon line that turns green within ±2°.
struct LevelLine: View {
    let roll: Double
    static let tolerance = 2.0

    var body: some View {
        let level = abs(roll) < Self.tolerance
        GeometryReader { geo in
            ZStack {
                Rectangle()
                    .fill(level ? Color.green : Color.white.opacity(0.7))
                    .frame(width: geo.size.width * 0.5, height: 1.5)
                    .rotationEffect(.degrees(-roll))
                Text(String(format: "%.0f°", abs(roll)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(level ? .green : .white)
                    .offset(y: 14)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false)
    }
}

struct PermissionCard: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text("Camera access is off").font(.headline)
            Text("AlignCam needs the camera to suggest framing.").font(.subheadline).foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding()
    }
}
