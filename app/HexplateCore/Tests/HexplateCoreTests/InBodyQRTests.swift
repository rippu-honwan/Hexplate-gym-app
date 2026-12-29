import XCTest
@testable import HexplateCore

final class InBodyQRTests: XCTestCase {
    /// A made-up scan written into a blank record at the 270S offsets.
    static func payload(_ overrides: [Int: String] = [:]) -> String {
        var fields: [Int: String] = [
            0: "270S-00000000000!!!!", 50: "17500300M", 59: "20260102093000",
            73: "0118", 85: "0440", 97: "0150", 109: "0438", 121: "0600", 125: "0750", 141: "0337", 154: "0245", 158: "0200",
            162: "079", 184: "1666", 188: "0088", 200: "06", 323: "0564",
            347: "0320", 351: "0310", 355: "0255", 359: "0860", 363: "0850",
            367: "0009", 371: "0010", 375: "0078", 379: "0021", 383: "0022", 395: "0845", 399: "0076", 412: "0065",
        ]
        fields.merge(overrides) { _, new in new }
        var record = [Character](repeating: "0", count: 455)
        for (offset, text) in fields { record.replaceSubrange(offset..<offset + text.count, with: Array(text)) }
        return "https://qrcode.inbody.com?IBData=" + String(record)
    }

    func testParsesPayload() throws {
        let r = try XCTUnwrap(BodyScanReading.parse(Self.payload()))
        XCTAssertEqual(r.day, "2026-01-02")
        XCTAssertEqual(r.weightKg, 75.0)
        let expected: [String: Double] = [
            "bodyFat": 20.0, "scale-fatMass": 15.0, "scale-visceral": 6, "scale-muscleMass": 56.4,
            "scale-muscle": 33.7, "scale-water": 43.8, "scale-smi": 7.6, "scale-bmi": 24.5, "scale-bmr": 1666,
            "scale-muscleArmR": 3.20, "scale-muscleArmL": 3.10, "scale-muscleTrunk": 25.5,
            "scale-muscleLegR": 8.60, "scale-muscleLegL": 8.50,
            "scale-fatFree": 60.0, "scale-protein": 11.8, "scale-mineral": 4.40, "scale-whr": 0.88,
            "scale-waist": 84.5, "scale-score": 79, "scale-phaseAngle": 6.5,
            "scale-fatMassArmR": 0.9, "scale-fatMassArmL": 1.0, "scale-fatMassTrunk": 7.8,
            "scale-fatMassLegR": 2.1, "scale-fatMassLegL": 2.2,
        ]
        XCTAssertEqual(r.values.count, expected.count)
        for (k, v) in expected { XCTAssertEqual(r.values[k] ?? .nan, v, accuracy: 1e-9, k) }
    }

    func testEverySliceIsACompositionField() {
        let ids = Set(BodyData.compositionFields.map(\.id))
        for s in InBodyQR.slices { XCTAssertTrue(ids.contains(s.id), s.id) }
    }

    func testRejectsInconsistentReadings() {
        XCTAssertNil(InBodyQR.parse(Self.payload([97: "0250"])), "fat mass does not add up to weight")
        XCTAssertNil(InBodyQR.parse(Self.payload([154: "0300"])), "BMI does not match weight and height")
        XCTAssertNil(InBodyQR.parse(Self.payload([347: "0920"])), "limbs do not match SMI")
        XCTAssertNil(InBodyQR.parse(Self.payload([50: "0000"])), "no height")
    }

    func testRejectsForeignOrMalformedPayloads() {
        XCTAssertNil(InBodyQR.parse("https://qrcode.inbody.com"))
        XCTAssertNil(InBodyQR.parse(Self.payload().replacingOccurrences(of: "qrcode.inbody.com", with: "example.com")))
        XCTAssertNil(InBodyQR.parse(Self.payload([0: "770S-"])), "other models may use another layout")
        XCTAssertNil(InBodyQR.parse(String(Self.payload().prefix(300))), "truncated")
    }

    func testUnmeasuredReadingsAreLeftOut() throws {
        let r = try XCTUnwrap(InBodyQR.parse(Self.payload([395: "0000", 412: "!!!!"])))
        XCTAssertNil(r.values["scale-waist"])
        XCTAssertNil(r.values["scale-phaseAngle"])
        XCTAssertEqual(r.values["scale-smi"], 7.6)
        XCTAssertNil(InBodyQR.parse(Self.payload([359: "!!!!"])), "a cross-checked reading is missing")
    }

    func testInvalidDateYieldsNilDay() throws {
        let r = try XCTUnwrap(InBodyQR.parse(Self.payload([59: "20261340"])))
        XCTAssertNil(r.day)
    }

    func testSharedEntryPointStillReadsDF870() {
        XCTAssertEqual(BodyScanReading.parse(DF870QRTests.sample), DF870QR.parse(DF870QRTests.sample))
        XCTAssertNotNil(BodyScanReading.parse(DF870QRTests.sample))
        XCTAssertNil(BodyScanReading.parse("https://example.com"))
    }
}
