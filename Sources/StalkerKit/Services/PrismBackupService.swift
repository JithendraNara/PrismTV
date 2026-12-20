import CryptoKit
import Foundation

public struct PrismBackupBundle: Codable, Sendable {
    public var schemaVersion: Int
    public var exportedAt: Date
    public var portals: [StalkerPortal]
    public var favorites: [FavoriteItem]
    public var curationByPortal: [String: PortalCuration]
    public var bouquetsByPortal: [String: [CustomBouquet]]
    public var multiViewPresetsByPortal: [String: [MultiViewPreset]]
    public var preferences: PrismPreferences

    public init(
        schemaVersion: Int = 1,
        exportedAt: Date = Date(),
        portals: [StalkerPortal],
        favorites: [FavoriteItem],
        curationByPortal: [String: PortalCuration],
        bouquetsByPortal: [String: [CustomBouquet]],
        multiViewPresetsByPortal: [String: [MultiViewPreset]],
        preferences: PrismPreferences
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.portals = portals
        self.favorites = favorites
        self.curationByPortal = curationByPortal
        self.bouquetsByPortal = bouquetsByPortal
        self.multiViewPresetsByPortal = multiViewPresetsByPortal
        self.preferences = preferences
    }
}

/// Encodes and decodes portable `.prismtv` backup bundles, with optional AES-256-GCM passphrase encryption.
public enum PrismBackupService {
    private struct EncryptedEnvelope: Codable {
        let magic: String
        let salt: Data
        let ciphertext: Data
    }

    private static let envelopeMagic = "PRISMTV_ENC_V1"

    public static func isEncrypted(_ data: Data) -> Bool {
        guard let envelope = try? JSONDecoder().decode(EncryptedEnvelope.self, from: data) else {
            return false
        }
        return envelope.magic == envelopeMagic
    }

    public static func encode(_ bundle: PrismBackupBundle, passphrase: String? = nil) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let plainData = try enc.encode(bundle)

        guard let pass = passphrase?.trimmingCharacters(in: .whitespacesAndNewlines), !pass.isEmpty else {
            return plainData
        }

        let salt = randomSalt(count: 16)
        let key = deriveKey(passphrase: pass, salt: salt)
        let sealed = try AES.GCM.seal(plainData, using: key)
        guard let combined = sealed.combined else {
            throw StalkerError.decodingError("Unable to seal encrypted backup.")
        }

        let envelope = EncryptedEnvelope(
            magic: envelopeMagic,
            salt: salt,
            ciphertext: combined
        )
        return try enc.encode(envelope)
    }

    public static func decode(_ data: Data, passphrase: String? = nil) throws -> PrismBackupBundle {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        if let envelope = try? dec.decode(EncryptedEnvelope.self, from: data),
           envelope.magic == envelopeMagic {
            guard let pass = passphrase?.trimmingCharacters(in: .whitespacesAndNewlines), !pass.isEmpty else {
                throw StalkerError.decodingError("Backup is encrypted. Enter the backup passphrase to unlock.")
            }
            let key = deriveKey(passphrase: pass, salt: envelope.salt)
            let plainData: Data
            do {
                let box = try AES.GCM.SealedBox(combined: envelope.ciphertext)
                plainData = try AES.GCM.open(box, using: key)
            } catch {
                throw StalkerError.decodingError("Incorrect backup passphrase or corrupted backup file.")
            }
            return try dec.decode(PrismBackupBundle.self, from: plainData)
        }

        do {
            return try dec.decode(PrismBackupBundle.self, from: data)
        } catch {
            throw StalkerError.decodingError("Invalid PrismTV backup file: \(error.localizedDescription)")
        }
    }

    private static func deriveKey(passphrase: String, salt: Data) -> SymmetricKey {
        // 10,000-round salted SHA-256 key stretching + HKDF-SHA256 into a 256-bit AES key.
        var material = Data(passphrase.utf8)
        material.append(salt)
        var digest = Data(SHA256.hash(data: material))
        for _ in 0..<10_000 {
            var step = digest
            step.append(salt)
            digest = Data(SHA256.hash(data: step))
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: digest),
            salt: salt,
            info: Data("PrismTVBackupV1".utf8),
            outputByteCount: 32
        )
    }

    private static func randomSalt(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in bytes.indices {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return Data(bytes)
    }
}
