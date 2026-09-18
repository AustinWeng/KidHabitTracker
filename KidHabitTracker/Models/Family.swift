import Foundation
import SwiftData
import CryptoKit
import CommonCrypto

@Model
final class Family {
    // Defaults are required for all non-optional attributes so
    // NSPersistentCloudKitContainer can mirror the store to CloudKit without
    // failing schema setup. Without them the `.automatic` ModelConfiguration
    // fails silently and the app falls back to a local-only store.
    var id: UUID = UUID()
    var name: String = ""
    /// PBKDF2-SHA256 digest (base64). Legacy v1–v1.5(3) installs stored an
    /// unsalted lowercase-hex SHA-256 digest, and v0.x stored plaintext; the
    /// `verifyAndMigratePIN` path handles both transparently.
    var parentPIN: String = ""
    /// Base64 random salt used by the PBKDF2 hash.
    /// Empty string = legacy record (unsalted SHA-256 or plaintext).
    var parentPINSalt: String = ""
    var createdAt: Date = Date()

    // MARK: - Daily Completion Bonus Settings
    /// Whether the daily-completion bonus is active. Defaults to false so
    /// existing families keep the same behaviour after upgrading.
    var dailyCompletionBonusEnabled: Bool = false
    /// Extra stars awarded when all of a child's daily tasks are approved.
    /// Only used when `dailyCompletionBonusEnabled` is true.
    var dailyCompletionBonusStars: Int = 1

    // MARK: - Agreement (約定) Settings — 1.9
    /// Whether the per-day star-deduction cap is enforced. Defaults to true
    /// (protective default); existing families upgrade into the same value.
    var dailyPenaltyCapEnabled: Bool = true
    /// Max stars deductible per day across the whole family (only used when
    /// `dailyPenaltyCapEnabled` is true).
    var dailyPenaltyCap: Int = 5
    /// Merge arbiter for the two penalty settings above (newer wins). nil =
    /// never touched — loses to any device that has set them. Optional so
    /// pre-1.9 CloudKit-mirrored records stay schema-compatible.
    var penaltySettingsUpdatedAt: Date? = nil

    /// JSON-encoded `[Tombstone]` — deletion markers consumed by the v4
    /// snapshot merge so a delete on this device also deletes on others
    /// instead of being resurrected by their next upload. Optional so
    /// pre-1.8 CloudKit-mirrored records stay schema-compatible.
    var tombstonesData: Data?

    // MARK: - 旅行回憶家庭共享（1.16，TRAVEL_SHARE_1.16_SPEC 決策 3／4）
    //
    // owner 建好 CKShare 後把分享 URL 寫進 Family，並隨家庭快照（v4 optional
    // 欄位）傳給其他裝置；participant 讀到 URL 就能自動接受。四個欄位全部
    // optional：CloudKit 鏡射 schema 相容（1.15 裝置的 CD_Family 少這幾欄照樣
    // 同步），1.15 裝置的快照少這幾個 key 也不會把本機值清掉（merge 仲裁：
    // remote nil 輸給本機非 nil）。PR1 只放欄位，不含同步引擎。
    /// zone-wide CKShare 的 URL（`CKShare.url`）；nil = 還沒有任何裝置建立共享。
    var travelShareURL: String? = nil
    /// 這組 URL／owner 寫入的時間；同 generation 時**較早者**贏（owner 選舉：
    /// 先建好的人是 owner，後到者刪掉自己的 zone 改走 participant）。
    var travelShareUpdatedAt: Date? = nil
    /// owner 世代：owner 消失（zone 被刪）時 participant 接手寫 generation+1，
    /// 高者贏；nil 輸給任何值。
    var travelShareGeneration: Int? = nil
    /// owner 的 CKRecord.ID.recordName（`CKCurrentUserDefaultName` 對映的實際
    /// 使用者記錄名）；participant 用它判斷自己是不是 owner。
    var travelOwnerRecordName: String? = nil

