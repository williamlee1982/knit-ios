#if os(iOS) && targetEnvironment(macCatalyst)
    import Foundation
    import KnitAppCore

    /// Relay addresses and the consent nonce in one owner-only JSON file, for Mac Catalyst: a Catalyst app can only
    /// reach the data-protection keychain, which needs an Apple-issued application-identifier entitlement a locally
    /// signed build does not have (every call answers -34018), so the Mac build keeps these beside the identity file.
    internal struct FileRelaySecretStore: RelaySecretStore {
        private struct Contents: Codable {
            var items: [String: String] = [:]
            var consent: String?
        }

        private let file: URL

        init(directory: URL) {
            file = directory.appending(path: "relay-secrets.json")
        }

        func read(_ handle: Int) throws(RelaySecretError) -> String? {
            try load().items[String(handle)]
        }

        func write(_ handle: Int, _ address: String) throws(RelaySecretError) {
            var contents = try load()
            contents.items[String(handle)] = address
            try save(contents)
        }

        func delete(_ handle: Int) throws(RelaySecretError) {
            var contents = try load()
            contents.items[String(handle)] = nil
            try save(contents)
        }

        func readConsent() throws(RelaySecretError) -> String? {
            try load().consent
        }

        func writeConsent(_ nonce: String) throws(RelaySecretError) {
            var contents = try load()
            contents.consent = nonce
            try save(contents)
        }

        func deleteConsent() throws(RelaySecretError) {
            var contents = try load()
            contents.consent = nil
            try save(contents)
        }

        func deleteAll() throws(RelaySecretError) {
            try save(Contents())
        }

        private func load() throws(RelaySecretError) -> Contents {
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
                return Contents()
            }
            do {
                return try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
            } catch {
                throw RelaySecretError()
            }
        }

        private func save(_ contents: Contents) throws(RelaySecretError) {
            do {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(contents).write(to: file, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
            } catch {
                throw RelaySecretError()
            }
        }
    }
#endif
