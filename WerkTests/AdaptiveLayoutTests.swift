import XCTest
@testable import Werk

final class AdaptiveLayoutTests: XCTestCase {
    func testOuterRestRailRequiresCompactWidthAndNativeVerticalBar() {
        XCTAssertTrue(WerkLayout.usesOuterRestRail(compactWidth: true, hasVerticalBar: true))
        // Regular-width inner portrait, book/chair and iPad keep their existing controls.
        XCTAssertFalse(WerkLayout.usesOuterRestRail(compactWidth: false, hasVerticalBar: true))
        XCTAssertFalse(WerkLayout.usesOuterRestRail(compactWidth: false, hasVerticalBar: false))
        XCTAssertFalse(WerkLayout.usesOuterRestRail(compactWidth: true, hasVerticalBar: false))
    }

    func testRestRailTransformMapsCardToPill() {
        let card = CGRect(x: 20, y: 600, width: 320, height: 160)
        let pill = CGRect(x: 360, y: 400, width: 40, height: 48)
        let transform = WerkLayout.restRailTransform(card: card, pill: pill)
        XCTAssertEqual(card.width * transform.scale.width, pill.width, accuracy: 0.001)
        XCTAssertEqual(card.height * transform.scale.height, pill.height, accuracy: 0.001)
        XCTAssertEqual(card.midX + transform.offset.width, pill.midX, accuracy: 0.001)
        XCTAssertEqual(card.midY + transform.offset.height, pill.midY, accuracy: 0.001)
        let missing = WerkLayout.restRailTransform(card: card, pill: .zero)
        XCTAssertEqual(missing.scale, CGSize(width: 1, height: 1))
        XCTAssertEqual(missing.offset, .zero)
        let unmeasured = WerkLayout.restRailTransform(card: .zero, pill: pill)
        XCTAssertEqual(unmeasured.scale, CGSize(width: 1, height: 1))
        XCTAssertEqual(unmeasured.offset, .zero)
    }

    func testRestRailGenieInterpolatesAndClampsProgress() {
        let card = CGRect(x: 20, y: 600, width: 320, height: 160)
        let pill = CGRect(x: 360, y: 400, width: 40, height: 48)
        let target = WerkLayout.restRailTransform(card: card, pill: pill)
        for progress in [-1.0, 0] {
            let flight = WerkLayout.restRailGenie(card: card, pill: pill, progress: progress)
            XCTAssertEqual(flight.scale, target.scale)
            XCTAssertEqual(flight.offset, target.offset)
            XCTAssertEqual(flight.opacity, 0)
        }
        for progress in [1.0, 2] {
            let flight = WerkLayout.restRailGenie(card: card, pill: pill, progress: progress)
            XCTAssertEqual(flight.scale, CGSize(width: 1, height: 1))
            XCTAssertEqual(flight.offset, .zero)
            XCTAssertEqual(flight.opacity, 1)
        }
        let flight = WerkLayout.restRailGenie(card: card, pill: pill, progress: 0.175)
        XCTAssertEqual(flight.scale.width, target.scale.width + (1 - target.scale.width) * 0.175, accuracy: 0.001)
        XCTAssertEqual(flight.scale.height, target.scale.height + (1 - target.scale.height) * 0.175, accuracy: 0.001)
        XCTAssertEqual(flight.offset.width, target.offset.width * 0.825, accuracy: 0.001)
        XCTAssertEqual(flight.offset.height, target.offset.height * 0.825, accuracy: 0.001)
        XCTAssertEqual(flight.opacity, 0.5, accuracy: 0.001)
    }

    func testColumnThresholds() {
        for width in [375, 440, 669, 759.9] as [CGFloat] {
            XCTAssertEqual(WerkLayout.columnCount(forContainerWidth: width), 1)
        }
        for width in [760, 951] as [CGFloat] {
            XCTAssertEqual(WerkLayout.columnCount(forContainerWidth: width), 2)
        }
        XCTAssertEqual(WerkLayout.columnCount(forContainerWidth: 0), 1)
    }

