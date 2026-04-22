import CloudKit
import UIKit
import Observation

/// Synchronises family state across different Apple-ID accounts via the
/// CloudKit **public** database.  Each family is identified by a 6-character
/// code; records are stored as `FamilySync` records with id `"family-{code}"`.
///
/// - All stored properties on `@Observable` must be mutated on the main actor.
/// - `UIDevice.current.name` requires the main thread – safe here because the
///   whole class is `@MainActor`.
@Observable @MainActor
final class CloudKitSyncService {

    // MARK: - Singleton

    static let shared = CloudKitSyncService()

    // MARK: - Observable State

    var isSyncing    = false
    var lastSyncTime: Date?
    var syncError:   String?

    // MARK: - Private

    /// Lazy to avoid the crash path on iOS 26 simulators without an iCloud
    /// account — `CKContainer(identifier:)` trap-asserts at init there. In
    /// production this is accessed on first sync, identical to the previous
    /// eager init timing-wise. `@ObservationIgnored` keeps Observation's
    /// init-accessor macro from trying to synthesize a stored `_publicDB`.
    @ObservationIgnored
    private lazy var publicDB: CKDatabase = {
        CKContainer(identifier: "iCloud.com.austinweng.KidHabitTracker")
            .publicCloudDatabase
    }()
    private let recordType = "FamilySync"

    private init() {}

    /// Stable per-install device identifier.  Written once to UserDefaults.
    /// Replaces `UIDevice.current.name`, which on iOS 16+ returns a generic
    /// "iPhone" unless entitled — causing two devices to mistake each other's
    /// uploads for their own and silently skip applying remote updates.
    private var deviceIdentifier: String {
        let key = "syncDeviceId"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let newId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        UserDefaults.standard.set(newId, forKey: key)
        return newId
    }

    // MARK: - Family Code

