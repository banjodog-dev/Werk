import Foundation

/// Display helpers for loads, reps and RIR.
enum Format {
    /// Format a displayed load number for a given load mode: bare for `total`, "+X"/"−X" for
    /// weighted/assisted bodyweight movements, "BW" when there's no external load.
    static func load(_ value: Double, units: Units, mode: LoadMode = .total) -> String {
        switch mode {
        case .bodyweight:
            return "BW"
        case .total:
            return value <= 0 ? "BW" : "\(number(value)) \(units.display.lowercased())"
        case .added:
            return value <= 0 ? "BW" : "+\(number(value)) \(units.display.lowercased())"
        case .assisted:
            return value <= 0 ? "BW" : "−\(number(value)) \(units.display.lowercased())"
        }
    }

    private static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", rounded)
            : String(format: "%.1f", rounded)
    }

    static func reps(min: Int, max: Int) -> String {
        min == max ? "\(min)" : "\(min)–\(max)"
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// A timed-hold target/result, e.g. "30s", "1:30" once past a minute. Compact for the set row.
    static func hold(_ seconds: Int) -> String {
        seconds < 60 ? "\(max(0, seconds))s" : duration(seconds)
    }

    static func rir(_ value: Double) -> String {
        let v = (value * 2).rounded() / 2
        return v.truncatingRemainder(dividingBy: 1) == 0 ? "RIR \(Int(v))" : "RIR \(v)"
    }
}
