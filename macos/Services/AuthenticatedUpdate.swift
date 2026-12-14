import Foundation
import CryptoKit
import Security

/// The trust root comes from the already trusted app, never from the feed.
struct UpdateTrustPolicy: Sendable {
    let appIdentifier: String
    let channel: String
    let publicKeys: [String: Data]
    let teamIdentifier: String
    let currentSequence: UInt64

    static func load(from bundle: Bundle = .main) throws -> Self {
        guard let identifier = bundle.bundleIdentifier,
              let channel = bundle.object(forInfoDictionaryKey: "ElephantoUpdateChannel") as? String,
              let encodedKeys = bundle.object(forInfoDictionaryKey: "ElephantoUpdatePublicKeys") as? [String: String],
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let sequence = UInt64(build) else { throw UpdateAuthenticationError.notConfigured }
        let keys = try encodedKeys.mapValues { value -> Data in
            guard let data = Data(base64Encoded: value), data.count == 32 else {
                throw UpdateAuthenticationError.notConfigured
            }
            return data
        }
        let policy = Self(appIdentifier: identifier, channel: channel, publicKeys: keys,
            teamIdentifier: bundle.object(forInfoDictionaryKey: "ElephantoUpdateTeamIdentifier") as? String ?? "",
            currentSequence: sequence)
        try policy.validate()
        return policy
    }

    func validate() throws {
        let name = { (value: String) in !value.isEmpty && value.utf8.count <= 160 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        } }
        guard name(appIdentifier), ["test", "production"].contains(channel), !publicKeys.isEmpty,
              publicKeys.allSatisfy({ name($0.key) && $0.value.count == 32 }),
              channel == "test" || (teamIdentifier.count == 10 && teamIdentifier.utf8.allSatisfy {
                  (48...57).contains($0) || (65...90).contains($0)
              }) else { throw UpdateAuthenticationError.notConfigured }
    }

    /// Use the canonical origin directly: redirects may never cross origins.
    static func host(channel: String) -> String {
        channel == "production" ? "www.elephantoapp.com" : "test.elephantoapp.com"
    }

    static func manifestURL(channel: String) -> URL {
        let path = channel == "production" ? "updates/production/latest.json" : "updates/latest.json"
        return URL(string: "https://" + host(channel: channel) + "/" + path)!
    }

    var sequencePreferenceKey: String { "authenticatedUpdateSequence.\(appIdentifier).\(channel)" }
    var timePreferenceKey: String { "authenticatedUpdateTime.\(appIdentifier).\(channel)" }

    func publisherRequirement() throws -> SecRequirement {
        try validate()
        // Test-channel authenticity is supplied by the pinned release key and
        // reverified archive. Never apply this exception to production.
        let text = channel == "production"
            ? "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(teamIdentifier)\" and identifier \"\(appIdentifier)\""
            : "identifier \"\(appIdentifier)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { throw UpdateAuthenticationError.notConfigured }
        return requirement
    }
}

enum UpdateAuthenticationError: LocalizedError {
    case notConfigured, invalidSignature, invalidManifest, expired, replay, archiveMismatch
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Secure updates are not configured for this app. Install an official signed release or contact support."
        case .invalidSignature: return "The update could not be authenticated as an Elephanto release. Nothing was installed."
        case .invalidManifest: return "The signed update metadata is invalid or belongs to another app or update channel."
        case .expired: return "The signed update information has expired or is not yet valid. Check the Mac's date and try again."
        case .replay: return "This update is older than an already trusted release and cannot be installed."
        case .archiveMismatch: return "The installer does not match the authenticated Elephanto release. Nothing was installed."
        }
    }
}

struct SignedUpdateEnvelope: Codable, Sendable {
    let payload: String
    let signature: String
}

struct AuthenticatedUpdateManifest: Codable, Sendable {
    let schemaVersion: Int
    let keyID: String
    let appIdentifier: String
    let channel: String
    let platform: String
    let architectures: [String]
    let sequence: UInt64
    let version: String
    let build: String
    let downloadURL: URL
    let fileSizeBytes: Int64
    let sha256: String
    let archiveSignature: String
    let issuedAt: Int64
    let expiresAt: Int64
}

