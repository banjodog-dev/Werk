import Foundation

/// Strength estimation and plate-math helpers. Pure functions, no state.
enum Estimators {

    /// Estimated 1-rep-max. Averages Epley and Brzycki, which disagree slightly and are each
    /// biased in opposite directions; the mean is a reasonable practical estimate.
    /// Reps are the *clean* reps performed; RIR is added back so a set left in the tank still
    /// reflects true capacity.
    static func e1RM(load: Double, reps: Int, rir: Double = 0) -> Double {
        guard load > 0, reps > 0 else { return 0 }
        let effectiveReps = Double(reps) + max(0, rir)
        let epley = load * (1.0 + effectiveReps / 30.0)
        let brzycki = load * (36.0 / (37.0 - min(effectiveReps, 36.0)))
        return (epley + brzycki) / 2.0
    }

    /// Inverse: the load predicted to allow `reps` clean reps given an e1RM.
    static func loadFor(e1RM: Double, reps: Int) -> Double {
        guard e1RM > 0, reps > 0 else { return 0 }
        let r = Double(reps)
        let epleyLoad = e1RM / (1.0 + r / 30.0)
        let brzyckiLoad = e1RM * (37.0 - r) / 36.0
        return (epleyLoad + brzyckiLoad) / 2.0
    }

    /// Round a target load to something actually loadable on the bar/stack.
    /// `increment` is the smallest change available for that movement & unit.
    static func round(_ load: Double, to increment: Double) -> Double {
        guard increment > 0 else { return load }
        return (load / increment).rounded() * increment
    }
}
