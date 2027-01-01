import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if os(macOS)
import Security
#endif
import PlatformSupport

/// Opens Cursor 3.27's `cursor-safe-storage:v1:` tokens. Cursor seals
/// `cursorAuth/accessToken` with Electron safeStorage (Chromium's "v10"
/// scheme) under the "Cursor Safe Storage" Keychain password. The password
/// is read at most once per run; a refusal is remembered so the prompt
/// never repeats. The opened JWT stays in memory for the usage request.
enum CursorSafeStorage {
    static let prefix = "cursor-safe-storage:v1:"
    static let keychainService = "Cursor Safe Storage"
    /// Cursor's current account name, then the older one some builds used.
    static let keychainAccounts = ["Cursor Key", "Cursor"]

    private static let cache = LockedValue(Cache())

    private struct Cache {
        var password: Data?
        var unavailable = false
    }

    static func isSealed(_ token: String) -> Bool {
        token.hasPrefix(prefix)
    }

    /// The JWT inside a sealed token, or nil when the envelope or password
    /// cannot open it.
    static func open(_ token: String, password: Data) -> String? {
        guard isSealed(token) else { return token }
        let body = String(token.dropFirst(prefix.count))
        guard let opened = decrypt(body, password: password),
              let text = String(data: opened, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else { return nil }
        return text
    }

    /// Opens a safeStorage value: base64 of "v10" + AES-128-CBC ciphertext,
    /// keyed by PBKDF2-SHA1(password, "saltysalt", 1003 rounds), IV of spaces.
    static func decrypt(_ base64: String, password: Data) -> Data? {
        #if canImport(CommonCrypto)
        guard let raw = Data(base64Encoded: base64), raw.starts(with: Array("v10".utf8)) else { return nil }
        let cipher = Data(raw.dropFirst(3))
        guard !cipher.isEmpty, cipher.count % kCCBlockSizeAES128 == 0 else { return nil }
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let derived = password.withUnsafeBytes { pw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 pw.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                 &key, key.count)
        }
        guard derived == kCCSuccess else { return nil }
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var out = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        var moved = 0
        let status = cipher.withUnsafeBytes { input in
            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    key, key.count, iv, input.baseAddress, cipher.count, &out, out.count, &moved)
        }
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(moved))
        #else
        return nil
        #endif
    }

    /// The Keychain password, or nil when it is missing, refused, or this
    /// platform has no Keychain. Tests inject their own reader instead.
    static func cachedPassword() -> Data? {
        cache.withLock { state in
            if let password = state.password { return password }
            guard !state.unavailable else { return nil }
            switch readPassword() {
            case .password(let password):
                state.password = password
                return password
            case .unavailable:
                state.unavailable = true
                return nil
            case .retry:
                return nil
            }
        }
    }

    private enum Read {
        case password(Data)
        case unavailable
        case retry
    }

    private static func readPassword() -> Read {
        #if os(macOS)
        var lastStatus: OSStatus = errSecItemNotFound
        for account in keychainAccounts {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: account,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecReturnData as String: true,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            lastStatus = status
            if status == errSecSuccess, let data = result as? Data, !data.isEmpty {
                return .password(data)
            }
            if [errSecUserCanceled, errSecAuthFailed].contains(status) {
                return .unavailable
            }
        }
        // No item under either account: don't ask again this run. A locked
        // Keychain may succeed later, so the next round tries again.
        if lastStatus == errSecItemNotFound { return .unavailable }
        return .retry
        #else
        return .unavailable
        #endif
    }
}