    // CloudKit requires toMany relationships to be Optional arrays so the
    // schema validator sees them as nullable. `.automatic` CloudKit mode
    // rejects non-optional `[Model] = []` declarations.
    @Relationship(deleteRule: .cascade, inverse: \UserProfile.family)
    var profiles: [UserProfile]? = nil

    @Relationship(deleteRule: .cascade, inverse: \TaskTemplate.family)
    var taskTemplates: [TaskTemplate]? = nil

    @Relationship(deleteRule: .cascade, inverse: \Reward.family)
    var rewards: [Reward]? = nil

    @Relationship(deleteRule: .cascade, inverse: \LevelDefinition.family)
    var levelDefinitions: [LevelDefinition]? = nil

    // 1.15 的 `trips: [TravelTrip]?` 關係在 1.16 PR1 移除：旅行三個 model 搬到
    // 獨立的 Travel store（ModelStoreLayout），跨 configuration 不能有關係；
    // TravelTrip 改存 `familyId`。刪家庭時旅行不再 cascade——刪除路徑要自己
    // 呼叫 TravelStore.deleteAllTravelData(in:)。

    init(name: String, parentPIN: String) {
        self.id = UUID()
        self.name = name
        let (hash, salt) = Family.derive(pin: parentPIN)
        self.parentPIN = hash
        self.parentPINSalt = salt
        self.createdAt = Date()
    }

    // MARK: - PIN helpers

