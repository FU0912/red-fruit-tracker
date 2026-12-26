import XCTest
@testable import RedFruitTracker

final class PerformanceFrameMetricsTests: XCTestCase {
    func testDisplayJitterAndStallAreMeasuredAgainstTheExpectedRefreshInterval() {
        var metrics = PerformanceFrameMetrics()
        let refresh = 1.0 / 60

        metrics.add(interval: 0.017, expectedInterval: refresh)
        metrics.add(interval: 0.05, expectedInterval: refresh)
        metrics.add(interval: 0.13, expectedInterval: refresh)

        XCTAssertEqual(metrics.callbacks, 3)
        XCTAssertEqual(metrics.missedFrames, 9)
        XCTAssertEqual(metrics.slowIntervals, 2)
        XCTAssertEqual(metrics.stalls, 1)
        XCTAssertEqual(metrics.longestInterval, 0.13, accuracy: 0.0001)
        XCTAssertEqual(metrics.framesPerSecond, 3 / 0.197, accuracy: 0.01)
    }

    func testVariableRefreshDoesNotTreatAValidSlowerFrameAsDropped() {
        var metrics = PerformanceFrameMetrics()
        metrics.add(interval: 1.0 / 120, expectedInterval: 1.0 / 120)
        metrics.add(interval: 1.0 / 60, expectedInterval: 1.0 / 60)
        metrics.add(interval: 0, expectedInterval: 1.0 / 60)

        XCTAssertEqual(metrics.callbacks, 2)
        XCTAssertEqual(metrics.missedFrames, 0)
        XCTAssertEqual(metrics.framesPerSecond, 80, accuracy: 0.01)
    }
}
