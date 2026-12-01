/// `OverlayStyle.easeOutControlPoints` as a cubic Bézier, the curve Core Animation runs the on-screen overlays on.
public enum EaseOut {
    public static func value(at progress: Double) -> Double {
        if progress <= 0 { return 0 }
        if progress >= 1 { return 1 }
        let (x1, y1, x2, y2) = OverlayStyle.easeOutControlPoints
        var low = 0.0
        var high = 1.0
        while true {
            let mid = (low + high) / 2
            guard mid > low, mid < high else { return curve(mid, y1, y2) }
            if curve(mid, x1, x2) < progress { low = mid } else { high = mid }
        }
    }

    private static func curve(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
        let rest = 1 - s
        return 3 * rest * rest * s * p1 + 3 * rest * s * s * p2 + s * s * s
    }
}
