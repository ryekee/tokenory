// [INPUT]: Active conversation counts and rounded speed strings.
// [OUTPUT]: Verify the five mechanical flags and the counter beyond the scale limit.
import XCTest
@testable import Tokenory

final class RamsDialTests: XCTestCase {
    func testShutterTiers() {
        XCTAssertEqual(RamsDial.tiers(count: 0), [0, 0, 0, 0, 0])
        XCTAssertEqual(RamsDial.tiers(count: 1), [1, 0, 0, 0, 0])
        XCTAssertEqual(RamsDial.tiers(count: 3), [1, 1, 1, 0, 0])
        XCTAssertEqual(RamsDial.tiers(count: 6), [2, 1, 1, 1, 1])
        XCTAssertEqual(RamsDial.tiers(count: 12), [3, 3, 2, 2, 2])
        XCTAssertEqual(RamsDial.tiers(count: 200), [3, 3, 3, 3, 3])
    }

    func testCounterPreservesOverdrive() {
        XCTAssertEqual(RamsDial.counter("0"), "000")
        XCTAssertEqual(RamsDial.counter("32"), "032")
        XCTAssertEqual(RamsDial.counter("999"), "999")
        XCTAssertEqual(RamsDial.counter("1245"), "1245")
    }
}
