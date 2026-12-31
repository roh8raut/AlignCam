import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Photos
import Vision

enum CameraError: LocalizedError {
    case noFrame, photoDenied, captureFailed

    var errorDescription: String? {
        switch self {
        case .noFrame: return "No camera frame available."
        case .photoDenied: return "Allow AlignCam to add photos in Settings > Privacy > Photos."
        case .captureFailed: return "The photo could not be captured."
        }
    }
}

/// Owns the capture session, zoom/focus, the Scan snapshot, on-device subject tracking and photo capture.
/// Session work runs on `sessionQueue`, frame work on `videoQueue`; published values are set on main.
final class CameraService: NSObject, ObservableObject, @unchecked Sendable {
    enum Status { case starting, ready, denied, unavailable }
    enum Mode { case photo, video }

    @Published private(set) var status: Status = .starting
    @Published private(set) var mode: Mode = .photo
    @Published private(set) var recordingSince: Date?
    /// Display zoom: 1 = main wide lens, 0.5 = ultra-wide.
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var minZoom: CGFloat = 1
    @Published private(set) var maxZoom: CGFloat = 1
    /// Tracked subject, normalized to the viewfinder, origin top-left.
    @Published private(set) var trackedSubject: CGRect?
    @Published private(set) var trackingLost = false
    /// Exposure compensation in EV applied to the camera.
    @Published private(set) var exposureBias: Float = 0
    @Published private(set) var filter: PhotoFilter = .none
    /// Layer that shows the filtered live frames. Set by the preview view.
    weak var filterLayer: CALayer?
    /// Copy of `filter` for the frame and photo queues.
    private var activeFilter: PhotoFilter = .none

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "aligncam.session")
    private let videoQueue = DispatchQueue(label: "aligncam.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var audioInput: AVCaptureDeviceInput?
    private var recordHandler: ((Result<URL, Error>) -> Void)?
    private var device: AVCaptureDevice?
    private var baseFactor: CGFloat = 1
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var configured = false
    private var photoHandler: ((Result<Data, Error>) -> Void)?

    // videoQueue state
    private let ciContext = CIContext()
    private var sequence = VNSequenceRequestHandler()
    private var trackRequest: VNTrackObjectRequest?
    private var lastTrack = CMTime.zero
    private var lowConfidence = 0
    private var snapshotHandler: ((Data?) -> Void)?
    private var pendingPick: (point: CGPoint, done: (CGRect) -> Void)?

    // MARK: Session

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { self.configureAndRun() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.sessionQueue.async { self.configureAndRun() } } else { self.main { self.status = .denied } }
            }
        default:
            main { self.status = .denied }
        }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configureAndRun() {
        if !configured {
            // Virtual multi-lens devices give one continuous zoom range starting at the ultra-wide.
            let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
            guard let dev = types.lazy.compactMap({ AVCaptureDevice.default($0, for: .video, position: .back) }).first,
                  let input = try? AVCaptureDeviceInput(device: dev)
            else { main { self.status = .unavailable }; return }

            session.beginConfiguration()
            session.sessionPreset = .photo
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            // Portrait buffers, so Vision and Gemini see the same image as the viewfinder.
            if let c = videoOutput.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            photoOutput.maxPhotoQualityPrioritization = .balanced
            session.commitConfiguration()

            if dev.isVirtualDevice, let first = dev.virtualDeviceSwitchOverVideoZoomFactors.first {
                baseFactor = CGFloat(truncating: first)
            }
            if (try? dev.lockForConfiguration()) != nil {
                dev.videoZoomFactor = max(dev.minAvailableVideoZoomFactor, min(baseFactor, dev.maxAvailableVideoZoomFactor))
                dev.unlockForConfiguration()
            }
            device = dev
            rotation = AVCaptureDevice.RotationCoordinator(device: dev, previewLayer: nil)
            configured = true
            let lo = dev.minAvailableVideoZoomFactor / baseFactor
            let hi = min(dev.maxAvailableVideoZoomFactor, baseFactor * 10) / baseFactor
            let z = dev.videoZoomFactor / baseFactor
            main { self.minZoom = lo; self.maxZoom = hi; self.zoom = z }
        }
        if !session.isRunning { session.startRunning() }
        main { self.status = .ready }
    }

    // MARK: Zoom and focus

    func setZoom(_ display: CGFloat, animated: Bool = false) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            let f = max(d.minAvailableVideoZoomFactor, min(display * self.baseFactor, d.maxAvailableVideoZoomFactor))
            if animated { d.ramp(toVideoZoomFactor: f, withRate: 6) } else { d.videoZoomFactor = f }
            d.unlockForConfiguration()
            let z = f / self.baseFactor
            self.main { self.zoom = z }
        }
    }

    /// `point` is normalized to the viewfinder, origin top-left.
    func focus(at point: CGPoint) {
        // Sensor space is landscape; the portrait view is rotated 90° from it.
        let p = CGPoint(x: point.y, y: 1 - point.x)
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusPointOfInterest = p
                d.focusMode = .continuousAutoFocus
            }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = p
                d.exposureMode = .continuousAutoExposure
            }
            d.unlockForConfiguration()
        }
    }

    func setExposureBias(_ ev: Float) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            let v = max(d.minExposureTargetBias, min(ev, d.maxExposureTargetBias))
            d.setExposureTargetBias(v)
            d.unlockForConfiguration()
            self.main { self.exposureBias = v }
        }
    }

    func setFilter(_ f: PhotoFilter) {
        filter = f
        activeFilter = f
        if f == .none { filterLayer?.contents = nil }
    }

    /// Photo data with the current filter baked in.
    private func filtered(_ data: Data) -> Data {
        guard activeFilter != .none, let img = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return data }
        let space = img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return ciContext.heifRepresentation(of: activeFilter.apply(to: img), format: .RGBA8, colorSpace: space, options: [:]) ?? data
    }

    // MARK: Scan snapshot and tracking

    /// Small JPEG (768 px wide, quality 0.7) of the next frame, for Gemini.
    func snapshotJPEG() async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            videoQueue.async {
                self.snapshotHandler = { data in
                    if let data { cont.resume(returning: data) } else { cont.resume(throwing: CameraError.noFrame) }
                }
            }
            videoQueue.asyncAfter(deadline: .now() + 2) {
                guard let h = self.snapshotHandler else { return }
                self.snapshotHandler = nil
                h(nil)
            }
        }
    }

    /// Finds the object at `point` (normalized, origin top-left) in the next frame and returns its box on main.
    func pickSubject(at point: CGPoint, done: @escaping (CGRect) -> Void) {
        videoQueue.async { self.pendingPick = (point, { rect in self.main { done(rect) } }) }
    }

    /// Smallest salient object under `p`; a box around `p` when Vision finds none.
    private static func subjectBox(at p: CGPoint, in buffer: CVPixelBuffer) -> CGRect {
        let req = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([req])
        let boxes = (req.results?.first?.salientObjects ?? []).map {
            CGRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY, width: $0.boundingBox.width, height: $0.boundingBox.height)
        }
        // A box covering most of the frame is not a subject.
        if let hit = boxes.filter({ $0.contains(p) && $0.width * $0.height < 0.8 }).min(by: { $0.width * $0.height < $1.width * $1.height }) {
            return hit
        }
        let s: CGFloat = 0.3
        return CGRect(x: min(max(p.x - s / 2, 0), 1 - s), y: min(max(p.y - s / 2, 0), 1 - s), width: s, height: s)
    }

    /// Starts Vision tracking of `rect` (normalized, origin top-left).
    func startTracking(_ rect: CGRect) {
        videoQueue.async {
            let box = CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isNull, box.width > 0.01, box.height > 0.01 else {
                self.main { self.trackedSubject = nil; self.trackingLost = true }
                return
            }
            let req = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: box))
            req.trackingLevel = .accurate
            self.sequence = VNSequenceRequestHandler()
            self.trackRequest = req
            self.lowConfidence = 0
            self.lastTrack = .zero
            self.main { self.trackedSubject = rect; self.trackingLost = false }
        }
    }

    func stopTracking() {
        videoQueue.async {
            self.trackRequest = nil
            self.main { self.trackedSubject = nil; self.trackingLost = false }
        }
    }

    private func makeJPEG(_ buffer: CVPixelBuffer) -> Data? {
        let image = CIImage(cvPixelBuffer: buffer)
        let scale = 768 / max(image.extent.width, 1)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return ciContext.jpegRepresentation(of: scaled, colorSpace: srgb, options: [quality: 0.7])
    }

    // MARK: Video

    /// Photo mode: 4:3 photo preset. Video mode: 16:9 1080p with sound, so the viewfinder becomes 9:16.
    func setMode(_ newMode: Mode) {
        guard newMode != mode, recordingSince == nil else { return }
        mode = newMode
        let configure = { (withAudio: Bool) in
            self.sessionQueue.async { self.applyMode(newMode, withAudio: withAudio) }
        }
        if newMode == .video, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { configure($0) }
        } else {
            configure(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        }
    }

    private func applyMode(_ mode: Mode, withAudio: Bool) {
        guard configured else { return }
        session.beginConfiguration()
        if mode == .video {
            if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            if withAudio, audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            }
            if let c = movieOutput.connection(with: .video), c.isVideoStabilizationSupported {
                c.preferredVideoStabilizationMode = .auto
            }
        } else {
            session.removeOutput(movieOutput)
            if let audioInput { session.removeInput(audioInput) }
            audioInput = nil
            session.sessionPreset = .photo
        }
        if let c = videoOutput.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        session.commitConfiguration()
    }

    func startRecording(_ done: @escaping (Result<URL, Error>) -> Void) {
        sessionQueue.async {
            guard self.session.isRunning, self.session.outputs.contains(self.movieOutput), !self.movieOutput.isRecording else { return }
            if let c = self.movieOutput.connection(with: .video), let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
               c.isVideoRotationAngleSupported(angle) {
                c.videoRotationAngle = angle
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
            self.recordHandler = done
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
            self.main { self.recordingSince = Date() }
        }
    }

    func stopRecording() {
        sessionQueue.async { if self.movieOutput.isRecording { self.movieOutput.stopRecording() } }
    }

    /// Moves the recorded file into the Camera Roll with add-only permission.
    static func saveVideo(_ url: URL) async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CameraError.photoDenied }
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
        }
    }

    // MARK: Photo

    func capturePhoto(_ done: @escaping (Result<Data, Error>) -> Void) {
        sessionQueue.async {
            guard self.session.isRunning, self.photoHandler == nil else { return }
            if let c = self.photoOutput.connection(with: .video), let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
               c.isVideoRotationAngleSupported(angle) {
                c.videoRotationAngle = angle
            }
            let settings = self.photoOutput.availablePhotoCodecTypes.contains(.hevc)
                ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                : AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .balanced
            self.photoHandler = done
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    /// Saves to the Camera Roll with add-only permission.
    static func save(_ data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CameraError.photoDenied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    private func main(_ block: @escaping () -> Void) {
        DispatchQueue.main.async(execute: block)
    }
}

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if let handler = snapshotHandler {
            snapshotHandler = nil
            handler(makeJPEG(buffer))
        }

        if let pick = pendingPick {
            pendingPick = nil
            pick.done(Self.subjectBox(at: pick.point, in: buffer))
        }

        if activeFilter != .none, let layer = filterLayer {
            let src = CIImage(cvPixelBuffer: buffer)
            let scaled = src.transformed(by: CGAffineTransform(scaleX: min(1, 1080 / src.extent.width), y: min(1, 1080 / src.extent.width)))
            let out = activeFilter.apply(to: scaled)
            if let cg = ciContext.createCGImage(out, from: scaled.extent) { DispatchQueue.main.async { layer.contents = cg } }
        }

        // Track at ~10 fps to save battery.
        guard let req = trackRequest else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard CMTimeGetSeconds(CMTimeSubtract(t, lastTrack)) >= 0.1 else { return }
        lastTrack = t

        guard (try? sequence.perform([req], on: buffer, orientation: .up)) != nil,
              let obs = req.results?.first as? VNDetectedObjectObservation
        else { lowConfidence += 1; return }
        req.inputObservation = obs
        lowConfidence = obs.confidence < 0.3 ? lowConfidence + 1 : 0
        let lost = lowConfidence >= 5
        if lost { trackRequest = nil }
        let b = obs.boundingBox
        let rect = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        main {
            self.trackedSubject = lost ? nil : rect
            self.trackingLost = lost
        }
    }
}

extension CameraService: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        let handler = recordHandler
        recordHandler = nil
        // A stop caused by backgrounding or a full disk still leaves a usable file.
        var saved = error == nil
        if let ns = error as NSError?, let finished = ns.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool {
            saved = finished
        }
        let result: Result<URL, Error> = saved ? .success(outputFileURL) : .failure(error ?? CameraError.captureFailed)
        main {
            self.recordingSince = nil
            handler?(result)
        }
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let handler = photoHandler
        photoHandler = nil
        let result: Result<Data, Error>
        if let error { result = .failure(error) } else if let data = photo.fileDataRepresentation() { result = .success(filtered(data)) } else {
            result = .failure(CameraError.captureFailed)
        }
        main { handler?(result) }
    }
}
