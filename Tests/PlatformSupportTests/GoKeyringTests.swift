import Foundation
import Testing
@testable import PlatformSupport

struct GoKeyringTests {
    @Test func decodesGoKeyringForms() {
        let json = #"{"token":{"access_token":"a"}}"#
        #expect(GoKeyring.decode("go-keyring-base64:" + Data(json.utf8).base64EncodedString()) == json)
        let hex = Data(json.utf8).map { String(format: "%02x", $0) }.joined()
        #expect(GoKeyring.decode("go-keyring-encoded:" + hex) == json)
        #expect(GoKeyring.decode(json) == json)
    }

    @Test func encodesAsGoKeyringDoes() {
        let json = #"{"token":{"access_token":"a'b"}}"#
        let stored = GoKeyring.encode(json)
        #expect(stored.hasPrefix("go-keyring-base64:"))
        #expect(!stored.contains("'"))
        #expect(GoKeyring.decode(stored) == json)
    }

    @Test func rejectsMalformedEncodings() {
        #expect(GoKeyring.decode("go-keyring-base64:%%%") == nil)
        #expect(GoKeyring.decode("go-keyring-encoded:zz") == nil)
    }

    #if os(Windows)
    /// Credential Manager, as go-keyring uses it on Windows: `service:account`,
    /// the password as is. Writes a throwaway credential and removes it.
    @Test func roundTripsThroughCredentialManager() throws {
        let service = "Agent Profiles Tests", account = UUID().uuidString
        let json = #"{"token":{"access_token":"a'b"}}"#
        defer { try? GoKeyring.delete(service: service, account: account) }

        #expect(!GoKeyring.contains(service: service, account: account))
        try GoKeyring.set(GoKeyring.encode(json), service: service, account: account)
        #expect(GoKeyring.contains(service: service, account: account))
        // Stored decoded, so Go programs read the JSON itself.
        #expect(GoKeyring.stored(service: service, account: account) == json)
        let blob = WindowsCredentials.read(WindowsCredentials.target(service: service, account: account))
        #expect(blob == Data(json.utf8))

        try GoKeyring.delete(service: service, account: account)
        #expect(GoKeyring.stored(service: service, account: account) == nil)
        try GoKeyring.delete(service: service, account: account) // missing is fine
    }

    @Test func refusesWhatCredentialManagerCannotHold() {
        let big = String(repeating: "x", count: WindowsCredentials.maxBlobSize + 1)
        #expect(throws: GoKeyring.KeychainError.unsupportedValue) {
            try GoKeyring.set(big, service: "Agent Profiles Tests", account: UUID().uuidString)
        }
    }
    #endif
}
