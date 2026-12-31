import CoreGraphics
import Foundation

/// Composition guide drawn inside the suggested frame.
enum GuideKind: String, CaseIterable {
    case thirds, golden, diagonal, center, symmetry

    var title: String { rawValue.capitalized }
}

/// Camera move Gemini suggests for video. The user starts recording on the start framing, then makes the move.
enum CameraMove: String, CaseIterable {
    case hold, panRight = "pan_right", panLeft = "pan_left", tiltUp = "tilt_up", tiltDown = "tilt_down", pushIn = "push_in", pullOut = "pull_out"

    var title: String {
        switch self {
        case .hold: "Hold steady"
        case .panRight: "Pan left to right"
        case .panLeft: "Pan right to left"
        case .tiltUp: "Tilt up"
        case .tiltDown: "Tilt down"
        case .pushIn: "Move in"
        case .pullOut: "Move out"
        }
    }
}

/// What the user wants the next scan to favor.
enum Emphasis: String, CaseIterable {
    case person, auto, background

    var title: String { rawValue.capitalized }
}

/// Filters Gemini can suggest. The Core Image recipes live in PhotoFilter.swift.
enum PhotoFilter: String, CaseIterable {
    case none, vivid, warm, cool, film, fade, mono, noir

    var title: String { rawValue.capitalized }
}

/// Gemini's answer for one scan. Boxes are [ymin, xmin, ymax, xmax] on a 0...1000 scale, origin top-left.
struct CoachPlan: Codable, Equatable {
    var shot: String
    var instruction: String
    var subject: [Double]
    var frame: [Double]
    var guide: String
    /// Suggested exposure compensation in EV. Absent in older answers.
    var exposure: Double?
    /// Short pro tips about angle, light and composition.
    var tips: [String]?
    /// Suggested PhotoFilter.
    var filter: String?
    /// Suggested CameraMove. Video scans only.
    var move: String?

    var subjectRect: CGRect? { Self.rect(subject) }
    var frameRect: CGRect? { Self.rect(frame) }
    var guideKind: GuideKind { GuideKind(rawValue: guide.lowercased()) ?? .thirds }
    var filterKind: PhotoFilter { PhotoFilter(rawValue: filter?.lowercased() ?? "") ?? .none }
    var moveKind: CameraMove { CameraMove(rawValue: move?.lowercased() ?? "") ?? .hold }
    var exposureEV: Double? { exposure.map { min(max($0, -2), 2) } }

    private static func rect(_ a: [Double]) -> CGRect? {
        guard a.count == 4 else { return nil }
        let r = CGRect(x: a[1] / 1000, y: a[0] / 1000, width: (a[3] - a[1]) / 1000, height: (a[2] - a[0]) / 1000)
        return r.width > 0.01 && r.height > 0.01 ? r : nil
    }
}

/// Live instruction derived from the scanned plan and where the tracked subject is now.
/// All rects are normalized to the 3:4 viewfinder, origin top-left.
struct Guidance: Equatable {
    var target: CGRect
    var instruction: String
    var aligned: Bool
    var zoomTo: CGFloat?

    static let centerTolerance: CGFloat = 0.06
    static let sizeRange: ClosedRange<CGFloat> = 0.88...1.12

    static func compute(frame: CGRect, scanSubject s0: CGRect, tracked s: CGRect,
                        zoom: CGFloat, minZoom: CGFloat, maxZoom: CGFloat) -> Guidance {
        // Equal normalized sides in a 3:4 view = a 3:4 frame.
        let side = max(frame.width, frame.height)
        // Move and scale the frame with the subject so it stays attached to the scene.
        let k = sqrt((s.width / s0.width) * (s.height / s0.height))
        let cx = s.midX + (frame.midX - s0.midX) * k
        let cy = s.midY + (frame.midY - s0.midY) * k
        let w = side * k
        let t = CGRect(x: cx - w / 2, y: cy - w / 2, width: w, height: w)
        let dx = cx - 0.5, dy = cy - 0.5
        let fit = min(max(zoom / w, minZoom), maxZoom)

        if w > sizeRange.upperBound {
            return zoom > minZoom + 0.05
                ? Guidance(target: t, instruction: "Zoom out to \(fmt(fit))", aligned: false, zoomTo: fit)
                : Guidance(target: t, instruction: "Step back", aligned: false, zoomTo: nil)
        }
        if max(abs(dx), abs(dy)) > centerTolerance {
            let move = abs(dx) >= abs(dy)
                ? (dx > 0 ? "Move phone right" : "Move phone left")
                : (dy > 0 ? "Tilt phone down" : "Tilt phone up")
            return Guidance(target: t, instruction: move, aligned: false, zoomTo: nil)
        }
        if w < sizeRange.lowerBound {
            return zoom < maxZoom - 0.05
                ? Guidance(target: t, instruction: "Zoom in to \(fmt(fit))", aligned: false, zoomTo: fit)
                : Guidance(target: t, instruction: "Step closer", aligned: false, zoomTo: nil)
        }
        return Guidance(target: t, instruction: "Hold still and take the shot", aligned: true, zoomTo: nil)
    }

    static func fmt(_ z: CGFloat) -> String { String(format: "%.1f×", z) }
}
