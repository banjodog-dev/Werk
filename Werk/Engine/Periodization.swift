import Foundation

/// Where a given calendar week sits inside the block/wave structure, and the global modifiers
/// that position implies (volume, load, target RIR). The block = N accumulation weeks then a
/// deload, repeating across the programme — a wave that nets upward block over block.
struct BlockPosition: Equatable, Sendable {
    let week: Int            // 1-indexed week within the whole programme
    let blockNumber: Int     // 1-indexed
    let weekInBlock: Int     // 1-indexed position within this block (incl. deload)
    let accumulationWeek: Int? // 1...N during accumulation, nil on the deload week
    let isDeload: Bool
    let accumulationWeeksInBlock: Int

    /// Fraction (0...1) of accumulation completed, used to ramp volume MEV→MAV.
    var accumulationProgress: Double {
        guard let a = accumulationWeek, accumulationWeeksInBlock > 1 else { return 0 }
        return Double(a - 1) / Double(accumulationWeeksInBlock - 1)
    }
}

enum Periodization {

    /// Resolve a week number into its block position.
    /// `accumulationWeeks` is the number of progressive weeks before each deload (default 5).
    static func position(week: Int, accumulationWeeks: Int) -> BlockPosition {
        let blockLength = accumulationWeeks + 1 // + deload
        let zeroBased = max(0, week - 1)
        let blockNumber = zeroBased / blockLength + 1
        let weekInBlock = zeroBased % blockLength + 1
        let isDeload = weekInBlock == blockLength
        return BlockPosition(
            week: week,
            blockNumber: blockNumber,
            weekInBlock: weekInBlock,
            accumulationWeek: isDeload ? nil : weekInBlock,
            isDeload: isDeload,
            accumulationWeeksInBlock: accumulationWeeks
        )
    }

    /// Volume multiplier applied to the block's working-set count for this week.
    /// Ramps from MEV-ish (start) to MAV-ish (end) across accumulation; ~0.5 on deload.
    static func volumeMultiplier(at p: BlockPosition) -> Double {
        if p.isDeload { return 0.5 }
        // 0.85 at week 1 climbing to 1.0 at the last accumulation week.
        return 0.85 + 0.15 * p.accumulationProgress
    }

    /// Load multiplier for a deload week relative to the last working load.
    static func deloadLoadMultiplier() -> Double { 0.9 }

    /// Target RIR for the week. Deload is deliberately very submaximal.
    static func targetRIR(at p: BlockPosition) -> Double {
        if p.isDeload { return 4.5 }
        return VolumeLandmarks.targetRIR(
            accumulationWeek: p.accumulationWeek ?? 1,
            totalAccumulationWeeks: p.accumulationWeeksInBlock
        )
    }

    /// When a new block starts, working loads resume slightly above the *previous* block's
    /// starting load rather than where the prior block peaked — the "restart at week-2 levels"
    /// wave. This returns the multiplier applied to the prior block's starting load to seed the
    /// new block. >1 so the wave trends up over the programme.
    static func newBlockSeedMultiplier() -> Double { 1.04 }
}
