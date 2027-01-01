#if os(Windows)
import Foundation
import Testing
@testable import PlatformSupport

struct WindowsSafeStorageTests {
    @Test func dpapiOpensWhatItSealed() throws {
        let secret = Data("a key for this Windows user".utf8)
        let sealed = try #require(WindowsSafeStorage.protect(secret))
        #expect(sealed != secret)
        #expect(WindowsSafeStorage.unprotect(sealed) == secret)
        #expect(WindowsSafeStorage.unprotect(Data("not sealed".utf8)) == nil)
        #expect(WindowsSafeStorage.unprotect(Data()) == nil)
    }

    @Test func aesGCMOpensOnlyWithTheRightKeyNonceAndTag() throws {
        let key = Data((0..<32).map { UInt8($0) })
        let nonce = Data((0..<12).map { UInt8(100 + $0) })
        let plain = Data(#"{"token":"abc"}"#.utf8)
        let (cipher, tag) = try #require(WindowsSafeStorage.seal(plain, key: key, nonce: nonce))
        #expect(cipher.count == plain.count)
        #expect(tag.count == 16)
        #expect(WindowsSafeStorage.open(cipher, key: key, nonce: nonce, tag: tag) == plain)

        var otherKey = key
        otherKey[0] ^= 1
        #expect(WindowsSafeStorage.open(cipher, key: otherKey, nonce: nonce, tag: tag) == nil)
        var otherTag = tag
        otherTag[0] ^= 1
        #expect(WindowsSafeStorage.open(cipher, key: key, nonce: nonce, tag: otherTag) == nil)
        #expect(WindowsSafeStorage.open(cipher, key: key, nonce: Data(count: 8), tag: tag) == nil)
    }
}
#endif
