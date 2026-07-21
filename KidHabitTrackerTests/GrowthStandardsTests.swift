import XCTest
@testable import KidHabitTracker

/// S4 unit tests for the WHO LMS percentile math (`GrowthStandardsService`).
///
/// The anchor numbers are medical reference values (impl spec S3.2.3):
/// * girls birth height M = 49.1477 cm  → P50
/// * boys  birth height M = 49.8842 cm, birth weight M = 3.3464 kg → P50
/// * boys  5y (1826d) height M ≈ 109.96 cm → P50
/// * weight-for-age has no WHO reference past 10y (rows null from 3682d) → nil
///
/// Loading goes through Bundle.main — the tests are hosted inside
/// KidHabitTracker.app, so the bundled JSON tables resolve exactly as in
/// production.
final class GrowthStandardsTests: XCTestCase {

    // MARK: Anchor checks — girls (P50 medians)

    func testGirlsBirthHeightMedianIsP50() {
        let p = GrowthStandardsService.percentile(
            kind: .height, value: 49.1477, ageDays: 0, gender: .female)
        XCTAssertNotNil(p)
        XCTAssertEqual(p!, 50.0, accuracy: 0.5)
    }

    func testGirlsKnownRowSpotChecks() throws {
        // Birth weight median (M = 3.2322).
        let pw = GrowthStandardsService.percentile(
            kind: .weight, value: 3.2322, ageDays: 0, gender: .female)
        XCTAssertEqual(try XCTUnwrap(pw), 50.0, accuracy: 0.5)

        // 5-year height median (row 1826: M = 109.4189).
        let ph = GrowthStandardsService.percentile(
            kind: .height, value: 109.4189, ageDays: 1826, gender: .female)
        XCTAssertEqual(try XCTUnwrap(ph), 50.0, accuracy: 0.5)

        // +1 SD at birth: L=1, S=0.0379 → X = M·(1+L·S·1) = 51.0104 cm,
        // which is WHO's published girls birth-length SD1 (~51.0). Must map
        // to Φ(1) ≈ 84.13%.
        let p1 = GrowthStandardsService.percentile(
            kind: .height, value: 49.1477 * 1.0379, ageDays: 0, gender: .female)
        XCTAssertEqual(try XCTUnwrap(p1), 84.13, accuracy: 0.5)

        // −1 SD at birth → Φ(−1) ≈ 15.87%.
        let pm1 = GrowthStandardsService.percentile(
            kind: .height, value: 49.1477 * (1 - 0.0379), ageDays: 0, gender: .female)
        XCTAssertEqual(try XCTUnwrap(pm1), 15.87, accuracy: 0.5)
    }

    // MARK: Anchor checks — boys (S3.2 data-verification anchors)

    func testBoysAnchors() throws {
        // Birth height M = 49.8842.
        let ph = GrowthStandardsService.percentile(
            kind: .height, value: 49.8842, ageDays: 0, gender: .male)
        XCTAssertEqual(try XCTUnwrap(ph), 50.0, accuracy: 0.5)

        // Birth weight M = 3.3464.
        let pw = GrowthStandardsService.percentile(
            kind: .weight, value: 3.3464, ageDays: 0, gender: .male)
        XCTAssertEqual(try XCTUnwrap(pw), 50.0, accuracy: 0.5)

        // 5y (1826d) height M = 109.9593 (spec anchor ≈ 110.0).
        let p5 = GrowthStandardsService.percentile(
            kind: .height, value: 109.9593, ageDays: 1826, gender: .male)
        XCTAssertEqual(try XCTUnwrap(p5), 50.0, accuracy: 0.5)
    }

    // MARK: L = 0 branch (log-normal special case)

    func testZScoreLZeroBranch() {
        // Neither bundled table carries an L=0 row, so the branch is
        // exercised directly: at L=0, Z = ln(value/M)/S.
        let lms = GrowthStandardsService.LMS(l: 0, m: 16.0, s: 0.1)

        // value = M → Z = 0 → P50.
        XCTAssertEqual(GrowthStandardsService.zScore(value: 16.0, lms: lms), 0.0, accuracy: 1e-12)
        XCTAssertEqual(GrowthStandardsService.standardNormalCDF(0), 0.5, accuracy: 1e-12)

        // value = M·e^(S·1.5) → Z = 1.5 exactly.
        let value = 16.0 * exp(0.1 * 1.5)
        XCTAssertEqual(GrowthStandardsService.zScore(value: value, lms: lms), 1.5, accuracy: 1e-9)
    }

