import XCTest
@testable import InfuseCore

/// 亮度 0～200% 和画面增亮曲线。
final class BrightnessTests: XCTestCase {
    // MARK: - 亮度百分比

    func testGestureChangesTotal() {
        XCTAssertEqual(BrightnessLevel.total(start: 50, dragUp: 200, maxTotal: 200), 80)
        XCTAssertEqual(BrightnessLevel.total(start: 50, dragUp: -200, maxTotal: 200), 20)
        XCTAssertEqual(BrightnessLevel.total(start: 50, dragUp: -1000, maxTotal: 200), 0)
        XCTAssertEqual(BrightnessLevel.total(start: 150, dragUp: 2000, maxTotal: 200), 200)
        XCTAssertEqual(BrightnessLevel.total(start: 90, dragUp: 2000, maxTotal: 100), 100, "不能增亮时最多 100%")
    }

    func testSplitIntoScreenAndBoost() {
        XCTAssertEqual(BrightnessLevel.screenBrightness(total: 50), 0.5)
        XCTAssertEqual(BrightnessLevel.screenBrightness(total: 150), 1, "超过 100% 时屏幕保持最亮")
        XCTAssertEqual(BrightnessLevel.screenBrightness(total: -5), 0)
        XCTAssertEqual(BrightnessLevel.boostStrength(total: 100), 0)
        XCTAssertEqual(BrightnessLevel.boostStrength(total: 150), 0.5)
        XCTAssertEqual(BrightnessLevel.boostStrength(total: 200), 1)
        XCTAssertEqual(BrightnessLevel.boostStrength(total: 260), 1)
    }

    func testTotalFromScreenAndBoost() {
        XCTAssertEqual(BrightnessLevel.total(screenBrightness: 0.42, boostStrength: 0), 42)
        XCTAssertEqual(BrightnessLevel.total(screenBrightness: 1, boostStrength: 0.5), 150)
        XCTAssertEqual(BrightnessLevel.total(screenBrightness: 0.3, boostStrength: 1), 200)
    }

    // MARK: - 增亮曲线

    private let samples: [Double] = [0, 0.02, 0.05, 0.1, 0.2, 0.3, 0.45, 0.6, 0.75, 0.9, 0.97, 1]

    func testNoBoostIsIdentity() {
        for r in samples {
            for g in [0.0, 0.33, 0.8] {
                let out = BrightnessBoost.apply(red: r, green: g, blue: 0.5, strength: 0)
                XCTAssertEqual(out.red, r, accuracy: 1e-9)
                XCTAssertEqual(out.green, g, accuracy: 1e-9)
                XCTAssertEqual(out.blue, 0.5, accuracy: 1e-9)
            }
        }
    }

    func testBlackStaysBlack() {
        for strength in [0.0, 0.25, 0.5, 1.0] {
            let out = BrightnessBoost.apply(red: 0, green: 0, blue: 0, strength: strength)
            XCTAssertEqual(out.red, 0)
            XCTAssertEqual(out.green, 0)
            XCTAssertEqual(out.blue, 0)
        }
    }

    func testDarkTonesGetExposureGainNotGammaLift() {
        // 200%：线性光 ×4，相当于 sRGB 值 × 4^(1/2.2) ≈ 1.878，整体变亮而不是发灰。
        let ratio = pow(4.0, 1 / 2.2)
        for value in [0.02, 0.05, 0.1, 0.2] {
            let out = BrightnessBoost.apply(red: value, green: value, blue: value, strength: 1)
            XCTAssertEqual(out.red / value, ratio, accuracy: 1e-6)
        }
        let midGray = BrightnessBoost.apply(red: 0.3, green: 0.3, blue: 0.3, strength: 1)
        XCTAssertEqual(midGray.red, 0.5634, accuracy: 0.001)
    }

    func testHighlightsAreEasedInsteadOfClipped() {
        let nearWhite = BrightnessBoost.apply(red: 0.9, green: 0.9, blue: 0.9, strength: 1)
        let white = BrightnessBoost.apply(red: 1, green: 1, blue: 1, strength: 1)
        XCTAssertLessThan(nearWhite.red, white.red, "高光之间仍有层次")
        XCTAssertLessThan(white.red, 1, "不会过曝成一片死白")
        XCTAssertGreaterThan(nearWhite.red, 0.99)
    }

    func testOutputStaysInRangeAndMonotonic() {
        for strength in [0.1, 0.25, 0.5, 0.75, 1.0] {
            var previous = -1.0
            for step in 0...200 {
                let value = Double(step) / 200
                let out = BrightnessBoost.apply(red: value, green: value, blue: value, strength: strength)
                XCTAssertGreaterThanOrEqual(out.red, previous, "亮度 \(value) 强度 \(strength)")
                XCTAssertLessThanOrEqual(out.red, 1)
                previous = out.red
            }
            for r in samples {
                for b in samples {
                    let out = BrightnessBoost.apply(red: r, green: 0.4, blue: b, strength: strength)
                    for channel in [out.red, out.green, out.blue] {
                        XCTAssertGreaterThanOrEqual(channel, 0)
                        XCTAssertLessThanOrEqual(channel, 1)
                    }
                }
            }
        }
    }

    func testStrongerBoostIsBrighter() {
        var previous = 0.0
        for strength in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let out = BrightnessBoost.apply(red: 0.25, green: 0.25, blue: 0.25, strength: strength)
            XCTAssertGreaterThan(out.red, previous)
            previous = out.red
        }
    }

    func testStrengthIsClamped() {
        let over = BrightnessBoost.apply(red: 0.4, green: 0.5, blue: 0.6, strength: 3)
        let max = BrightnessBoost.apply(red: 0.4, green: 0.5, blue: 0.6, strength: 1)
        XCTAssertEqual(over.red, max.red)
        let under = BrightnessBoost.apply(red: 0.4, green: 0.5, blue: 0.6, strength: -1)
        XCTAssertEqual(under.green, 0.5, accuracy: 1e-9)
    }

    // MARK: - 颜色立方体（给 Core Image 用）

    func testCubeLayoutMatchesCurve() {
        let n = 4
        let cube = BrightnessBoost.cube(strength: 0.7, dimension: n)
        XCTAssertEqual(cube.count, n * n * n * 4)
        // 红色变化最快，其次绿色，最后蓝色。
        let (r, g, b) = (1, 2, 3)
        let index = ((b * n + g) * n + r) * 4
        let expected = BrightnessBoost.apply(red: 1.0 / 3, green: 2.0 / 3, blue: 1, strength: 0.7)
        XCTAssertEqual(Double(cube[index]), expected.red, accuracy: 1e-6)
        XCTAssertEqual(Double(cube[index + 1]), expected.green, accuracy: 1e-6)
        XCTAssertEqual(Double(cube[index + 2]), expected.blue, accuracy: 1e-6)
        XCTAssertEqual(cube[index + 3], 1)
        for i in stride(from: 3, to: cube.count, by: 4) {
            XCTAssertEqual(cube[i], 1, "不透明")
        }
    }

    func testCubeWithoutBoostIsIdentity() {
        let n = 8
        let cube = BrightnessBoost.cube(strength: 0, dimension: n)
        var index = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    XCTAssertEqual(Double(cube[index]), Double(r) / Double(n - 1), accuracy: 1e-6)
                    XCTAssertEqual(Double(cube[index + 1]), Double(g) / Double(n - 1), accuracy: 1e-6)
                    XCTAssertEqual(Double(cube[index + 2]), Double(b) / Double(n - 1), accuracy: 1e-6)
                    index += 4
                }
            }
        }
    }
}
