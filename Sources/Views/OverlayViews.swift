import AVFoundation
import SwiftUI
import UIKit

/// Live camera preview, filling a 3:4 container exactly (the buffers are 4:3, so nothing is cropped).
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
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
            ctx.stroke(guidePath(in: r), with: .color(color.opacity(0.55)), lineWidth: 1)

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

    private func guidePath(in r: CGRect) -> Path {
        var p = Path()
        func v(_ f: CGFloat) { p.move(to: CGPoint(x: r.minX + r.width * f, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + r.width * f, y: r.maxY)) }
        func h(_ f: CGFloat) { p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * f)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * f)) }
        switch guide {
        case .thirds: [1.0 / 3, 2.0 / 3].forEach { v($0); h($0) }
        case .golden: [0.382, 0.618].forEach { v($0); h($0) }
        case .diagonal:
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        case .center: v(0.5); h(0.5)
        case .symmetry: v(0.5)
        }
        return p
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
