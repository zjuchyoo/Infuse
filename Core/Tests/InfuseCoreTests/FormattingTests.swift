import XCTest
@testable import InfuseCore

final class FormattingTests: XCTestCase {
    func testClockDropsPartialSecondsLikeAndroid() {
        XCTAssertEqual(TimeFormat.clock(0), "0:00")
        XCTAssertEqual(TimeFormat.clock(9.9), "0:09")
        XCTAssertEqual(TimeFormat.clock(65), "1:05")
        XCTAssertEqual(TimeFormat.clock(600), "10:00")
        XCTAssertEqual(TimeFormat.clock(3_723), "1:02:03")
        XCTAssertEqual(TimeFormat.clock(36_000), "10:00:00")
    }

    func testClockIgnoresInvalidValues() {
        XCTAssertEqual(TimeFormat.clock(-5), "0:00")
        XCTAssertEqual(TimeFormat.clock(.nan), "0:00")
        XCTAssertEqual(TimeFormat.clock(.infinity), "0:00")
    }

    func testDeltaShowsSign() {
        XCTAssertEqual(TimeFormat.delta(12), "+0:12")
        XCTAssertEqual(TimeFormat.delta(0), "+0:00")
        XCTAssertEqual(TimeFormat.delta(-65), "-1:05")
    }

    func testSizeMatchesAndroid() {
        XCTAssertNil(SizeFormat.string(bytes: 0))
        XCTAssertNil(SizeFormat.string(bytes: -1))
        XCTAssertEqual(SizeFormat.string(bytes: 500), "1 KB")
        XCTAssertEqual(SizeFormat.string(bytes: 98_304), "96 KB")
        XCTAssertEqual(SizeFormat.string(bytes: 999_999), "976 KB")
        XCTAssertEqual(SizeFormat.string(bytes: 860_000_000), "820 MB")
        XCTAssertEqual(SizeFormat.string(bytes: 1_288_490_189), "1.2 GB")
    }

    func testResolutionUsesShortSide() {
        XCTAssertNil(ResolutionLabel.label(width: 0, height: 0))
        XCTAssertEqual(ResolutionLabel.label(width: 3840, height: 2160), "4K")
        XCTAssertEqual(ResolutionLabel.label(width: 2560, height: 1440), "2K")
        XCTAssertEqual(ResolutionLabel.label(width: 1920, height: 1080), "1080p")
        XCTAssertEqual(ResolutionLabel.label(width: 1080, height: 1920), "1080p")
        XCTAssertEqual(ResolutionLabel.label(width: 1280, height: 720), "720p")
        XCTAssertEqual(ResolutionLabel.label(width: 854, height: 480), "480p")
        XCTAssertEqual(ResolutionLabel.label(width: 640, height: 360), "360p")
    }
}
