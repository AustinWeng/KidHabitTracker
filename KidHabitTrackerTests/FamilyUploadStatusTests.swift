import XCTest
import CloudKit
@testable import KidHabitTracker

/// 1.17 第 2 個 PR（SYNC_1.17_DECISION §五）：
///
/// 1. FamilyUploadRejection——寫回 family-<code> 的錯誤算不算「成員沒有寫入權限」的決策表。
/// 2. FamilySnapshotSizeCheck——700 KB 預警門檻與 1 MB 上限的邊界。
/// 3. 新文案三語齊全、舊的「任何資料變更都會自動推送」footer 已從 catalog 移除。
///
/// 純函式，不碰網路、不碰 CloudKit。
final class FamilyUploadStatusTests: XCTestCase {

    // MARK: - 成員寫回被拒

    func testPermissionFailureFromNonCreatorIsMemberRejection() {
        XCTAssertTrue(FamilyUploadRejection.isMemberUploadRejection(code: .permissionFailure, relation: .differentFromCreator))
        // 分不出（沒釘住建立者、拿不到 Apple ID）：權限錯誤本身就說明這台不是記錄的建立者。
        XCTAssertTrue(FamilyUploadRejection.isMemberUploadRejection(code: .permissionFailure, relation: .unknown))
    }

    func testPermissionFailureOnCreatorStaysAnError() {
        // 建立者不該被拒——要看得到紅字，不能被說成「你是用代碼加入的家長」。
        XCTAssertFalse(FamilyUploadRejection.isMemberUploadRejection(code: .permissionFailure, relation: .sameAsCreator))
    }

    func testServerRejectedRequestOnlyCountsWhenNotPinnedCreator() {
        XCTAssertTrue(FamilyUploadRejection.isMemberUploadRejection(code: .serverRejectedRequest, relation: .differentFromCreator))
        // 同一個 Apple ID 或分不出：照 1.16 當成「雲端服務設定中」（schema 沒部署也是這個錯誤碼）。
        XCTAssertFalse(FamilyUploadRejection.isMemberUploadRejection(code: .serverRejectedRequest, relation: .sameAsCreator))
        XCTAssertFalse(FamilyUploadRejection.isMemberUploadRejection(code: .serverRejectedRequest, relation: .unknown))
    }

    func testOtherErrorsAreNeverMemberRejection() {
        let others: [CKError.Code] = [
            .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited,
            .serverRecordChanged, .unknownItem, .quotaExceeded, .limitExceeded,
            .notAuthenticated, .internalError, .partialFailure,
        ]
        for code in others {
            for relation: AppleIDRelation in [.sameAsCreator, .differentFromCreator, .unknown] {
                XCTAssertFalse(FamilyUploadRejection.isMemberUploadRejection(code: code, relation: relation),
                               "\(code) / \(relation) 不該算成員寫回被拒")
            }
        }
    }

    /// 接線：CloudKitSyncService 先把 partialFailure 拆開，再交給純函式判斷。
    @MainActor
    func testPartialFailureIsUnwrappedBeforeClassifying() {
        let recordID = CKRecord.ID(recordName: "family-TEST")
        let wrapped = CKError(.partialFailure, userInfo: [
            CKPartialErrorsByItemIDKey: [recordID: CKError(.permissionFailure)],
        ])
        let effective = CloudKitSyncService.effectiveCode(wrapped)
        XCTAssertEqual(effective, .permissionFailure)
        XCTAssertTrue(FamilyUploadRejection.isMemberUploadRejection(code: effective, relation: .differentFromCreator))
        // 沒包東西的錯誤原樣回傳。
        XCTAssertEqual(CloudKitSyncService.effectiveCode(CKError(.serverRejectedRequest)), .serverRejectedRequest)
        XCTAssertEqual(CloudKitSyncService.effectiveCode(CKError(.partialFailure)), .partialFailure)
    }

    // MARK: - 家庭資料大小預警

    func testSizeLevels() {
        XCTAssertEqual(FamilySnapshotSizeCheck.level(byteCount: 0), .ok)
        XCTAssertEqual(FamilySnapshotSizeCheck.level(byteCount: 150_000), .ok)
        XCTAssertEqual(FamilySnapshotSizeCheck.level(byteCount: 700_000), .ok, "剛好 700 KB 不警告")
        XCTAssertEqual(FamilySnapshotSizeCheck.level(byteCount: 700_001), .nearLimit)
        XCTAssertEqual(FamilySnapshotSizeCheck.level(byteCount: 1_000_000), .nearLimit, "剛好 1 MB 還在上限內")
        XCTAssertEqual(FamilySnapshotSizeCheck.level(byteCount: 1_000_001), .overLimit)
    }

    func testShouldWarn() {
        XCTAssertFalse(FamilySnapshotSizeCheck.shouldWarn(byteCount: 699_999))
        XCTAssertTrue(FamilySnapshotSizeCheck.shouldWarn(byteCount: 750_000))
        XCTAssertTrue(FamilySnapshotSizeCheck.shouldWarn(byteCount: 2_000_000))
        XCTAssertLessThan(FamilySnapshotSizeCheck.warningThresholdBytes, FamilySnapshotSizeCheck.recordLimitBytes)
    }

    // MARK: - 三語文案

    private static let languages = ["zh-Hant", "en", "ja"]

    private func localizationTables() throws -> [String: [String: String]] {
        var tables: [String: [String: String]] = [:]
        for lang in Self.languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
            tables[lang] = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        return tables
    }

    func testNewCopyExistsInThreeLanguages() throws {
        let tables = try localizationTables()
        let keys = [
            "你是用家庭代碼加入的家長。建立家庭的裝置所做的變更會同步到這台；在這台做的修改目前只保存在這台裝置。",
            "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可加入。建立家庭的裝置所做的變更會自動同步給其他家長；用代碼加入的家長所做的修改，目前只保存在自己的裝置。",
        ]
        for key in keys {
            for lang in Self.languages {
                XCTAssertFalse((tables[lang]?[key] ?? "").isEmpty, "key「\(key)」缺 \(lang)")
            }
            XCTAssertNotEqual(tables["en"]?[key], key, "en 不能是中文原文")
            XCTAssertNotEqual(tables["ja"]?[key], key, "ja 不能是中文原文")
            XCTAssertTrue(tables["ja"]?[key]?.contains("家族コード") ?? false, "ja 沿用既有用語「家族コード」")
        }
        // 舊 footer 承諾「任何資料變更都會自動推送」，對用代碼加入的家長不成立。
        for lang in Self.languages {
            XCTAssertFalse((tables[lang] ?? [:]).keys.contains { $0.contains("任何資料變更都會自動推送") },
                           "\(lang) 還留著舊 footer")
        }
    }
}
