#if os(Windows)
import Foundation
import WinSDK

/// What Chromium's (and so Electron's) safeStorage uses on Windows: a random
/// AES-256 key kept in the app's `Local State`, sealed with DPAPI for the
/// signed-in Windows user, and AES-256-GCM for each value.
public enum WindowsSafeStorage {
    /// Opens data sealed with DPAPI for the current user (CryptUnprotectData).
    public static func unprotect(_ sealed: Data) -> Data? {
        guard !sealed.isEmpty else { return nil }
        var input = [UInt8](sealed)
        return input.withUnsafeMutableBufferPointer { buffer -> Data? in
            var blob = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            var opened = DATA_BLOB()
            guard CryptUnprotectData(&blob, nil, nil, nil, nil, 0, &opened), let bytes = opened.pbData else { return nil }
            defer {
                wipe(bytes, Int(opened.cbData))
                LocalFree(bytes)
            }
            return Data(bytes: bytes, count: Int(opened.cbData))
        }
    }

    /// Seals data with DPAPI for the current user; for tests, which need a
    /// `Local State` key the way Chromium writes one.
    public static func protect(_ data: Data) -> Data? {
        var input = [UInt8](data)
        return input.withUnsafeMutableBufferPointer { buffer -> Data? in
            var blob = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            var sealed = DATA_BLOB()
            guard CryptProtectData(&blob, nil, nil, nil, nil, 0, &sealed), let bytes = sealed.pbData else { return nil }
            defer { LocalFree(bytes) }
            return Data(bytes: bytes, count: Int(sealed.cbData))
        }
    }

    /// Clears key material before its memory is given back (SecureZeroMemory is a C macro Swift cannot see).
    static func wipe(_ pointer: UnsafeMutableRawPointer?, _ count: Int) {
        guard let pointer, count > 0 else { return }
        let bytes = pointer.bindMemory(to: UInt8.self, capacity: count)
        for index in 0 ..< count { bytes[index] = 0 }
    }

    public static let nonceSize = 12
    public static let tagSize = 16

    /// AES-GCM open: nil when the key, nonce or tag don't match.
    public static func open(_ ciphertext: Data, key: Data, nonce: Data, tag: Data) -> Data? {
        crypt(ciphertext, key: key, nonce: nonce, tag: tag, encrypt: false)?.output
    }

    /// AES-GCM seal, for tests: the ciphertext and its tag.
    public static func seal(_ plaintext: Data, key: Data, nonce: Data) -> (ciphertext: Data, tag: Data)? {
        guard let result = crypt(plaintext, key: key, nonce: nonce, tag: Data(count: tagSize), encrypt: true) else { return nil }
        return (result.output, result.tag)
    }

    private static func crypt(_ input: Data, key: Data, nonce: Data, tag: Data,
                              encrypt: Bool) -> (output: Data, tag: Data)? {
        guard [16, 24, 32].contains(key.count), nonce.count == nonceSize, tag.count == tagSize else { return nil }
        var algorithm: BCRYPT_ALG_HANDLE?
        let opened = "AES".withCString(encodedAs: UTF16.self) {
            BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0)
        }
        guard opened == 0, let algorithm else { return nil }
        defer { BCryptCloseAlgorithmProvider(algorithm, 0) }

        // BCRYPT_CHAINING_MODE = BCRYPT_CHAIN_MODE_GCM, the value with its terminating zero.
        var mode = Array("ChainingModeGCM".utf16) + [0]
        let modeSet = "ChainingMode".withCString(encodedAs: UTF16.self) { property in
            mode.withUnsafeMutableBytes { bytes in
                BCryptSetProperty(algorithm, property, bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                  ULONG(bytes.count), 0)
            }
        }
        guard modeSet == 0 else { return nil }

        var keyBytes = [UInt8](key)
        var keyHandle: BCRYPT_KEY_HANDLE?
        let made = keyBytes.withUnsafeMutableBufferPointer {
            BCryptGenerateSymmetricKey(algorithm, &keyHandle, nil, 0, $0.baseAddress, ULONG($0.count), 0)
        }
        keyBytes.withUnsafeMutableBytes { wipe($0.baseAddress, $0.count) }
        guard made == 0, let keyHandle else { return nil }
        defer { BCryptDestroyKey(keyHandle) }

        var nonceBytes = [UInt8](nonce)
        var tagBytes = [UInt8](tag)
        var inputBytes = [UInt8](input)
        var output = [UInt8](repeating: 0, count: max(input.count, 1))
        var written: ULONG = 0
        let status: NTSTATUS = nonceBytes.withUnsafeMutableBufferPointer { nonceBuffer in
            tagBytes.withUnsafeMutableBufferPointer { tagBuffer in
                inputBytes.withUnsafeMutableBufferPointer { inputBuffer in
                    output.withUnsafeMutableBufferPointer { outputBuffer in
                        var info = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO()
                        info.cbSize = ULONG(MemoryLayout<BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO>.size)
                        info.dwInfoVersion = 1 // BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION
                        info.pbNonce = nonceBuffer.baseAddress
                        info.cbNonce = ULONG(nonceBuffer.count)
                        info.pbTag = tagBuffer.baseAddress
                        info.cbTag = ULONG(tagBuffer.count)
                        return encrypt
                            ? BCryptEncrypt(keyHandle, inputBuffer.baseAddress, ULONG(inputBuffer.count), &info,
                                            nil, 0, outputBuffer.baseAddress, ULONG(outputBuffer.count), &written, 0)
                            : BCryptDecrypt(keyHandle, inputBuffer.baseAddress, ULONG(inputBuffer.count), &info,
                                            nil, 0, outputBuffer.baseAddress, ULONG(outputBuffer.count), &written, 0)
                    }
                }
            }
        }
        guard status == 0 else { return nil }
        return (Data(output.prefix(Int(written))), Data(tagBytes))
    }
}
#endif