    func testPaddingThreshold() {
        for width in [0, 375, 466, 599.9] as [CGFloat] {
            XCTAssertEqual(WerkLayout.horizontalPadding(forContainerWidth: width), 20)
        }
        for width in [600, 669, 760, 951] as [CGFloat] {
            XCTAssertEqual(WerkLayout.horizontalPadding(forContainerWidth: width), 28)
        }
    }

    func testSingleColumnStacksInOrder() {
        let heights: [CGFloat] = [30, 50, 20]
        let flags = [false, true, false]
        let result = WerkLayout.masonryPlacement(heights: heights, fullWidth: flags, columns: 1, spacing: 10)
        XCTAssertTrue(result.allSatisfy { $0.column == nil })
        XCTAssertEqual(result.map { $0.y }, [0, 40, 100])
        XCTAssertEqual(WerkLayout.masonryHeight(heights: heights, fullWidth: flags, columns: 1, spacing: 10), 120)
    }

    func testShortestColumnAndLeftmostTies() {
        let result = WerkLayout.masonryPlacement(
            heights: [100, 40, 50, 20], fullWidth: [false, false, false, false], columns: 2, spacing: 10)
        XCTAssertEqual(result.map { $0.column }, [0, 1, 1, 0])
        XCTAssertEqual(result.map { $0.y }, [0, 0, 50, 110])
    }

    func testSpanningItemSynchronizesColumns() {
        let heights: [CGFloat] = [100, 40, 30, 20, 50]
        let flags = [false, false, true, false, false]
        let result = WerkLayout.masonryPlacement(heights: heights, fullWidth: flags, columns: 2, spacing: 10)
        XCTAssertEqual(result.map { $0.column }, [0, 1, nil, 0, 1])
        XCTAssertEqual(result.map { $0.y }, [0, 0, 110, 150, 150])
        XCTAssertEqual(WerkLayout.masonryHeight(heights: heights, fullWidth: flags, columns: 2, spacing: 10), 200)
    }

    func testSessionArrangementWaitsForAValidSize() {
        typealias L = WerkLayout
        for modern in [true, false] {
            XCTAssertEqual(L.sessionArrangement(width: 0, height: 0, supportsArrangementView: modern), .singleColumn)
            XCTAssertEqual(L.sessionArrangement(width: 951, height: 0, supportsArrangementView: modern), .singleColumn)
            XCTAssertEqual(L.sessionArrangement(width: 0, height: 669, supportsArrangementView: modern), .singleColumn)
            XCTAssertEqual(L.sessionArrangement(width: .nan, height: 669, supportsArrangementView: modern), .singleColumn)
            XCTAssertEqual(L.sessionArrangement(width: .infinity, height: 669, supportsArrangementView: modern), .singleColumn)
        }
    }

    func testSessionArrangementForDuoDisplays() {
        typealias L = WerkLayout
        // Cover display 466x678 and inner portrait 669x951 are both under 760: one column.
        XCTAssertEqual(L.sessionArrangement(width: 466, height: 678, supportsArrangementView: true), .singleColumn)
        XCTAssertEqual(L.sessionArrangement(width: 669, height: 951, supportsArrangementView: true), .singleColumn)
        // Inner landscape 951x669.
        XCTAssertEqual(L.sessionArrangement(width: 951, height: 669, supportsArrangementView: true), .splitHorizontal)
        XCTAssertEqual(L.sessionArrangement(width: 951, height: 669, supportsArrangementView: false), .splitStack)
    }

    func testSessionArrangementWidePortraitUsesStack() {
        XCTAssertEqual(WerkLayout.sessionArrangement(width: 820, height: 1180, supportsArrangementView: true), .splitStack)
        XCTAssertEqual(WerkLayout.sessionArrangement(width: 760, height: 760, supportsArrangementView: true), .splitStack)
    }

    func testEmptyLayoutHasNoTrailingSpacing() {
        XCTAssertTrue(WerkLayout.masonryPlacement(heights: [], fullWidth: [], columns: 2, spacing: 22).isEmpty)
        XCTAssertEqual(WerkLayout.masonryHeight(heights: [], fullWidth: [], columns: 2, spacing: 22), 0)
    }
}
