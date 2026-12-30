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

    private var guidance: Guidance? {
        guard let plan = coach.plan, let frame = plan.frameRect, let s0 = coach.scanSubject,
              let s = camera.trackedSubject else { return nil }
        return Guidance.compute(frame: frame, scanSubject: s0, tracked: s,
                                zoom: camera.zoom, minZoom: camera.minZoom, maxZoom: camera.maxZoom)
    }

    private var isLevel: Bool { motion.isFlat || abs(motion.roll) < LevelLine.tolerance }
    private var isReady: Bool { (guidance?.aligned ?? false) && isLevel }

    private var instruction: String {
        if coach.isScanning { return "Reading the scene…" }
        if coach.plan == nil { return "Point at anything, then tap Scan" }
        if camera.trackingLost { return "Lost the subject. Tap Scan again" }
        guard let g = guidance else { return "Hold steady…" }
        if g.aligned && !isLevel { return motion.roll > 0 ? "Rotate phone left to level" : "Rotate phone right to level" }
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

    private var content: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            viewfinder
            instructionBlock
            Spacer(minLength: 0)
            zoomRow
            modePicker
            controls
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
                CameraPreview(session: camera.session)
                if let g = guidance, let plan = coach.plan {
                    GuideOverlay(guidance: isReady ? g : Guidance(target: g.target, instruction: g.instruction, aligned: false, zoomTo: g.zoomTo),
                                 subject: camera.trackedSubject, guide: plan.guideKind)
                }
                if !motion.isFlat { LevelLine(roll: motion.roll) }
                if let p = focusPoint {
                    RoundedRectangle(cornerRadius: 4).stroke(.yellow, lineWidth: 1.5)
                        .frame(width: 64, height: 64).position(p).allowsHitTesting(false)
                }
                if isReady {
                    RoundedRectangle(cornerRadius: 2).stroke(.green, lineWidth: 3).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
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