    /// Returns a fresh random 6-character code (uppercase letters + digits,
    /// excluding visually ambiguous characters like O/0/I/1).
    func generateFamilyCode() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<6).compactMap { _ in chars.randomElement() })
    }

    // MARK: - Upload

    /// Encodes `snapshot` as JSON and writes it to the public database under
    /// record id `"family-\(code)"`, overwriting any prior version.
    ///
    /// Pre-checks the deletion tombstone so an in-flight `syncNow` from a
    /// device that hasn't noticed the delete yet can't resurrect the family.
    func upload(snapshot: FamilySnapshotData, code: String) async {
        guard !code.isEmpty else { return }
        // Race guard — deleteAllData clears familyCode before tearing down.
        // If another view already started teardown, don't resurrect the family
        // with a late snapshot upload.
        guard UserDefaults.standard.string(forKey: "familyCode") == code else { return }
        if await isRemotelyDeleted(code: code) {
            // Tombstone exists — another parent has deleted this family.
            // Don't overwrite, let the foreground delete-detection wipe us.
            return
        }
        isSyncing  = true
        syncError  = nil
        defer { isSyncing = false }

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let jsonData = try encoder.encode(snapshot)

            let recordID = CKRecord.ID(recordName: "family-\(code)")
            let record   = CKRecord(recordType: recordType, recordID: recordID)
            record["familyCode"] = code as NSString
            record["dataJSON"]   = jsonData as NSData
            record["updatedAt"]  = Date() as NSDate
            record["deviceName"] = deviceIdentifier as NSString

            try await saveOverwriting(record)
            lastSyncTime = Date()
        } catch let ckError as CKError where ckError.code == .serverRejectedRequest {
            // CloudKit Production schema not yet deployed — developer action needed.
            syncError = "雲端服務設定中，請稍後再試或聯絡開發者"
        } catch {
            syncError = "同步失敗：\(error.localizedDescription)"
        }
    }

    // MARK: - Fetch

    /// Fetches and decodes the snapshot stored under `code`.
    /// Throws `SyncError.familyDeleted` if a deletion tombstone is present.
    /// Throws `CKError` with code `.unknownItem` if no record exists yet.
    func fetchSnapshot(code: String) async throws -> FamilySnapshotData {
        if await isRemotelyDeleted(code: code) {
            throw SyncError.familyDeleted
        }
        let recordID = CKRecord.ID(recordName: "family-\(code)")
        let record   = try await publicDB.record(for: recordID)
        return try decodeSnapshot(from: record)
    }

    /// Fetches the snapshot for `code` but returns `nil` if the record was
    /// last written by *this* device (avoids re-importing data we just uploaded).
    /// Also returns `nil` if a deletion tombstone is present — the caller
    /// should separately invoke `isRemotelyDeleted` to drive the local wipe.
    func fetchIfUpdatedByOtherDevice(code: String) async -> FamilySnapshotData? {
        guard !code.isEmpty else { return nil }
        if await isRemotelyDeleted(code: code) {
            return nil
        }
        do {
            let recordID = CKRecord.ID(recordName: "family-\(code)")
            let record   = try await publicDB.record(for: recordID)

            if let deviceName = record["deviceName"] as? String,
               deviceName == deviceIdentifier {
                return nil   // we uploaded it – nothing new
            }
            return try decodeSnapshot(from: record)
        } catch {
            return nil
        }
    }

    // MARK: - Convenience Sync

    /// Builds a snapshot from `family`/`profiles`, reads the family code from
    /// `UserDefaults`, and fires off an upload.  Call-sites don't have to
    /// `await` because the upload runs in a detached Task.
    ///
    /// Short-circuits in App-Store-screenshot mode so simulator runs never
    /// surface CloudKit CREATE/permission errors in marketing shots.
    func syncNow(family: Family, profiles: [UserProfile]) {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") {
            syncError = nil
            return
        }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty else { return }
        let snapshot = FamilySnapshotData(from: family, profiles: profiles)
        Task { await upload(snapshot: snapshot, code: code) }
    }

    // MARK: - Delete (tombstone)

    /// Account-deletion flow required by App Store Review Guideline 5.1.1(v).
    ///
    /// Strategy: upsert a **tombstone** record at a separate record id
    /// (`family-<code>-tombstone`) and then remove the data record
    /// (`family-<code>`). The tombstone is a sentinel that other devices
    /// sharing the same family code notice on their next sync — they wipe
    /// their local SwiftData and return to onboarding, matching the user
    /// intent of "delete the whole family, everywhere".
    ///
    /// Using a separate record id avoids the race where a concurrent
    /// `upload()` from another device would otherwise overwrite the flag
    /// back into a live snapshot.
    func markRemoteAsDeleted(code: String) async {
        guard !code.isEmpty else { return }
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }

        do {
            // 1. Upsert the tombstone sentinel. Only uses fields already in
            //    the production FamilySync schema (familyCode, updatedAt,
            //    deviceName) so no schema re-deploy is required.
            let tombstoneID = CKRecord.ID(recordName: "family-\(code)-tombstone")
            let tombstone = CKRecord(recordType: recordType, recordID: tombstoneID)
            tombstone["familyCode"] = code as NSString
            tombstone["updatedAt"]  = Date() as NSDate
            tombstone["deviceName"] = deviceIdentifier as NSString
            try await saveOverwriting(tombstone)

            // 2. Remove the data record. Missing is fine (ignore unknownItem).
            let dataID = CKRecord.ID(recordName: "family-\(code)")
            do {
                _ = try await publicDB.deleteRecord(withID: dataID)
            } catch let ckError as CKError where ckError.code == .unknownItem {
                // already gone
            }

            lastSyncTime = Date()
        } catch {
            syncError = "刪除雲端資料失敗：\(error.localizedDescription)"
        }
    }

    /// Returns `true` when a deletion tombstone exists for `code`. Devices
    /// should treat this as "the family has been remotely deleted" and wipe
    /// their local SwiftData. Network errors return `false` (fail-safe —
    /// we'd rather keep stale local data than wipe on a flaky connection).
    func isRemotelyDeleted(code: String) async -> Bool {
        guard !code.isEmpty else { return false }
        let tombstoneID = CKRecord.ID(recordName: "family-\(code)-tombstone")
        do {
            _ = try await publicDB.record(for: tombstoneID)
            return true
        } catch {
            // .unknownItem (no tombstone) or any network error — treat as "not deleted".
            return false
        }
    }

    // MARK: - Private Zone Wipe (deleteAllData)

    /// Removes the SwiftData/NSPersistentCloudKitContainer private zone so
    /// that cross-device image data, PIN hashes, and other personal info
    /// mirrored to CloudKit are actually deleted — not just removed locally.
    /// Must run AFTER `markRemoteAsDeleted` so the public tombstone is in place.
    func wipePrivateZone() async {
        let privateDB = CKContainer(identifier: "iCloud.com.austinweng.KidHabitTracker")
            .privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone")
        do {
            _ = try await privateDB.deleteRecordZone(withID: zoneID)
        } catch let ckError as CKError where ckError.code == .zoneNotFound {
            // already gone — fine
        } catch {
            syncError = "清除雲端私有區失敗：\(error.localizedDescription)"
        }
    }

    // MARK: - Private Helpers

    /// Saves the record using `savePolicy = .allKeys` so the server copy is
    /// always overwritten even if the change-tags differ.
    ///
    /// Strategy: first try the simple async `save` (fast-path for brand-new
    /// records).  When `serverRecordChanged` is returned the server copy
    /// carries the authoritative change-tag; copy our fields onto it and retry.
    private func saveOverwriting(_ record: CKRecord) async throws {
        do {
            _ = try await publicDB.save(record)
        } catch let ckError as CKError where ckError.code == .serverRecordChanged {
            guard let server = ckError.serverRecord else { throw ckError }
            for key in record.allKeys() {
                server[key] = record[key]
            }
            _ = try await publicDB.save(server)
        }
    }

    private func decodeSnapshot(from record: CKRecord) throws -> FamilySnapshotData {
        guard let data = record["dataJSON"] as? Data else { throw SyncError.invalidData }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(FamilySnapshotData.self, from: data)
    }

    enum SyncError: Error {
        case invalidData
        case familyDeleted
    }
}
