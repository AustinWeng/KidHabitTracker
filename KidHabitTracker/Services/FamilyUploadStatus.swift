import Foundation
import CloudKit

// MARK: - 1.17 第 2 個 PR：成員寫回被拒改成可辨識的狀態（SYNC_1.17_DECISION §五）
//
// 公開庫 FamilySync 的權限是 _icloud＝Create、_creator＝Write：用家庭代碼加入、和建立者
// 不同 Apple ID 的家長**讀得到、合併得進來**，但寫回 family-<code> 一定被拒（1.13 起一直如此）。
// 以前這會掉進一般錯誤處理、設定頁顯示紅字；這裡把「這個錯誤算不算成員寫回被拒」與
// 「家庭資料快要超過單筆記錄上限」寫成純函式，CloudKitSyncService 接線、FamilyUploadStatusTests 驗。
//
//   寫回錯誤（effective code）     這台和釘住的建立者      判定
//   ───────────────────────────────────────────────────────────────────
//   permissionFailure              不同／分不出            成員寫回被拒（中性說明）
//   permissionFailure              相同                    一般錯誤（建立者不該被拒，要看得到紅字）
//   serverRejectedRequest          不同                    成員寫回被拒
//   serverRejectedRequest          相同／分不出            照舊（「雲端服務設定中…」）
//   其他                            任何                    照舊
//
// CloudKit 對「改寫別人建立的公開庫記錄、自己沒有 Write」回的是 permissionFailure
// （伺服器端 2007「WRITE operation not permitted」）；serverRejectedRequest 在部分回報裡也會
// 出現，但它同時是「Production schema 還沒部署」的錯誤碼，所以只有確定不是建立者時才算。
//
// 刻意的取捨：permissionFailure 在「分不出」（沒釘住建立者，或暫時拿不到這台的 Apple ID）時
// 也算成員被拒。極少數 1.13 前建立、一直沒補釘選的建立者裝置，若剛好在拿不到 Apple ID 時
// 收到 permissionFailure，會看到中性說明而不是紅字；但權限錯誤本身就表示這台寫不了這筆記錄，
// 說明內容仍大致成立，不值得為此多做一次 creatorUserRecordID 比對。

enum FamilyUploadRejection {
    /// 這個寫回 family-<code> 的錯誤是不是「成員沒有寫入權限」。
    /// `code` 請傳拆掉 partialFailure 之後的錯誤碼；`relation` 是這台 Apple ID 和釘住的建立者的關係。
    static func isMemberUploadRejection(code: CKError.Code, relation: AppleIDRelation) -> Bool {
        switch code {
        case .permissionFailure:
            return relation != .sameAsCreator
        case .serverRejectedRequest:
            return relation == .differentFromCreator
        default:
            return false
        }
    }
}

// MARK: - 家庭資料大小預警

/// CloudKit 單筆記錄上限 1 MB，家庭快照整份放在 `dataJSON` 一個欄位裡。超過 700 KB 先記
/// 診斷、設不阻擋的警告狀態——照樣上傳，真的超過時由 CloudKit 回錯誤（和 1.16 一樣）。
enum FamilySnapshotSizeCheck {
    /// 警告門檻（700 KB，用十進位算、比 700 KiB 早一點警告）。
    static let warningThresholdBytes = 700_000
    /// CloudKit 單筆記錄上限（1 MB）。
    static let recordLimitBytes = 1_000_000

    enum Level: Sendable, Equatable {
        case ok
        /// 超過警告門檻，還在上限內。
        case nearLimit
        /// 已超過單筆記錄上限（上傳多半會失敗）。
        case overLimit
    }

    static func level(byteCount: Int) -> Level {
        if byteCount > recordLimitBytes { return .overLimit }
        if byteCount > warningThresholdBytes { return .nearLimit }
        return .ok
    }

    /// 要不要設警告狀態（nearLimit 與 overLimit 都算）。
    static func shouldWarn(byteCount: Int) -> Bool {
        level(byteCount: byteCount) != .ok
    }
}
