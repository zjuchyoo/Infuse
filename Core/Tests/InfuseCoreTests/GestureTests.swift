import XCTest
@testable import InfuseCore

final class GestureTests: XCTestCase {
    func testPanAxisFromMovement() {
        XCTAssertEqual(PanAxis.decide(dx: 12, dy: 3, velocityX: 0, velocityY: 0), .horizontal)
        XCTAssertEqual(PanAxis.decide(dx: -12, dy: 5, velocityX: 0, velocityY: 0), .horizontal)
        XCTAssertEqual(PanAxis.decide(dx: 3, dy: -11, velocityX: 0, velocityY: 0), .vertical)
        XCTAssertEqual(PanAxis.decide(dx: -2, dy: 10, velocityX: 0, velocityY: 0), .vertical)
        // 正好斜 45° 算上下滑（左半屏调亮度）
        XCTAssertEqual(PanAxis.decide(dx: 8, dy: 8, velocityX: 0, velocityY: 0), .vertical)
    }

    func testPanAxisFallsBackToVelocityWhenMovementIsUnknown() {
        XCTAssertEqual(PanAxis.decide(dx: 0, dy: 0, velocityX: 640, velocityY: 30), .horizontal)
        XCTAssertEqual(PanAxis.decide(dx: 0.4, dy: -0.2, velocityX: -500, velocityY: 80), .horizontal)
        XCTAssertEqual(PanAxis.decide(dx: 0, dy: 0, velocityX: 20, velocityY: -300), .vertical)
    }

    func testMovementWinsOverVelocity() {
        // 手指已经明显横着走了，就算这一刻速度偏竖也算左右滑
        XCTAssertEqual(PanAxis.decide(dx: 15, dy: 2, velocityX: 10, velocityY: 900), .horizontal)
        XCTAssertEqual(PanAxis.decide(dx: 1, dy: -14, velocityX: 800, velocityY: 0), .vertical)
    }

    func testInitialOrientationFollowsVideo() {
        XCTAssertEqual(PlayerOrientation.initial(for: VideoShape(width: 1920, height: 1080)), .landscape)
        XCTAssertEqual(PlayerOrientation.initial(for: VideoShape(width: 1080, height: 1920)), .portrait)
        XCTAssertEqual(PlayerOrientation.initial(for: VideoShape(width: 1080, height: 1080)), .portrait)
        // 不知道尺寸时先竖屏
        XCTAssertEqual(PlayerOrientation.initial(for: VideoShape(width: 0, height: 0)), .portrait)
    }

    func testRotateButton() {
        XCTAssertEqual(PlayerOrientation.portrait.toggled, .landscape)
        XCTAssertEqual(PlayerOrientation.landscape.toggled, .portrait)
        XCTAssertEqual(PlayerOrientation.portrait.buttonTitle, "横屏")
        XCTAssertEqual(PlayerOrientation.landscape.buttonTitle, "竖屏")
    }
}
