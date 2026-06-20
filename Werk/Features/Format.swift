import Foundation

/// Display helpers for loads, reps and RIR.
enum Format {
    static func load(_ value: Double, units: Units) -> String {
        if value <= 0 { return "BW" }
        let rounded = (value * 100).rounded() / 100
        let str = rounded.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", rounded)
            : String(format: "%.1f", rounded)
        return "\(str) \(units.display.lowercased())"
    }

    static func reps(min: Int, max: Int) -> String {
        min == max ? "\(min)" : "\(min)–\(max)"
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func rir(_ value: Double) -> String {
        let v = (value * 2).rounded() / 2
        return v.truncatingRemainder(dividingBy: 1) == 0 ? "RIR \(Int(v))" : "RIR \(v)"
    }
}
