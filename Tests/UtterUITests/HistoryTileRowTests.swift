import Foundation
import Testing
@testable import UtterUI

/// History's action tiles share the row: equal widths when each fits an equal share, otherwise a wide tile keeps its
/// own width and the rest share what is left (DESIGN 8.4).
@Suite struct HistoryTileRowTests {
    @Test func equalWidthsWhenEveryTileFits() {
        #expect(HistoryTileRow.widths(ideal: [100, 120, 130], total: 420) == [140, 140, 140])
    }

    @Test func aWideTileKeepsItsWidth() {
        // The "Retry from audio" tile needs 150; the other two share the remaining 270
        #expect(HistoryTileRow.widths(ideal: [113, 132, 150], total: 420) == [135, 135, 150])
        #expect(HistoryTileRow.widths(ideal: [113, 140, 150], total: 410) == [120, 140, 150])
    }

    @Test func tooNarrowKeepsEveryTileAtItsOwnWidth() {
        #expect(HistoryTileRow.widths(ideal: [113, 132, 150], total: 300) == [113, 132, 150])
        #expect(HistoryTileRow.widths(ideal: [], total: 300).isEmpty)
    }
}
