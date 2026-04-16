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
