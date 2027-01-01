#if os(Windows)
import Foundation
import WinSDK

/// Generic credentials in Windows Credential Manager, kept the way go-keyring
/// keeps them on Windows: target `service:account`, user name `account`, the
/// password's UTF-8 bytes as the blob, persisted on this machine.
enum WindowsCredentials {
    static let typeGeneric: DWORD = 1 // CRED_TYPE_GENERIC
    static let persistLocalMachine: DWORD = 2 // CRED_PERSIST_LOCAL_MACHINE
    static let errorNotFound: DWORD = 1168 // ERROR_NOT_FOUND
    /// CRED_MAX_CREDENTIAL_BLOB_SIZE; go-keyring refuses more too.
    static let maxBlobSize = 5 * 512

    static func target(service: String, account: String) -> String { service + ":" + account }

    /// The blob, or nil when there is no such credential.
    static func read(_ target: String) -> Data? {
        var credential: PCREDENTIALW?
        let found = target.withCString(encodedAs: UTF16.self) { CredReadW($0, typeGeneric, 0, &credential) }
        guard found, let credential else { return nil }
        defer { CredFree(credential) }
        let size = Int(credential.pointee.CredentialBlobSize)
        guard size > 0, let blob = credential.pointee.CredentialBlob else { return Data() }
        return Data(bytes: blob, count: size)
    }

    /// Creates or replaces the credential.
    static func write(_ blob: Data, target: String, userName: String) throws {
        guard blob.count <= maxBlobSize else { throw GoKeyring.KeychainError.unsupportedValue }
        var bytes = [UInt8](blob)
        let written = target.withCString(encodedAs: UTF16.self) { targetName in
            userName.withCString(encodedAs: UTF16.self) { user in
                bytes.withUnsafeMutableBufferPointer { buffer -> Bool in
                    var credential = CREDENTIALW()
                    credential.`Type` = typeGeneric
                    credential.TargetName = UnsafeMutablePointer(mutating: targetName)
                    credential.UserName = UnsafeMutablePointer(mutating: user)
                    credential.CredentialBlobSize = DWORD(buffer.count)
                    credential.CredentialBlob = buffer.baseAddress
                    credential.Persist = persistLocalMachine
                    return CredWriteW(&credential, 0)
                }
            }
        }
        guard written else { throw GoKeyring.KeychainError.writeFailed }
    }

    /// Removes the credential. Missing is fine.
    static func delete(_ target: String) throws {
        let deleted = target.withCString(encodedAs: UTF16.self) { CredDeleteW($0, typeGeneric, 0) }
        guard deleted || GetLastError() == errorNotFound else { throw GoKeyring.KeychainError.writeFailed }
    }
}
#endif
