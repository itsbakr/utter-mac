// Adapted from FreeFlow `Sources/LiveAudioLevelNormalizer.swift` (MIT, Copyright (c) 2026 Zach Latta);
// Megaphone ships the same file. Changed to take dBFS per 20 ms VAD frame instead of linear RMS.

import Foundation

/// Turns a frame level in dBFS into a 0...1 display level for the pill. It follows the room's noise
/// floor and a decaying speech peak, so a quiet mic and a loud mic both fill the bars, with a fast
/// attack and a slower release.
struct LevelMeter {
    private static let minSpanDB: Float = 18
    private static let peakHeadroomDB: Float = 8
    private static let speechGateMarginDB: Float = 3
    private static let minimumVisibleActiveLevel: Float = 0.12
    private static let noiseGateNormalizedThreshold: Float = 0.06
    private static let floorRiseWindowDB: Float = 4
    private static let floorFallBlend: Float = 0.12
    private static let floorRiseBlend: Float = 0.02
    private static let peakAttackBlend: Float = 0.55
    private static let peakReleaseBlend: Float = 0.04
    private static let displayAttackBlend: Float = 0.45
    private static let displayReleaseBlend: Float = 0.12

    private var noiseFloorDB: Float = -55
    private var peakCeilingDB: Float = -37
    private var displayLevel: Float = 0

    mutating func reset() { self = LevelMeter() }

    mutating func level(forDBFS levelDB: Float) -> Float {
        updateNoiseFloor(with: levelDB)
        updatePeakCeiling(with: levelDB)

        let displayCeilingDB = peakCeilingDB + Self.peakHeadroomDB
        let span = max(displayCeilingDB - noiseFloorDB, Self.minSpanDB + Self.peakHeadroomDB)
        var normalized = min(max((levelDB - noiseFloorDB) / span, 0), 1)
        let isActiveSpeech = levelDB >= noiseFloorDB + Self.speechGateMarginDB

        if normalized < Self.noiseGateNormalizedThreshold && !isActiveSpeech {
            normalized = 0
        } else if isActiveSpeech {
            normalized = max(normalized, Self.minimumVisibleActiveLevel)
        }

        let blend = normalized > displayLevel ? Self.displayAttackBlend : Self.displayReleaseBlend
        displayLevel += (normalized - displayLevel) * blend
        return displayLevel
    }

    private mutating func updateNoiseFloor(with levelDB: Float) {
        let limited = min(levelDB, peakCeilingDB - Self.minSpanDB)
        if limited <= noiseFloorDB {
            noiseFloorDB += (limited - noiseFloorDB) * Self.floorFallBlend
        } else if limited <= noiseFloorDB + Self.floorRiseWindowDB {
            noiseFloorDB += (limited - noiseFloorDB) * Self.floorRiseBlend
        }
    }

    private mutating func updatePeakCeiling(with levelDB: Float) {
        let minimumCeiling = noiseFloorDB + Self.minSpanDB
        let target = levelDB >= peakCeilingDB ? levelDB : max(levelDB, minimumCeiling)
        let blend = levelDB >= peakCeilingDB ? Self.peakAttackBlend : Self.peakReleaseBlend
        peakCeilingDB = max(peakCeilingDB + (target - peakCeilingDB) * blend, minimumCeiling)
    }
}
