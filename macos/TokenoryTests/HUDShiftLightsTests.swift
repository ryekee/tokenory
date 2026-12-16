// [INPUT]: F1 scale knots, tool-rate changes and cooling transitions.
// [OUTPUT]: Check that fill settles, peak hold ends and reduced motion snaps.
// [POS]: Deterministic tests independent of wall clock and screen refresh rate.
import XCTest
@testable import Tokenory

final class HUDShiftLightsTests: XCTestCase {
    func testScaleKnotsAndOverdrive() {
        for (i, speed) in [0.0, 20, 50, 100, 180, 300].enumerated() {
            XCTAssertEqual(HUDShiftLights.position(for: speed), Double(i) / 5, accuracy: 1e-8)
        }
        XCTAssertEqual(HUDShiftLights.position(for: 120), 0.65, accuracy: 1e-8)
        XCTAssertEqual(HUDShiftLights.position(for: 1_245), 1)
        XCTAssertEqual(HUDShiftLights.position(for: .nan), 0)
    }

    func testPeakReleasesAndStableRateStopsRefreshing() {
        var lights = HUDShiftLights()
        lights.set(speed: 300, animated: true, cooling: false)
        for i in 1...60 { lights.advance(now: Double(i) / 60, elapsed: 1 / 60, cooling: false) }
        XCTAssertFalse(lights.moving)
        lights.set(speed: 20, animated: true, cooling: false)
        for i in 61...90 { lights.advance(now: Double(i) / 60, elapsed: 1 / 60, cooling: false) }
        XCTAssertEqual(lights.peak, 1)
        XCTAssertTrue(lights.moving)
        for i in 91...420 { lights.advance(now: Double(i) / 60, elapsed: 1 / 60, cooling: false) }
        XCTAssertFalse(lights.moving)
        XCTAssertEqual(lights.fill, 0.2, accuracy: 1e-8)
        lights.set(speed: 0, animated: true, cooling: true)
        XCTAssertEqual(lights.peak, 0)
        for i in 421...480 { lights.advance(now: Double(i) / 60, elapsed: 1 / 60, cooling: true) }
        XCTAssertFalse(lights.moving)
        lights.set(speed: 100, animated: false, cooling: false)
        XCTAssertEqual(lights.fill, 0.6, accuracy: 1e-8)
        XCTAssertFalse(lights.moving)
    }
}
