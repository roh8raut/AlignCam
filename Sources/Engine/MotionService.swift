import CoreMotion
import Foundation

/// Phone roll for the level line. Uses gravity, so it does not flip when the phone is tilted back.
final class MotionService: ObservableObject {
    @Published private(set) var roll: Double = 0
    @Published private(set) var isFlat = false

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            let flat = abs(g.z) > 0.9
            let angle = atan2(g.x, -g.y) * 180 / .pi
            let smoothed = self.roll * 0.7 + angle * 0.3
            // Publish only visible changes to avoid redrawing 30 times a second.
            if abs(smoothed - self.roll) > 0.1 { self.roll = smoothed }
            if flat != self.isFlat { self.isFlat = flat }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }
}
