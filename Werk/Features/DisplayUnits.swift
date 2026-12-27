import Foundation
import SwiftUI

/// A *display-only* override of the unit weights are shown in, independent of the unit a programme
/// stores its loads in. Lets you train a kg programme against US (lb) plates while travelling
/// without rewriting any stored data — flip it back and everything reads in kg again.
///
/// Distinct from `EditProgrammeView`'s units picker, which *permanently* converts every stored load
/// and your history (for when you've actually moved to lb for good).
enum DisplayUnitsPreference: String, CaseIterable {
    case follow   // show loads in the programme's own unit (no override)
    case kg
    case lb

    /// The unit to actually display, given the unit the programme stores loads in.
    func resolve(_ stored: Units) -> Units {
        switch self {
        case .follow: return stored
        case .kg: return .kg
        case .lb: return .lb
        }
    }
}

/// The shared `@AppStorage` key driving the override. Read it the same way in every view so the
/// in-session toggle (in the Today "…" menu) takes effect app-wide.
let displayUnitsDefaultsKey = "displayUnitsOverride"

/// Converts a load stored in one unit into another for display/entry, snapping to a loadable plate
/// step. Pure value type — both `Format` and the editable weight field route through it so the maths
/// lives in one place. When `stored == display` every method is an identity, so the normal
/// (non-travelling) path is untouched.
struct UnitConvert {
    let stored: Units
    let display: Units

    private static let lbPerKg = 2.20462

    var isConverting: Bool { stored != display }

    /// stored-unit value → display-unit value (raw, unrounded).
    func toDisplay(_ value: Double) -> Double {
        guard isConverting else { return value }
        return stored == .kg ? value * Self.lbPerKg : value / Self.lbPerKg
    }

    /// display-unit value → stored-unit value (raw).
    func toStored(_ value: Double) -> Double {
        guard isConverting else { return value }
        return display == .kg ? value * Self.lbPerKg : value / Self.lbPerKg
    }

    /// A stored-unit load increment expressed in the display unit, snapped to a loadable step so
    /// converted targets land on weights you can actually put on the bar.
    func displayStep(_ storedIncrement: Double) -> Double {
        guard isConverting else { return storedIncrement }
        let raw = storedIncrement > 0 ? toDisplay(storedIncrement) : display.smallIncrement
        return max(display.smallIncrement, Estimators.round(raw, to: display.smallIncrement))
    }

    /// Convert a stored load to the display unit, plate-rounded by its loadable increment.
    func displayLoad(_ value: Double, increment: Double) -> Double {
        guard isConverting, value > 0 else { return value }
        return Estimators.round(toDisplay(value), to: displayStep(increment))
    }

    /// Match the target until the load changes, then preserve the athlete's plate choice.
    func displayEditableLoad(_ value: Double, prescribed: Double, increment: Double) -> Double {
        guard isConverting, value > 0, value != prescribed else {
            return displayLoad(value, increment: increment)
        }
        return Estimators.round(toDisplay(value), to: display.smallIncrement)
    }

    /// Snap entries to the smallest display plate before storing them in the programme's unit.
    func storeLoad(_ displayValue: Double, increment _: Double) -> Double {
        guard isConverting, displayValue > 0 else { return displayValue }
        return toStored(Estimators.round(displayValue, to: display.smallIncrement))
    }
}

extension Units {
    /// The unit to default a new athlete to, from their device region: lb in the US, kg elsewhere
    /// (UK gym culture is kg despite the imperial measurement system).
    static var regionalDefault: Units {
        Locale.current.measurementSystem == .us ? .lb : .kg
    }
}

extension Format {
    /// Format a load that's *stored* in `units` but should be *shown* in `display`, plate-rounded
    /// by `increment` (the stored-unit loadable step; 0 falls back to the display unit's smallest).
    static func load(_ value: Double, units: Units, display: Units,
                     increment: Double = 0, mode: LoadMode = .total) -> String {
        let converted = UnitConvert(stored: units, display: display).displayLoad(value, increment: increment)
        return load(converted, units: display, mode: mode)
    }
}

extension View {
    /// Resolve the active display unit for a programme stored in `stored`, reading the shared
    /// override. Use inside a computed property fed by `@AppStorage(displayUnitsDefaultsKey)`.
    func resolvedDisplayUnits(_ stored: Units, override raw: String) -> Units {
        (DisplayUnitsPreference(rawValue: raw) ?? .follow).resolve(stored)
    }
}