struct AuthorizedUpdate: Sendable {
    let manifest: AuthenticatedUpdateManifest
    let envelope: Data
}

enum UpdateAuthorization {
    static let maximumManifestBytes = 65_536
    static let maximumArchiveBytes: Int64 = 314_572_800
    static let maximumValiditySeconds: Int64 = 30 * 24 * 60 * 60
    static let manifestDomain = Data("ElephantoUpdateManifestV1\0".utf8)

    /// Separate domain prevents a signed digest being reused as a manifest.
    static func archiveMessage(sha256: String) -> Data {
        Data("ElephantoUpdateArtifactSHA256V1\0\(sha256.lowercased())".utf8)
    }

    static func verify(_ bytes: Data, policy: UpdateTrustPolicy,
                       minimumSequence: UInt64? = nil, now: Date = Date()) throws -> AuthorizedUpdate {
        try policy.validate()
        guard bytes.count <= maximumManifestBytes,
              let envelope = try? JSONDecoder().decode(SignedUpdateEnvelope.self, from: bytes),
              let payload = Data(base64Encoded: envelope.payload), !payload.isEmpty,
              let signature = Data(base64Encoded: envelope.signature), signature.count == 64,
              let manifest = try? JSONDecoder().decode(AuthenticatedUpdateManifest.self, from: payload),
              let keyBytes = policy.publicKeys[manifest.keyID],
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes),
              key.isValidSignature(signature, for: manifestDomain + payload) else {
            throw UpdateAuthenticationError.invalidSignature
        }
        let url = manifest.downloadURL
        let host = UpdateTrustPolicy.host(channel: policy.channel)
        let numeric = { (value: String) in
            let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
            return !pieces.isEmpty && pieces.count <= 4 && pieces.allSatisfy {
                !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && UInt64($0) != nil
            }
        }
        guard manifest.schemaVersion == 1, manifest.appIdentifier == policy.appIdentifier,
              manifest.channel == policy.channel, manifest.platform == "macOS",
              Set(manifest.architectures) == Set(["arm64", "x86_64"]), manifest.architectures.count == 2,
              numeric(manifest.version), numeric(manifest.build), UInt64(manifest.build) == manifest.sequence,
              url.scheme == "https", url.host == host, url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.fragment == nil, url.pathExtension.lowercased() == "dmg",
              manifest.fileSizeBytes > 0, manifest.fileSizeBytes <= maximumArchiveBytes,
              manifest.sha256.count == 64, manifest.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let archiveSignature = Data(base64Encoded: manifest.archiveSignature), archiveSignature.count == 64,
              key.isValidSignature(archiveSignature, for: archiveMessage(sha256: manifest.sha256)) else {
            throw UpdateAuthenticationError.invalidManifest
        }
        let time = Int64(now.timeIntervalSince1970)
        guard manifest.issuedAt >= 0, manifest.issuedAt <= time + 300,
              manifest.expiresAt > time, manifest.expiresAt > manifest.issuedAt,
              manifest.expiresAt - manifest.issuedAt <= maximumValiditySeconds else {
            throw UpdateAuthenticationError.expired
        }
        guard manifest.sequence >= max(policy.currentSequence, minimumSequence ?? 0) else {
            throw UpdateAuthenticationError.replay
        }
        return AuthorizedUpdate(manifest: manifest, envelope: bytes)
    }

    static func verifyArchive(_ file: URL, authorized: AuthorizedUpdate) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.int64Value == authorized.manifest.fileSizeBytes else {
            throw UpdateAuthenticationError.archiveMismatch
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256(), count: Int64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            count += Int64(data.count)
            guard count <= authorized.manifest.fileSizeBytes else { throw UpdateAuthenticationError.archiveMismatch }
            hash.update(data: data)
        }
        guard count == authorized.manifest.fileSizeBytes,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == authorized.manifest.sha256 else {
            throw UpdateAuthenticationError.archiveMismatch
        }
    }
}