    // MARK: Weight past age 10 → nil

    func testWeightPastAgeTenReturnsNil() throws {
        // First null wt row sits at 3682d (~10.08y); 3700d is safely past it.
        XCTAssertNil(GrowthStandardsService.percentile(
            kind: .weight, value: 35.0, ageDays: 3700, gender: .female))
        XCTAssertNil(GrowthStandardsService.percentile(
            kind: .weight, value: 35.0, ageDays: 3700, gender: .male))

        // Still valid just before the cutoff…
        XCTAssertNotNil(GrowthStandardsService.percentile(
            kind: .weight, value: 30.0, ageDays: 3600, gender: .female))
        // …and height keeps going past 10y.
        XCTAssertNotNil(GrowthStandardsService.percentile(
            kind: .height, value: 140.0, ageDays: 3700, gender: .female))

        // The table itself reports the shorter weight coverage.
        let wtMax = GrowthStandardsService.maxAgeDays(for: .weight, gender: .male)
        let htMax = GrowthStandardsService.maxAgeDays(for: .height, gender: .male)
        XCTAssertLessThan(try XCTUnwrap(wtMax), try XCTUnwrap(htMax))
    }

    // MARK: BMI

    func testBMIComputationAndPercentile() throws {
        // 100 cm / 16 kg → BMI 16.0 exactly.
        XCTAssertEqual(try XCTUnwrap(GrowthStandardsService.bmi(heightCm: 100, weightKg: 16)),
                       16.0, accuracy: 1e-12)
        // Degenerate height guards.
        XCTAssertNil(GrowthStandardsService.bmi(heightCm: 0, weightKg: 16))

        // BMI percentile is available at 5y and lands strictly inside (0, 100).
        let p = GrowthStandardsService.percentile(
            kind: .bmi, value: 15.3, ageDays: 1826, gender: .female)
        let unwrapped = try XCTUnwrap(p)
        XCTAssertGreaterThan(unwrapped, 0)
        XCTAssertLessThan(unwrapped, 100)
    }

    // MARK: Out-of-range ages → nil

    func testOutOfRangeAgeReturnsNil() {
        // Beyond the table's last row (6938d ≈ 19y).
        XCTAssertNil(GrowthStandardsService.percentile(
            kind: .height, value: 170.0, ageDays: 8000, gender: .female))
        XCTAssertNil(GrowthStandardsService.percentile(
            kind: .bmi, value: 21.0, ageDays: 8000, gender: .male))
        // Negative age.
        XCTAssertNil(GrowthStandardsService.percentile(
            kind: .height, value: 50.0, ageDays: -5, gender: .female))
        // Non-positive measurement.
        XCTAssertNil(GrowthStandardsService.percentile(
            kind: .height, value: 0, ageDays: 100, gender: .female))
    }

    // MARK: Reference band round-trip (curve inversion ↔ percentile)

    func testReferenceCurveRoundTripsThroughPercentile() throws {
        // X = M·(1+L·S·z)^(1/L) inverted back through the forward LMS math
        // must land on the original percentile — across the chart's actual
        // band lines and a realistic age span (1y–5y).
        let points = GrowthStandardsService.referenceCurve(
            kind: .height, gender: .female,
            percentiles: [3, 15, 50, 85, 97],
            ageDaysRange: 365...1826
        )
        XCTAssertFalse(points.isEmpty)
        // Down-sampling cap: ≤ maxPointsPerCurve (+ appended endpoint).
        let perCurve = Dictionary(grouping: points, by: \.percentile)
        XCTAssertEqual(perCurve.keys.count, 5)
        for (_, curve) in perCurve {
            XCTAssertLessThanOrEqual(curve.count, 121)
        }

        for point in points {
            let back = GrowthStandardsService.percentile(
                kind: .height,
                value: point.value,
                ageDays: Int(point.ageDays.rounded()),
                gender: .female
            )
            XCTAssertEqual(try XCTUnwrap(back), point.percentile, accuracy: 0.5,
                           "round-trip drifted at ageDays \(point.ageDays), P\(point.percentile)")
        }
    }
}
