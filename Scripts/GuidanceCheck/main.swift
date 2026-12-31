// Self-check for Guidance.compute. Run:
// swiftc Sources/Models/CoachPlan.swift Scripts/GuidanceCheck/main.swift -o /tmp/gc && /tmp/gc
import CoreGraphics
import Foundation

func check(_ ok: Bool, _ msg: String) {
    if !ok { print("FAIL:", msg); exit(1) }
}

let subject = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
func run(frame: CGRect, tracked: CGRect = subject, zoom: CGFloat = 1) -> Guidance {
    Guidance.compute(frame: frame, scanSubject: subject, tracked: tracked, zoom: zoom, minZoom: 0.5, maxZoom: 10)
}

// Frame already fills the view.
check(run(frame: CGRect(x: 0, y: 0, width: 1, height: 1)).aligned, "full frame should be aligned")

// Frame is half size and centered: zoom in 2x.
let half = run(frame: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
check(half.zoomTo.map { abs($0 - 2) < 0.01 } == true, "half frame should suggest 2.0x, got \(String(describing: half.zoomTo))")

// Frame to the right of center: move right.
check(run(frame: CGRect(x: 0.2, y: 0, width: 1, height: 1)).instruction == "Move phone right", "should move right")

// Frame above center: tilt up.
check(run(frame: CGRect(x: 0, y: -0.2, width: 1, height: 1)).instruction == "Tilt phone up", "should tilt up")

// After zooming 2x the subject doubles in size, so the half frame now fills the view.
let zoomed = run(frame: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                 tracked: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4), zoom: 2)
check(zoomed.aligned, "frame should be aligned after zooming in")

// Frame bigger than view at minimum zoom: step back.
check(run(frame: CGRect(x: -0.2, y: -0.2, width: 1.4, height: 1.4), zoom: 0.5).instruction == "Step back", "should step back")

// Older answers have no exposure or tips; big EV values are clamped to ±2.
let old = try! JSONDecoder().decode(CoachPlan.self, from: Data(#"{"shot":"a","instruction":"b","subject":[0,0,1,1],"frame":[0,0,1,1],"guide":"thirds"}"#.utf8))
check(old.exposureEV == nil && old.tips == nil, "optional fields should decode as nil")
let hot = try! JSONDecoder().decode(CoachPlan.self, from: Data(#"{"shot":"a","instruction":"b","subject":[0,0,1,1],"frame":[0,0,1,1],"guide":"thirds","exposure":-5}"#.utf8))
check(hot.exposureEV == -2, "exposure should clamp to -2")

check(old.filterKind == .none, "missing filter should be none")
let warm = try! JSONDecoder().decode(CoachPlan.self, from: Data(#"{"shot":"a","instruction":"b","subject":[0,0,1,1],"frame":[0,0,1,1],"guide":"thirds","filter":"Warm"}"#.utf8))
check(warm.filterKind == .warm, "filter name should map case-insensitively")

print("Guidance checks passed")
