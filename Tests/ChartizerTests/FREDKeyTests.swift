import XCTest
@testable import Chartizer

/// The FRED API key on the Mac and iPhone: one secure-store item ("fred.key"), handed to the core, never handed back,
/// read-only for AI control. A fake key and the memory store only: no Keychain.
final class FREDKeyTests: XCTestCase {
    override func tearDown() {
        FREDKey.set("")
        BrokerSecrets.store = MemorySecretStore()
    }

    func testKeyLivesInTheSecureStoreOnly() {
        let store = MemorySecretStore()
        BrokerSecrets.store = store
        XCTAssertFalse(FREDKey.isSet)
        let fake = "fakefredkey0123456789abcdef012345"
        FREDKey.set("  \(fake)\n")
        XCTAssertEqual(store.read("fred.key"), fake, "trimmed, in the store")
        XCTAssertTrue(FREDKey.isSet)
        let st = FREDKey.status
        XCTAssertEqual(st["account"] as? String, "fred.key")
        XCTAssertEqual(st["publicDownload"] as? Bool, true, "the Mac and iPhone try FRED's download first")
        XCTAssertFalse("\(st)".contains("fakefredkey"), "the core never hands the key back")
        // A store that already holds a key (the next launch): loaded into the core.
        FREDKey.set("")
        XCTAssertNil(store.read("fred.key"))
        XCTAssertFalse(FREDKey.isSet)
        BrokerSecrets.store = MemorySecretStore(["fred.key": fake])
        XCTAssertTrue(FREDKey.isSet)
    }
}
