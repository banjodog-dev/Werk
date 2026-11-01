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

    func testEmptyLayoutHasNoTrailingSpacing() {
        XCTAssertTrue(WerkLayout.masonryPlacement(heights: [], fullWidth: [], columns: 2, spacing: 22).isEmpty)
        XCTAssertEqual(WerkLayout.masonryHeight(heights: [], fullWidth: [], columns: 2, spacing: 22), 0)
    }
}
