import XCTest
@testable import InfuseCore

/// 记住播放位置、双击累计、视频方向。
final class PlaybackTests: XCTestCase {
    func testPositionToStore() {
        XCTAssertEqual(PlaybackProgress.positionToStore(position: 30, duration: 100), 30)
        XCTAssertEqual(PlaybackProgress.positionToStore(position: 98.9, duration: 100), 98.9)
        XCTAssertNil(PlaybackProgress.positionToStore(position: 99.5, duration: 100), "离结尾不到 1 秒算看完，下次从头")
        XCTAssertNil(PlaybackProgress.positionToStore(position: 100, duration: 100))
        XCTAssertNil(PlaybackProgress.positionToStore(position: 0, duration: 100))
        XCTAssertNil(PlaybackProgress.positionToStore(position: -3, duration: 100))
        XCTAssertNil(PlaybackProgress.positionToStore(position: .nan, duration: 100))
        XCTAssertEqual(PlaybackProgress.positionToStore(position: 50, duration: 0), 50, "时长未知时照样记住")
    }

    func testProgressFraction() {
        XCTAssertEqual(PlaybackProgress.fraction(position: 25, duration: 100), 0.25)
        XCTAssertEqual(PlaybackProgress.fraction(position: 97, duration: 100), 0.97)
        XCTAssertNil(PlaybackProgress.fraction(position: 98, duration: 100), "快看完了不画进度条")
        XCTAssertNil(PlaybackProgress.fraction(position: 150, duration: 100))
        XCTAssertNil(PlaybackProgress.fraction(position: nil, duration: 100))
        XCTAssertNil(PlaybackProgress.fraction(position: 0, duration: 100))
        XCTAssertNil(PlaybackProgress.fraction(position: 10, duration: 0))
    }

    func testDoubleTapAccumulates() {
        var taps = DoubleTapAccumulator()
        XCTAssertEqual(taps.register(forward: true), 10)
        XCTAssertEqual(taps.register(forward: true), 20)
        XCTAssertEqual(taps.register(forward: false), -10, "换方向从头算")
        XCTAssertEqual(taps.register(forward: false), -20)
        XCTAssertEqual(taps.register(forward: true), 10)
        taps.reset()
        XCTAssertEqual(taps.total, 0)
    }

    func testVideoShape() {
        XCTAssertEqual(VideoShape(width: 1920, height: 1080), .landscape)
        XCTAssertEqual(VideoShape(width: 1080, height: 1920), .portrait)
        XCTAssertEqual(VideoShape(width: 720, height: 720), .square)
        XCTAssertEqual(VideoShape(width: 0, height: 0), .square)
    }
}
