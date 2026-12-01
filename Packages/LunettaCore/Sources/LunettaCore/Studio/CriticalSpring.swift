import Foundation

enum CriticalSpring {
    static func step(_ x: inout CGFloat, _ v: inout CGFloat, toward goal: CGFloat, omega: Double, dt: Double) {
        let offset = x - goal
        let decay = exp(-omega * dt)
        let k = v + omega * offset
        x = goal + (offset + k * dt) * decay
        v = (v - omega * k * dt) * decay
    }
}
