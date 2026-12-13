import Security
import XCTest
@testable import UnderBlue

/// An update must read the trial that an earlier Mac version saved. A lost item would give a new free trial, and a
/// failed read would block it. A move to the data protection keychain was written on 12 Dec 2026 and taken out on
/// 13 Dec: only the App Store build has the right it needs, so it could not be tested here.
final class KeychainTrialTests: XCTestCase {
    func testTrialSavedByAnEarlierVersionIsRead() throws {
        let service = "com.underblue.tests.trial.\(UUID().uuidString)"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: "local-trial", kSecAttrSynchronizable as String: false]
        defer { SecItemDelete(query as CFDictionary) }
        let saved = TrialState(welcomePhotosUsed: 2, lastPhoto: Date(timeIntervalSince1970: 1_790_000_000))
        // Written the way Mac 1.0.3 wrote it.
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(saved)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)

        let store = KeychainTrialPersistence(service: service)
        XCTAssertEqual(try store.read(), saved)
        var next = saved
        next.welcomePhotosUsed = 3
        try store.write(next)
        XCTAssertEqual(try KeychainTrialPersistence(service: service).read(), next)
    }
}
