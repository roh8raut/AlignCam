import SwiftUI
import UIKit

struct CameraView: View {
    @StateObject private var camera = CameraService()
    @StateObject private var motion = MotionService()
    @StateObject private var coach = Coach()
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSettings = false
    @State private var pinchStart: CGFloat?
    @State private var focusPoint: CGPoint?
    @State private var thumbnail: UIImage?
    @State private var shots = 0
    @State private var banner: String?
    @State private var liner: GuideKind?
    @State private var showTips = true
    @State private var showAngle = false

    private var guidance: Guidance? {
        guard let plan = coach.plan, let frame = plan.frameRect, let s0 = coach.scanSubject,
              let s = camera.trackedSubject else { return nil }
        return Guidance.compute(frame: frame, scanSubject: s0, tracked: s,
                                zoom: camera.zoom, minZoom: camera.minZoom, maxZoom: camera.maxZoom)
    }

    private var isLevel: Bool { motion.isFlat || abs(motion.roll) < LevelLine.tolerance }
    /// Green means the angle is good: framed and level after a scan, or level with Liner lines on.
    private var isUpright: Bool { !showAngle || motion.isFlat || abs(motion.pitch) < AnglePill.tolerance }
    private var isReady: Bool {
        if coach.plan == nil { return liner != nil && !motion.isFlat && isLevel && isUpright }
        return (guidance?.aligned ?? false) && isLevel && isUpright
    }