    /// Legacy SHA-256 (unsalted) hex digest, kept for verifying pre-1.5(4) records.
    private static func legacyHash(_ pin: String) -> String {
        let digest = SHA256.hash(data: Data(pin.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// PBKDF2-SHA256, 100k rounds, 32-byte key, 16-byte random salt.
    /// Returns (hash, salt) both base64-encoded.
    static func derive(pin: String) -> (hash: String, salt: String) {
        var saltBytes = Data(count: 16)
        let ok = saltBytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
        }
        assert(ok == errSecSuccess)
        let hash = pbkdf2(pin: pin, salt: saltBytes)
        return (hash, saltBytes.base64EncodedString())
    }

    private static func pbkdf2(pin: String, salt: Data) -> String {
        var derived = Data(count: 32)
        _ = derived.withUnsafeMutableBytes { derivedBytes -> Int32 in
            salt.withUnsafeBytes { saltBytes -> Int32 in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pin, pin.utf8.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    100_000,
                    derivedBytes.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        return derived.base64EncodedString()
    }

    /// Sets a new PIN, generating a fresh salt.
    func setPIN(_ newPIN: String) {
        let (hash, salt) = Family.derive(pin: newPIN)
        self.parentPIN = hash
        self.parentPINSalt = salt
    }

    /// True when the parent PIN is unset or still the well-known default
    /// "0000" (every fresh family and every S2 join starts there). Pure
    /// check — unlike `verifyAndMigratePIN` it never mutates the record.
    /// The join flow uses this to force a "set your parent PIN" step, since
    /// snapshots no longer carry the PIN (S2.1.1).
    var isUsingDefaultPIN: Bool {
        if parentPIN.isEmpty { return true }
        if !parentPINSalt.isEmpty, let saltData = Data(base64Encoded: parentPINSalt) {
            return Family.pbkdf2(pin: "0000", salt: saltData) == parentPIN
        }
        // Legacy records: unsalted SHA-256 hex, or v0.x plaintext.
        return parentPIN == Family.legacyHash("0000") || parentPIN == "0000"
    }

    /// Verifies `input` against the stored PIN. Accepts legacy formats
    /// (plaintext from v0.x, unsalted SHA-256 from v1–v1.5(3)) and, on
    /// success, transparently upgrades the stored record to PBKDF2+salt.
    /// Returns `true` when the PIN is correct.
    func verifyAndMigratePIN(_ input: String) -> Bool {
        // Modern path: salted PBKDF2.
        if !parentPINSalt.isEmpty,
           let saltData = Data(base64Encoded: parentPINSalt) {
            return Family.pbkdf2(pin: input, salt: saltData) == parentPIN
        }

        // Legacy path #1: unsalted SHA-256 hex.
        if parentPIN == Family.legacyHash(input) {
            setPIN(input)
            return true
        }

        // Legacy path #2: plaintext (v0.x).
        if parentPIN == input {
            setPIN(input)
            return true
        }

        return false
    }
}

// MARK: - Deletion tombstones (v4 sync)

/// A deletion marker recorded the moment the user deletes/retires an entity.
/// Carried inside every v4 snapshot so other devices apply the delete instead
/// of resurrecting the entity from their own (stale) full snapshot.
///
/// Arbitration (see SnapshotMergeService): an entity that matches a tombstone
/// is deleted only when `deletedAt > entity.updatedAt`; an entity edited
/// *after* the tombstone wins ("deleted then re-created" semantics) and the
/// tombstone is dropped.
struct Tombstone: Codable, Equatable {
    let id: UUID
    /// One of `Tombstone.Kind` — stored as a raw string so future kinds
    /// decode without breaking older clients.
    let kind: String
    let deletedAt: Date

    enum Kind: String {
        case template
        case reward
        case profile
        case assignment
        case level
        case growth
        case penalty   // 1.9 約定記錄撤銷
    }

    init(id: UUID, kind: Kind, deletedAt: Date = Date()) {
        self.id = id
        self.kind = kind.rawValue
        self.deletedAt = deletedAt
    }

    init(id: UUID, kind: String, deletedAt: Date) {
        self.id = id
        self.kind = kind
        self.deletedAt = deletedAt
    }

    /// How long a tombstone is kept before pruning. Long enough for any
    /// realistically-offline second device to catch up.
    static let retentionDays = 180
}

extension Family {
    /// Decoded tombstone list (empty when none recorded yet).
    var tombstones: [Tombstone] {
        guard let data = tombstonesData else { return [] }
        return (try? JSONDecoder.snapshotDecoder.decode([Tombstone].self, from: data)) ?? []
    }

    /// Records that `id`/`kind` was deleted now. De-duplicates (same id+kind
    /// keeps the newest deletedAt) and prunes entries older than 180 days.
    func appendTombstone(id: UUID, kind: Tombstone.Kind, deletedAt: Date = Date()) {
        var list = tombstones
        list.append(Tombstone(id: id, kind: kind, deletedAt: deletedAt))
        setTombstones(list)
    }

    /// Replaces the stored list wholesale (used by the merge engine after it
    /// unions local+remote tombstones). Also de-duplicates and prunes.
    func setTombstones(_ list: [Tombstone]) {
        let cleaned = Tombstone.normalized(list)
        tombstonesData = cleaned.isEmpty ? nil : try? JSONEncoder.snapshotEncoder.encode(cleaned)
    }

    /// Removes the tombstone for `id`+`kind` (entity was re-created/revived).
    func removeTombstone(id: UUID, kind: Tombstone.Kind) {
        setTombstones(tombstones.filter { !($0.id == id && $0.kind == kind.rawValue) })
    }
}

extension Tombstone {
    /// De-duplicates by (id, kind) keeping the newest `deletedAt`, and drops
    /// entries older than `retentionDays`.
    static func normalized(_ list: [Tombstone], now: Date = Date()) -> [Tombstone] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: now)
            ?? now.addingTimeInterval(-Double(retentionDays) * 86_400)
        var newest: [String: Tombstone] = [:]
        for t in list where t.deletedAt >= cutoff {
            let key = "\(t.id.uuidString)|\(t.kind)"
            if let existing = newest[key], existing.deletedAt >= t.deletedAt { continue }
            newest[key] = t
        }
        return newest.values.sorted { $0.deletedAt < $1.deletedAt }
    }
}

// MARK: - Shared snapshot JSON coders

extension JSONEncoder {
    /// Encoder every snapshot/tombstone payload uses — ISO8601 dates, same
    /// convention as the CloudKit `dataJSON` field since 1.2.
    static var snapshotEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var snapshotDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
