import XCTest
@testable import HexplateCore

final class DF870QRTests: XCTestCase {
    static let sample = "DF870&WT=69.40&BI=24.0&BP=20.8&FB=14.40&CP=22.0&DP=23.3&EP=21.7&FP=20.8&VF=60&WX=25.40&WK=1.70&WL=1.55&WM=6.25&WN=6.05&BV=2.70&WV=40.25&BL=1579&BN=1666&LB=4&LC=5&NE=5&NF=6&NG=6&NH=5&LF=4&LK=3&WA=0&HI=170.0&AG=22&SE=1&SY=2026&SM=11&SD=18&BJ=2&SS=21.60&SI=7.5&OI=0&OJ=0&"

    func testParsesSamplePayload() throws {
        let r = try XCTUnwrap(DF870QR.parse(Self.sample))
        XCTAssertEqual(r.day, "2026-11-18")
        XCTAssertEqual(r.weightKg, 69.4)
        let expected: [String: Double] = [
            "bodyFat": 20.8, "scale-fatMass": 14.4, "scale-visceral": 6.0, "scale-muscle": 25.4,
            "scale-bone": 2.7, "scale-water": 40.25, "scale-smi": 7.5, "scale-bmi": 24.0, "scale-bmr": 1579,
            "scale-fatArmR": 22.0, "scale-fatArmL": 23.3, "scale-fatLegR": 21.7, "scale-fatLegL": 20.8,
            "scale-muscleArmR": 1.70, "scale-muscleArmL": 1.55, "scale-muscleLegR": 6.25, "scale-muscleLegL": 6.05,
        ]
        XCTAssertEqual(r.values.count, expected.count)
        for (k, v) in expected { XCTAssertEqual(r.values[k] ?? .nan, v, accuracy: 1e-9, k) }
    }

    func testEveryMappedIdIsACompositionField() {
        let ids = Set(BodyData.compositionFields.map(\.id))
        for (_, target) in DF870QR.fieldMap { XCTAssertTrue(ids.contains(target.id), target.id) }
    }

    func testRejectsForeignOrEmptyPayloads() {
        XCTAssertNil(DF870QR.parse("https://example.com"))
        XCTAssertNil(DF870QR.parse("DF870&"))
        XCTAssertNil(DF870QR.parse("DF870&HI=170.0&AG=22&"))
    }

    func testInvalidDateYieldsNilDay() throws {
        let r = try XCTUnwrap(DF870QR.parse("DF870&WT=70.0&SY=2026&SM=13&SD=40&"))
        XCTAssertNil(r.day)
        XCTAssertEqual(r.weightKg, 70.0)
    }
}
