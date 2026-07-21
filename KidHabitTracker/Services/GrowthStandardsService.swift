import Foundation

/// WHO growth-standard percentile math (S3.3).
///
/// Pure logic over the bundled LMS tables — no SwiftData, no UI, no network —
/// so unit tests can call `percentile`/`referenceCurve` directly.
///
/// Data source: `Resources/GrowthStandards/who_lms_{girls,boys}.json`,
/// extracted from growth.healthinfo.tw growth_data.htm (WHO Child Growth
/// Standards 0–5y stitched to the WHO Growth Reference 5–19y, in days).
/// Layout: `{source, unit: "age_days", rows: [{age_days, wt:[L,M,S],
/// ht:[L,M,S], bmi:[L,M,S]}]}` — `wt` is `[null,null,null]` beyond age 10
/// (WHO publishes no weight-for-age reference past 10y; BMI takes over).
///
/// Math (LMS method, Cole 1990):
///   Z = ((value/M)^L − 1) / (L·S)   when L ≠ 0
///   Z = ln(value/M) / S             when L = 0
///   percentile = Φ(Z) × 100         (standard normal CDF via erf)
/// Reference curves invert it:  X = M·(1 + L·S·z)^(1/L), or M·e^(S·z) at L=0.
enum GrowthStandardsService {

    // MARK: Types

    enum Kind {
        case height
        case weight
        case bmi
    }

    struct LMS {
        let l: Double
        let m: Double
        let s: Double
    }

    struct Row {
        let ageDays: Double
        let wt: LMS?
        let ht: LMS?
        let bmi: LMS?

        func lms(for kind: Kind) -> LMS? {
            switch kind {
            case .height: return ht
            case .weight: return wt
            case .bmi: return bmi
            }
        }
    }

    /// One point of a WHO reference curve (for chart bands).
    struct CurvePoint: Identifiable {
        let ageDays: Double
        /// Which reference line this point belongs to (3/15/50/85/97…).
        let percentile: Double
        let value: Double

        var id: String { "\(percentile)|\(ageDays)" }
    }

    // MARK: Table loading (lazy, per-gender cache)

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [Gender: [Row]] = [:]

    private struct TableFile: Decodable {
        struct RawRow: Decodable {
            let age_days: Double
            let wt: [Double?]
            let ht: [Double?]
            let bmi: [Double?]
        }
        let source: String
        let unit: String
        let rows: [RawRow]
    }

    /// Rows for a gender, sorted by age. Loaded from the bundle once and
    /// cached. Returns [] when the resource is missing (defensive — the
    /// files ship in the app bundle).
    static func table(for gender: Gender) -> [Row] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cache[gender] { return cached }