    private var instruction: String {
        if coach.isScanning { return "Reading the scene…" }
        if coach.plan == nil { return "Point at anything, then tap Scan" }
        if camera.trackingLost { return "Lost the subject. Tap Scan again" }
        guard let g = guidance else { return "Hold steady…" }
        if g.aligned && !isLevel { return motion.roll > 0 ? "Rotate phone left to level" : "Rotate phone right to level" }
        if g.aligned && !isUpright { return motion.pitch > 0 ? "Tilt phone down to straighten" : "Tilt phone up to straighten" }
        return g.instruction
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.status {
            case .denied: PermissionCard()
            case .unavailable: Text("No camera on this device").foregroundStyle(.secondary)
            case .starting, .ready: content
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { activate(true) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { activate(true) } else if phase == .background { activate(false) }
        }
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .sensoryFeedback(.success, trigger: isReady) { _, ready in ready }
        .sensoryFeedback(.impact(weight: .medium), trigger: shots)
    }

    /// Like the system camera, in photo and video: the preview spans the full width and the controls sit over its lower part.
    private var content: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topBar
                viewfinder
                Spacer(minLength: 0)
            }
            VStack(spacing: 0) {
                instructionBlock
                zoomRow
                toolsRow
                modePicker
                controls
            }
            .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .top) { bannerView }
    }

    // MARK: Top

    private var topBar: some View {
        HStack {
            iconButton("gearshape") { showSettings = true }
            Spacer()
            if let plan = coach.plan {
                Text(plan.shot)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                iconButton("xmark") { coach.clear(camera: camera) }
            } else {
                Spacer()
                Color.clear.frame(width: 40, height: 40)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            ZStack {
                CameraPreview(session: camera.session, service: camera, filtering: camera.filter != .none)
                if let liner { LinerOverlay(kind: liner) }
                if camera.mode == .video, camera.recordingSince == nil, let m = coach.plan?.moveKind, m != .hold { MoveArrow(kind: m) }
                if camera.recordingSince == nil, let g = guidance, let plan = coach.plan {
                    GuideOverlay(guidance: isReady ? g : Guidance(target: g.target, instruction: g.instruction, aligned: false, zoomTo: g.zoomTo),
                                 subject: camera.trackedSubject, guide: plan.guideKind)
                }
                if coach.plan == nil, let s = camera.trackedSubject { SubjectBox(rect: s) }
                if !motion.isFlat { LevelLine(roll: motion.roll) }
                if showAngle, !motion.isFlat {
                    AnglePill(pitch: motion.pitch).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                if coach.plan == nil, !coach.isScanning {
                    EmphasisSlider(value: $coach.emphasis)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.trailing, 12)
                }
                if showTips, let tips = coach.plan?.tips, !tips.isEmpty {
                    TipsCard(tips: Array(tips.prefix(3))).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if let p = focusPoint {
                    RoundedRectangle(cornerRadius: 4).stroke(.yellow, lineWidth: 1.5)
                        .frame(width: 64, height: 64).position(p).allowsHitTesting(false)
                }
                if isReady, camera.recordingSince == nil {
                    RoundedRectangle(cornerRadius: 2).stroke(.green, lineWidth: 3).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in
                pickSubject(CGPoint(x: location.x / geo.size.width, y: location.y / geo.size.height))
            }
            .onTapGesture { location in
                camera.focus(at: CGPoint(x: location.x / geo.size.width, y: location.y / geo.size.height))
                focusPoint = location
                Task { try? await Task.sleep(for: .seconds(1)); focusPoint = nil }
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        if pinchStart == nil { pinchStart = camera.zoom }
                        camera.setZoom((pinchStart ?? 1) * value.magnification)
                    }
                    .onEnded { _ in pinchStart = nil }
            )
        }
        .aspectRatio(camera.mode == .video ? 9.0 / 16.0 : 3.0 / 4.0, contentMode: .fit)
        .clipped()
        .overlay(alignment: .top) { recordingTimer }
    }

    @ViewBuilder private var recordingTimer: some View {
        if let since = camera.recordingSince {
            TimelineView(.periodic(from: since, by: 1)) { context in
                let s = max(0, Int(context.date.timeIntervalSince(since)))
                Text(String(format: "● %02d:%02d", s / 60, s % 60))
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.red, in: Capsule())
                    .padding(.top, 8)
            }
        }
    }

    private var instructionBlock: some View {
        VStack(spacing: 4) {
            Text(instruction)
                .font(.headline)
                .foregroundStyle(isReady ? .green : .white)
            if let tip = coach.plan?.instruction, !tip.isEmpty {
                Text(tip).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal)
        .padding(.top, 10)
        .frame(minHeight: 56)
        .animation(.default, value: instruction)
    }

    // MARK: Bottom

    private var zoomRow: some View {
        HStack(spacing: 8) {
            ForEach(zoomStops, id: \.self) { z in
                let selected = abs(camera.zoom - z) < 0.05
                Button { camera.setZoom(z, animated: true) } label: {
                    Text(selected ? Guidance.fmt(camera.zoom) : (z < 1 ? ".5" : String(format: "%.0f", z)))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(selected ? .yellow : .white)
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
            if let z = guidance?.zoomTo {
                Button { camera.setZoom(z, animated: true) } label: {
                    Label("Zoom to \(Guidance.fmt(z))", systemImage: "plus.magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).frame(height: 38)
                        .background(Color.yellow.opacity(0.9), in: Capsule())
                        .foregroundStyle(.black)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var toolsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(liner?.title ?? "Liner", icon: "square.grid.3x3", on: liner != nil) { liner = nextLiner() }
                    .accessibilityLabel("Composition lines")
                chip("Angle", icon: "level", on: showAngle) { showAngle.toggle() }
                    .accessibilityLabel("Angle guide")
                if let ev = coach.plan?.exposureEV, abs(ev) >= 0.3 {
                    let applied = abs(Double(camera.exposureBias) - ev) < 0.05
                    suggestion("Exposure \(String(format: "%+.1f", ev))", applied: applied) { camera.setExposureBias(applied ? 0 : Float(ev)) }
                }
                if let f = coach.plan?.filterKind, f != .none, camera.mode == .photo {
                    let applied = camera.filter == f
                    suggestion("Filter \(f.title)", applied: applied) { camera.setFilter(applied ? .none : f) }
                }
                if let tips = coach.plan?.tips, !tips.isEmpty {
                    chip("Tips", icon: showTips ? "lightbulb.fill" : "lightbulb", on: showTips) { showTips.toggle() }
                }
            }
            .padding(.horizontal)
        }
        .padding(.bottom, 6)
    }

    private func chip(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).frame(height: 34)
                .background(.ultraThinMaterial, in: Capsule())
                .foregroundStyle(on ? .orange : .white)
        }
    }

    /// Gemini's suggestion: yellow until applied, then a check. Tap again to undo.
    private func suggestion(_ title: String, applied: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: applied ? "checkmark" : "wand.and.stars")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).frame(height: 34)
                .background(applied ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.yellow.opacity(0.9)), in: Capsule())
                .foregroundStyle(applied ? .white : .black)
        }
        .accessibilityLabel(applied ? "Undo \(title)" : "Apply \(title)")
    }

    /// Off, then the scan's guide first, then the rest in turn.
    private func nextLiner() -> GuideKind? {
        guard let current = liner else { return coach.plan?.guideKind ?? .thirds }
        let all = GuideKind.allCases
        let next = all.index(after: all.firstIndex(of: current)!)
        return next < all.endIndex ? all[next] : nil
    }

    /// Double-tap picks the subject under the finger. Double-tap it again to clear.
    private func pickSubject(_ p: CGPoint) {
        if let s = camera.trackedSubject, coach.userSubject != nil, s.contains(p) {
            coach.userSubject = nil
            if coach.plan == nil { camera.stopTracking() }
            return
        }
        coach.clear(camera: camera)
        camera.focus(at: p)
        camera.pickSubject(at: p) { rect in
            coach.userSubject = rect
            camera.startTracking(rect)
        }
    }

    private var zoomStops: [CGFloat] {
        [0.5, 1, 2, 3].filter { $0 >= camera.minZoom - 0.01 && $0 <= camera.maxZoom + 0.01 }
    }

    private var modePicker: some View {
        HStack(spacing: 24) {
            ForEach([CameraService.Mode.photo, .video], id: \.self) { m in
                Button {
                    // The old suggestion was for the other aspect ratio.
                    coach.clear(camera: camera)
                    camera.setMode(m)
                } label: {
                    Text(m == .photo ? "PHOTO" : "VIDEO")
                        .font(.caption.weight(.semibold))
                        .tracking(1)
                        .foregroundStyle(camera.mode == m ? .yellow : .white.opacity(0.7))
                }
            }
        }
        .disabled(camera.recordingSince != nil)
        .padding(.bottom, 10)
    }

    private var controls: some View {
        HStack {
            Button {
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            } label: {
                Group {
                    if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() } else { Color.white.opacity(0.1) }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel("Open Photos")

            Spacer()

            Button(action: shutter) {
                ZStack {
                    Circle().stroke(isReady ? Color.green : .white, lineWidth: 4).frame(width: 76, height: 76)
                    if camera.mode == .photo {
                        Circle().fill(.white).frame(width: 62, height: 62)
                    } else {
                        let recording = camera.recordingSince != nil
                        RoundedRectangle(cornerRadius: recording ? 6 : 31)
                            .fill(.red)
                            .frame(width: recording ? 30 : 62, height: recording ? 30 : 62)
                            .animation(.easeInOut(duration: 0.2), value: recording)
                    }
                }
            }
            .accessibilityLabel(camera.mode == .photo ? "Take photo" : (camera.recordingSince == nil ? "Start recording" : "Stop recording"))

            Spacer()

            Button {
                Task { await coach.scan(camera: camera) }
            } label: {
                VStack(spacing: 2) {
                    if coach.isScanning { ProgressView().frame(height: 22) } else {
                        Image(systemName: "sparkles").font(.title3)
                    }
                    Text("Scan").font(.caption2.weight(.semibold))
                }
                .frame(width: 58, height: 58)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(coach.isScanning || camera.status != .ready)
            .accessibilityLabel("Scan scene for the best shot")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var bannerView: some View {
        if let text = banner ?? coach.error {
            Text(text)
                .font(.footnote)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 54)
                .padding(.horizontal)
                .onTapGesture { clearBanner() }
                .task(id: text) { try? await Task.sleep(for: .seconds(4)); clearBanner() }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: Actions

    private func iconButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.body.weight(.semibold))
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .foregroundStyle(.white)
    }

    private func activate(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
        if on { camera.start(); motion.start() } else { camera.stop(); motion.stop() }
    }

    private func shutter() {
        guard camera.mode == .video else { return shoot() }
        if camera.recordingSince != nil { camera.stopRecording(); return }
        shots += 1
        camera.startRecording { result in
            shots += 1
            switch result {
            case .success(let url):
                Task {
                    do { try await CameraService.saveVideo(url) } catch {
                        banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    }
                }
            case .failure(let error):
                banner = error.localizedDescription
            }
        }
    }

    private func shoot() {
        camera.capturePhoto { result in
            switch result {
            case .success(let data):
                shots += 1
                thumbnail = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 104, height: 140))
                Task {
                    do { try await CameraService.save(data) } catch {
                        banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    }
                }
            case .failure(let error):
                banner = error.localizedDescription
            }
        }
    }

    private func clearBanner() {
        banner = nil
        coach.error = nil
    }
}