        let name = gender == .female ? "who_lms_girls" : "who_lms_boys"
        // xcodegen groups flatten folder structure into the bundle root, so
        // try the subdirectory first, then the root.
        let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "GrowthStandards")
            ?? Bundle.main.url(forResource: name, withExtension: "json")
        guard let url,
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(TableFile.self, from: data)
        else {
            assertionFailure("WHO LMS table \(name).json missing from bundle")
            cache[gender] = []
            return []
        }

        func lms(_ triple: [Double?]) -> LMS? {
            guard triple.count == 3,
                  let l = triple[0], let m = triple[1], let s = triple[2]
            else { return nil }
            return LMS(l: l, m: m, s: s)
        }

        let rows = file.rows
            .map { Row(ageDays: $0.age_days, wt: lms($0.wt), ht: lms($0.ht), bmi: lms($0.bmi)) }
            .sorted { $0.ageDays < $1.ageDays }
        cache[gender] = rows
        return rows
    }

    /// Oldest age (in days) the table covers for a kind — weight stops at
    /// 10y (WHO switches to BMI), height/BMI run to 19y. The UI uses this
    /// to explain a nil weight percentile for older kids.
    static func maxAgeDays(for kind: Kind, gender: Gender) -> Double? {
        table(for: gender).last(where: { $0.lms(for: kind) != nil })?.ageDays
    }

    // MARK: LMS interpolation

    /// L/M/S at `ageDays`, linearly interpolated between the two nearest
    /// rows. nil when the age falls outside the range where this kind has
    /// data (younger than row 0, older than the last non-null row, or in
    /// the gap right after weight data ends).
    static func interpolatedLMS(kind: Kind, ageDays: Double, gender: Gender) -> LMS? {
        let rows = table(for: gender)
        guard !rows.isEmpty, ageDays >= 0 else { return nil }

        // Binary search for the insertion point of ageDays.
        var lo = 0, hi = rows.count - 1
        if ageDays < rows[lo].ageDays || ageDays > rows[hi].ageDays { return nil }
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].ageDays < ageDays { lo = mid + 1 } else { hi = mid }
        }
        // rows[lo] is the first row with age >= ageDays.
        let upper = rows[lo]
        if upper.ageDays == ageDays { return upper.lms(for: kind) }
        let lower = rows[lo - 1]
        guard let a = lower.lms(for: kind), let b = upper.lms(for: kind) else { return nil }

        let span = upper.ageDays - lower.ageDays
        guard span > 0 else { return a }
        let t = (ageDays - lower.ageDays) / span
        return LMS(
            l: a.l + (b.l - a.l) * t,
            m: a.m + (b.m - a.m) * t,
            s: a.s + (b.s - a.s) * t
        )
    }

    // MARK: Percentile (measurement → P value)

    /// WHO percentile (0–100) of `value` for a child of `ageDays`/`gender`.
    /// nil when out of the table's age range for this kind (including
    /// weight past age 10 — the caller shows "10 歲後 WHO 改以 BMI 評估").
    static func percentile(kind: Kind, value: Double, ageDays: Int, gender: Gender) -> Double? {
        guard value > 0,
              let lms = interpolatedLMS(kind: kind, ageDays: Double(ageDays), gender: gender)
        else { return nil }
        let z = zScore(value: value, lms: lms)
        return standardNormalCDF(z) * 100
    }

    /// LMS z-score (Cole's method).
    static func zScore(value: Double, lms: LMS) -> Double {
        if lms.l != 0 {
            return (pow(value / lms.m, lms.l) - 1) / (lms.l * lms.s)
        }
        return log(value / lms.m) / lms.s
    }

    /// Standard normal CDF via the error function.
    static func standardNormalCDF(_ z: Double) -> Double {
        0.5 * (1 + erf(z / 2.0.squareRoot()))
    }

    // MARK: Reference curves (percentile → measurement, for chart bands)

    /// Points of the WHO reference lines for the given percentiles across
    /// `ageDaysRange`, down-sampled to ~`maxPointsPerCurve` per line.
    /// Value at percentile p inverts the LMS transform:
    /// X = M·(1 + L·S·z)^(1/L) (L ≠ 0) or M·e^(S·z) (L = 0), z = Φ⁻¹(p/100).
    static func referenceCurve(
        kind: Kind,
        gender: Gender,
        percentiles: [Double] = [3, 15, 50, 85, 97],
        ageDaysRange: ClosedRange<Double>,
        maxPointsPerCurve: Int = 120
    ) -> [CurvePoint] {
        let rows = table(for: gender)
        // Sample at the table's own grid inside the range (plus exact
        // endpoints via interpolation) so curves follow the data faithfully.
        var sampleAges = rows
            .filter { ageDaysRange.contains($0.ageDays) && $0.lms(for: kind) != nil }
            .map(\.ageDays)
        guard !sampleAges.isEmpty else { return [] }
        if sampleAges.count > maxPointsPerCurve {
            let stride = Double(sampleAges.count) / Double(maxPointsPerCurve)
            var picked: [Double] = []
            var i = 0.0
            while Int(i) < sampleAges.count {
                picked.append(sampleAges[Int(i)])
                i += stride
            }
            if picked.last != sampleAges.last { picked.append(sampleAges.last!) }
            sampleAges = picked
        }
        if let first = sampleAges.first, first > ageDaysRange.lowerBound,
           interpolatedLMS(kind: kind, ageDays: ageDaysRange.lowerBound, gender: gender) != nil {
            sampleAges.insert(ageDaysRange.lowerBound, at: 0)
        }
        if let last = sampleAges.last, last < ageDaysRange.upperBound,
           interpolatedLMS(kind: kind, ageDays: ageDaysRange.upperBound, gender: gender) != nil {
            sampleAges.append(ageDaysRange.upperBound)
        }

        var points: [CurvePoint] = []
        for p in percentiles {
            let z = inverseStandardNormalCDF(p / 100)
            for age in sampleAges {
                guard let lms = interpolatedLMS(kind: kind, ageDays: age, gender: gender) else { continue }
                let value: Double
                if lms.l != 0 {
                    value = lms.m * pow(1 + lms.l * lms.s * z, 1 / lms.l)
                } else {
                    value = lms.m * exp(lms.s * z)
                }
                points.append(CurvePoint(ageDays: age, percentile: p, value: value))
            }
        }
        return points
    }

    /// Inverse standard normal CDF (Acklam's rational approximation,
    /// |relative error| < 1.15e-9 — far below chart pixel resolution).
    static func inverseStandardNormalCDF(_ p: Double) -> Double {
        precondition(p > 0 && p < 1, "p must be in (0,1)")
        let a: [Double] = [-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
                           1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00]
        let b: [Double] = [-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
                           6.680131188771972e+01, -1.328068155288572e+01]
        let c: [Double] = [-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
                           -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00]
        let d: [Double] = [7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
                           3.754408661907416e+00]
        let pLow = 0.02425
        if p < pLow {
            let q = (-2 * log(p)).squareRoot()
            return (((((c[0]*q + c[1])*q + c[2])*q + c[3])*q + c[4])*q + c[5])
                 / ((((d[0]*q + d[1])*q + d[2])*q + d[3])*q + 1)
        }
        if p <= 1 - pLow {
            let q = p - 0.5
            let r = q * q
            return (((((a[0]*r + a[1])*r + a[2])*r + a[3])*r + a[4])*r + a[5]) * q
                 / (((((b[0]*r + b[1])*r + b[2])*r + b[3])*r + b[4])*r + 1)
        }
        let q = (-2 * log(1 - p)).squareRoot()
        return -(((((c[0]*q + c[1])*q + c[2])*q + c[3])*q + c[4])*q + c[5])
              / ((((d[0]*q + d[1])*q + d[2])*q + d[3])*q + 1)
    }

    // MARK: BMI

    /// BMI from same-day height+weight. (kg / m²)
    static func bmi(heightCm: Double, weightKg: Double) -> Double? {
        guard heightCm > 0 else { return nil }
        let heightM = heightCm / 100
        return weightKg / (heightM * heightM)
    }
}
